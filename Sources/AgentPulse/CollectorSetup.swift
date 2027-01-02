#if !APP_STORE
import SwiftUI
import PulseCore

@MainActor
final class CollectorSetupModel: ObservableObject {
    @Published var host = ""
    @Published var aliases = [String]()
    @Published var report: CollectorReport?
    @Published var checked = Date()
    @Published var busy: CollectorAction?
    @Published var error: String?
    @Published var warning: String?
    @Published var loginURL: URL?
    @Published var approval: (id: String, fingerprint: String)?
    @Published var code = ""
    @Published var waiting = false
    private var job: CollectorSSH?
    private var approvalTask: Task<Void, Never>?
    private var verification: Task<Void, Never>?
    private var account: AccountAccess?
    private var defaultsKey: String { "collector.hosts." + (account?.collectorAccountHash ?? "") }
    private var saved: [String] { UserDefaults.standard.stringArray(forKey: defaultsKey) ?? [] }
    let bundle: CollectorBundle?

    init(resources: URL? = Bundle.main.resourceURL) {
        bundle = resources.flatMap { try? CollectorBundle(at: $0) }
    }

    func load(_ controller: Controller) async {
        account = controller.collectorAccess
        let names = Array(controller.onlineMachines.values)
        let entries = await Task.detached(priority: .utility) { SSHAliases.read(machines: names) }.value
        aliases = Array(Set(saved + entries + controller.savedSSH).filter(CollectorBundle.validTarget)).sorted()
    }

    func reset() {
        verification?.cancel()
        verification = nil
        job?.cancel()
        job = nil
        approvalTask?.cancel()
        approvalTask = nil
        loginURL = nil
        approval = nil
        waiting = false
        code = ""
        busy = nil
        error = nil
        warning = nil
        report = nil
    }

    static func destination(_ input: String) -> String? {
        var target = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if target.hasPrefix("ssh ") { target = String(target.dropFirst(4)).trimmingCharacters(in: .whitespaces) }
        return CollectorBundle.validTarget(target) ? target : nil
    }

    func start(_ action: CollectorAction, controller: Controller) {
        guard busy == nil, let bundle, let account, account.deviceID == controller.collectorAccess?.deviceID else { return }
        if action == .pair && account.needsServiceMigration {
            error = "This Mac still uses the earlier beta. Move your Macs to the new service before pairing another workspace."
            return
        }
        if action == .check {
            guard let target = Self.destination(host) else { return }
            host = target
        } else {
            guard let report, report.accountHash == nil || report.accountHash == account.collectorAccountHash else { return }
        }
        verification?.cancel()
        error = nil
        warning = nil
        busy = action
        let ssh = CollectorSSH()
        job = ssh
        ssh.onEvent = { [weak self, weak controller] event in
            guard let self, let controller else { return }
            self.receive(event)
            // Verify a detached process from a fresh connection, after the launcher exits.
            if case .report(let result) = event, result.running, [.install, .pair, .enable, .background].contains(action) {
                self.verification = Task { [weak self, weak controller] in
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    guard let self, let controller else { return }
                    let priorWarning = self.warning
                    self.start(.check, controller: controller)
                    self.warning = priorWarning
                }
            }
        }
        do {
            try ssh.launch(bundle, target: host, action: action, expectedDevice: report?.device)
        } catch { receive(.failure("ssh")) }
    }

    func receive(_ event: CollectorEvent) {
        switch event {
        case .challenge(let challenge):
            loginURL = AccountAccess.collectorURL(challenge: challenge)
        case .approval(let id, let fingerprint):
            approval = (id, fingerprint)
            waiting = false
        case .warning:
            warning = "Some startup files could not be changed. Check ~/personalize and ~/.bashrc on this host."
        case .failure(let reason):
            reset()
            error = Self.failureMessage(reason)
        case .report(let result):
            let action = busy
            job = nil
            busy = nil
            waiting = false
            loginURL = nil
            approval = nil
            code = ""
            error = nil
            checked = Date()
            report = result
            if account != nil, action == .install || action == .pair || action == .remove {
                let rest = saved.filter { $0 != host }
                UserDefaults.standard.set(Array(((action == .remove ? [] : [host]) + rest).prefix(32)), forKey: defaultsKey)
            }
        }
    }

    func redeem() {
        let value = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard account?.acceptsCollectorCode(value) == true else {
            error = "Paste the complete code for the account signed in on this Mac."
            return
        }
        error = nil
        code = ""
        loginURL = nil
        waiting = true
        job?.send(Data((value + "\n").utf8))
    }

    func approve(_ controller: Controller) {
        guard let approval, !waiting else { return }
        waiting = true
        error = nil
        approvalTask = Task { [weak self] in
            do {
                try await controller.approveCollector(id: approval.id, fingerprint: approval.fingerprint)
            } catch {
                guard !Task.isCancelled else { return }
                self?.waiting = false
                self?.error = "Couldn’t verify the matching device request. Check your connection or restart pairing."
            }
        }
    }

    static func failureMessage(_ reason: String) -> String {
        switch reason {
        case "ssh": return "SSH couldn’t connect. Use a host already trusted by this Mac with key or agent login. Check that your VPN or Coder client is connected."
        case "timeout": return "The workspace took too long to respond. Check its status before retrying."
        case "node": return "Install Node.js 22.23.3 or newer in the 22 series, or Node.js 24 or later, for this SSH user."
        case "linux": return "This installer requires Linux. Install the Chimebar Mac app on another Mac."
        case "newer": return "This host has a newer collector. Update Chimebar on this Mac first."
        case "modified", "unsafe": return "Unexpected files, links or permissions found. Review ~/.agentpulse on this host. No replacement was attempted."
        case "busy": return "An older or foreground collector is running. Stop it in its original terminal before continuing."
        case "pairing": return "Pairing failed or expired. Check the workspace and sign in again using the same account."
        case "hooks": return "Couldn’t update agent settings. Check this Linux user’s hook files and permissions, then check again."
        case "archive": return "The transfer failed verification. Check the connection and retry."
        case "changed": return "The paired device changed. Check the destination again."
        default: return "Couldn’t complete the request. Check Linux, Bash, Node.js and your workspace permissions, then check the connection again."
        }
    }
}

struct CollectorSetup: View {
    @ObservedObject var controller: Controller
    @StateObject var model: CollectorSetupModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirm: CollectorAction?
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "terminal.fill").font(.system(size: 25)).foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Linux workspace").font(.title2.bold())
                    Text(model.report == nil ? "Connect using SSH on this Mac" : model.host)
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if model.report != nil && model.busy == nil {
                    Button("Change Host") { model.reset() }
                }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if model.bundle == nil {
                        Text("The collector is missing or damaged. Reinstall the packaged Chimebar app.")
                    } else if model.busy == .pair {
                        pairing
                    } else if let report = model.report {
                        details(report)
                    } else {
                        destination
                    }
                    if let warning = model.warning { Text(warning).foregroundStyle(.orange) }
                    if let error = model.error { Text(error).foregroundStyle(.red) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(3)
                .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                if let action = model.busy {
                    if model.loginURL == nil && (model.approval == nil || model.waiting) {
                        ProgressView().controlSize(.small)
                        Text(action == .pair ? "Waiting for the workspace…" : "Contacting workspace…")
                    }
                    Spacer()
                    if model.busy == .check || model.busy == .pair {
                        Button("Cancel") { model.reset() }.keyboardShortcut(.cancelAction)
                    }
                } else {
                    if model.report != nil {
                        Text("Checked " + model.checked.formatted(date: .omitted, time: .standard)).foregroundStyle(.secondary)
                        Button("Refresh") { run(.check) }
                    }
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                        .buttonStyle(PulseAction(primary: true))
                }
            }
        }
        .buttonStyle(PulseAction())
        .padding(24).frame(width: 552, height: 474)
        .background(Color(nsColor: .windowBackgroundColor))
        .interactiveDismissDisabled(model.busy != nil)
        .task { await model.load(controller) }
        .onDisappear { model.reset() }
        .onChange(of: controller.collectorAccess?.deviceID) { _, _ in model.reset(); dismiss() }
        .alert(confirm?.title ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
               presenting: confirm) { action in
            Button("Cancel", role: .cancel) {}
            Button(action.title, role: action == .remove ? .destructive : nil) { run(action) }
        } message: { action in Text("On " + model.host + "\n\n" + action.explanation) }
    }

    private func run(_ action: CollectorAction) { model.start(action, controller: controller) }

    private var destination: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Choose a trusted host or paste your SSH command").font(.headline)
            HStack {
                ConnectionField(icon: "terminal", focused: editing) {
                    TextField("SSH alias, user@host or ssh workspace.coder", text: $model.host).focused($editing).autocorrectionDisabled()
                }.onTapGesture { editing = true }
                Button("Check Connection") { run(.check) }
                    .buttonStyle(PulseAction(primary: true))
                    .disabled(CollectorSetupModel.destination(model.host) == nil)
            }
            Text("Use the same Linux user as your agents. For Coder, enter workspace.coder on a Mac with Coder SSH configured. Checking runs a diagnostic and may wake the workspace. Installation requires confirmation.")
                .foregroundStyle(.secondary)
            if !model.aliases.isEmpty {
                Text("Suggested SSH destinations").font(.headline)
                ForEach(model.aliases, id: \.self) { alias in
                    Button { model.host = alias } label: {
                        HStack {
                            Image(systemName: "server.rack")
                            Text(alias).font(.body.monospaced()).lineLimit(1)
                            Spacer()
                            Image(systemName: model.host == alias ? "checkmark.circle.fill" : "chevron.right")
                        }.padding(10).contentShape(Rectangle()).background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
                    }.buttonStyle(.plain).clickable()
                }
            }
        }.disabled(model.busy != nil)
    }

    private func metric(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.medium)
        }
    }

    @ViewBuilder private func details(_ report: CollectorReport) -> some View {
        let online = report.device.flatMap { controller.onlineMachines[$0] }
        let version = model.bundle?.manifest.version ?? ""
        SettingsGroup {
            metric("Environment", "Linux · Node " + report.node)
            metric("Collector", report.active ?? report.newest ?? "Not installed")
            if report.device != nil {
                metric("Monitoring", report.running ? (report.connected ? "Connected" : "Connecting") : "Stopped")
                metric("Autostart", report.startupLabel)
                if let online, let device = report.device, report.running {
                    let count = controller.snapshot.rows.filter { $0.deviceID == device }.count
                    Label("\(online) · \(count) sessions on this dashboard", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green).lineLimit(2)
                } else if report.running {
                    Text("Waiting for activity from this device. Refresh to check again.").foregroundStyle(.secondary)
                }
            }
        }
        if let hash = report.accountHash, hash != controller.collectorAccess?.collectorAccountHash {
            Text("This Linux user is paired with a different account. No changes were made.")
        } else if report.foreground {
            Text("Stop the foreground collector in its terminal before upgrading.")
        } else if !report.managed {
            Text(report.device == nil ? "Install the collector, then connect this workspace with your Chimebar account." :
                 "Your existing pairing will be reused. The new version runs in the background after SSH disconnects.")
            Button(report.newest == nil ? "Install Collector \(version)…" : "Update to \(version)…") { confirm = .install }.buttonStyle(PulseAction(primary: true))
                .disabled(model.busy != nil)
        } else {
            if let summary = report.summary { Text(summary).font(.callout).foregroundStyle(.secondary) }
            if report.device != nil && !report.startup {
                Text("Monitoring survives SSH disconnects. Enable autostart to resume after a workspace restart.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if report.device == nil {
                Text("Connect this workspace to the account on your Mac. You’ll approve it before monitoring starts.")
            }
            HStack {
                if report.device == nil {
                    Button("Pair Workspace…") { run(.pair) }.buttonStyle(PulseAction(primary: true))
                } else {
                    Button(report.running ? "Stop" : "Start") { run(report.running ? .stop : .background) }
                    Button(report.startup ? "Disable Autostart…" : "Enable Autostart…") {
                        confirm = report.startup ? .disable : .enable
                    }
                }
                Spacer()
                Button("Remove…", role: .destructive) { confirm = .remove }
            }.disabled(model.busy != nil)
            if report.device != nil {
                Divider()
                workspaceAgents(report).disabled(model.busy != nil)
            }
        }
    }

    private func workspaceAgents(_ report: CollectorReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Agents on this VM").font(.headline)
                Spacer()
                Button(report.hooks == nil ? "Check Agents" : "Check Agents Again") { run(.agents) }
            }
            Text("T3 Code, Claude Code and Codex are automatic. Check for Cursor, Gemini CLI, OpenCode and Copilot CLI.")
                .font(.callout).foregroundStyle(.secondary)
            if let hooks = report.hooks {
                ForEach(WorkspaceAgent.allCases, id: \.self) { agent in
                    let state = hooks[agent.rawValue]
                    let connected = state == "connected"
                    HStack {
                        Text(agent.source.rawValue).fontWeight(.medium)
                        Spacer()
                        Text(connected ? "Hook installed" : state == "available" ? "Detected" :
                                state == "missing" ? "Not detected" : "Check settings")
                            .font(.callout).foregroundStyle(.secondary)
                        Button(connected ? "Disconnect…" : "Connect…") {
                            confirm = .hook(agent, connect: !connected)
                        }.disabled(!["connected", "available", "missing"].contains(state ?? ""))
                    }
                }
                Text("After a change, restart the tool and start a task.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var pairing: some View {
        if let url = model.loginURL {
            Text("Authorize this workspace").font(.headline)
            Text("Open Chimebar in your browser. Sign in with this Mac’s account and choose Get one-time code. Paste the code here within two minutes.")
            Button("Open Sign-In Page ↗") { NSWorkspace.shared.open(url) }
            HStack {
                ConnectionField(icon: "key", focused: editing) {
                    SecureField("One-time code", text: $model.code).focused($editing)
                }.onTapGesture { editing = true }
                Button("Paste") { model.code = NSPasteboard.general.string(forType: .string) ?? "" }
            }
            Button("Continue") { model.redeem() }.buttonStyle(PulseAction(primary: true)).disabled(model.code.isEmpty)
        } else if let approval = model.approval {
            Text("Approve \(model.host)?").font(.headline)
            Text(approval.fingerprint).font(.system(size: 26, weight: .medium, design: .monospaced))
            Text("Approve only a workspace you trust. Chimebar will verify this fingerprint against the pending request and share the group encryption key. The collector can publish activity but cannot manage devices.")
            Button("Approve and Start") { model.approve(controller) }.buttonStyle(PulseAction(primary: true)).disabled(model.waiting)
        }
    }
}

#endif
