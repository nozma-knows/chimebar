import AppKit
import PulseCore
import SwiftUI

struct SavedConnections: Codable {
    var links: [Conversation] = []
    var shared: Set<String> = []
    var bindings: [String: String] = [:]
    var ssh: [String: String] = [:]
    var reviewedHosts: Set<String>?
    var shareAddress: Bool?
    var screens: [String: String] = [:]

    mutating func remove(_ link: Conversation) {
        links.removeAll { $0.id == link.id }
        bindings = bindings.filter { $0.value != link.id }
        shared.remove(link.id)
    }

    func applying(to snapshot: Snapshot, sharing: Bool = false) -> Snapshot {
        guard !bindings.isEmpty else { return snapshot }
        var result = snapshot
        for i in result.rows.indices where result.rows[i].source == .claude {
            let row = result.rows[i]
            if let id = bindings[row.id], !sharing || shared.contains(id),
                let link = links.first(where: { $0.id == id && $0.provider == .claude })
            {
                result.rows[i].claudeRemote = link.key
            }
        }
        return result
    }
}

@MainActor final class Connections: ObservableObject {
    @Published private(set) var saved = SavedConnections()
    @Published private(set) var shared: [Conversation] = []
    @Published private(set) var hosts: [UUID: String] = [:]
    @Published private(set) var suggestions: [UUID: LocalAddress] = [:]
    @Published private(set) var routes: [UUID: MachineRoutes] = [:]
    var orderedHosts: [UUID] {
        hosts.keys.sorted {
            let a = hosts[$0] ?? "", b = hosts[$1] ?? ""
            return a == b ? $0.uuidString < $1.uuidString : a < b
        }
    }
    var unreviewed: [UUID] { orderedHosts.filter { !saved.reviewed($0) } }
    var preferredHost: UUID? { unreviewed.first ?? orderedHosts.first }
    private var scope = "local"
    var paired: Bool { scope != "local" }
    var onChange: (() -> Void)?
    private var window: NSWindow?
    private var store: String { "connections." + scope }
    var outgoing: [Conversation] { saved.links.filter { saved.shared.contains($0.id) } }

    func load(_ scope: String = "local") {
        self.scope = scope
        window?.close()
        window = nil
        suggestions = [:]
        hosts = [:]
        routes = [:]
        shared = []
        saved =
            UserDefaults.standard.data(forKey: store).flatMap {
                try? JSONDecoder().decode(SavedConnections.self, from: $0)
            } ?? SavedConnections()
    }

    func updateHosts(_ next: [UUID: String], rows: [Session]) {
        let summary = MachineRoutes.count(rows)
        if routes != summary { routes = summary }
        if hosts != next { hosts = next }
    }

    func receive(_ sync: DeviceSync?, rows: [Session]) {
        let addresses = sync?.suggestedAddresses ?? [:]
        if suggestions != addresses { suggestions = addresses }
        updateHosts(sync?.hosts ?? [:], rows: rows)
        var known = Set(saved.links.map(\.id))
        let pins = (sync?.sharedBookmarks ?? []).sorted { $0.title < $1.title }.filter { known.insert($0.id).inserted }
        if shared != pins { shared = pins }
    }

    func canShare(_ link: Conversation) -> Bool {
        saved.shared.contains(link.id) || saved.shared.count < 16
    }

    func change(_ edit: (inout SavedConnections) -> Void) {
        var next = saved
        edit(&next)
        guard let data = try? JSONEncoder().encode(next) else { return }
        UserDefaults.standard.set(data, forKey: store)
        saved = next
        onChange?()
    }

    func show(row: Session? = nil, machines: Bool = false, host: UUID? = nil) {
        let panel =
            window ?? NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = machines ? "Machine Setup" : row == nil ? "AgentPulse Connections" : "Continue a session"
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: ConnectionsView(model: self, row: row, machines: machines, host: host))
        panel.setContentSize(NSSize(width: 508, height: 608))
        if window == nil { panel.center() }
        window = panel
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }
}

private struct ConnectionsView: View {
    @ObservedObject var model: Connections
    let row: Session?
    @State private var tab: Int
    @State private var selected: UUID?
    @State private var address = ""
    @State private var title = ""
    @State private var share = false
    @State private var daemon = true
    @State private var error = ""
    @State private var confirm: String?
    @State private var editingMachine = false

    init(model: Connections, row: Session?, machines: Bool, host: UUID?) {
        self.model = model
        self.row = row
        _tab = State(initialValue: machines ? 2 : row == nil ? 1 : 0)
        _selected = State(initialValue: host ?? row?.deviceID ?? model.preferredHost)
        if let row, row.source == .claude {
            _title = State(initialValue: String(row.name.prefix(24)))
        }
    }

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                PulseMark()
                Text(tab == 2 ? "Machine setup" : "Connections").font(.title2.bold())
                Spacer()
                Button("Done") { NSApp.keyWindow?.close() }.keyboardShortcut(.cancelAction).disabled(editingMachine)
            }
            Picker("Destination", selection: $tab) {
                if row != nil { Text("Session").tag(0) }
                Text("Saved chats").tag(1)
                Text("Machines").tag(2)
            }.pickerStyle(.segmented).labelsHidden().disabled(editingMachine)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if tab == 0, let row { session(row) }
                    if tab == 1 { bookmarks }
                    if tab == 2 {
                        MachineSetup(model: model, selected: $selected, session: row, editing: $editingMachine) {
                            editingMachine = false
                            tab = 0
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(3)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }.padding(22).frame(width: 508, height: 608)
            .background(Color(nsColor: .windowBackgroundColor))
            .onChange(of: tab) { error = "" }
            .alert(
                "Run this command in Terminal?",
                isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), presenting: confirm
            ) { command in
                Button("Cancel", role: .cancel) {}
                Button("Open Terminal") { launch(command) }
            } message: { command in
                Text(
                    command
                        + "\n\nThis opens Codex with your own permissions. Verify the destination before continuing.")
            }
    }

    private func open(_ url: URL?) {
        if let url, NSWorkspace.shared.open(url) {
            error = ""
        } else {
            error = "Couldn’t open the destination. Check that the app is installed."
        }
    }

    // Only a locally configured, validated host and a canonical UUID can be
    // interpolated into the fixed command. Never use the remote name or title.
    private func launch(_ command: String) {
        do {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(
                "AgentPulse-" + UUID().uuidString + ".command")
            let text =
                "#!/bin/sh\n/bin/rm -f \"$0\"\nexport PATH=\"$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH\"\nexec "
                + command + "\n"
            try Data(text.utf8).write(to: file, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            NSWorkspace.shared.open(
                [file], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                configuration: .init()
            ) { _, failure in
                if failure != nil {
                    try? FileManager.default.removeItem(at: file)
                    DispatchQueue.main.async { error = "Terminal couldn’t open. Copy the command instead." }
                }
            }
        } catch { self.error = "Couldn’t prepare Terminal. Copy the command instead." }
    }

    private func save(bind: Bool) {
        guard let link = Conversation(address: address, title: title), !bind || link.provider == .claude else {
            error =
                bind
                ? "Use the private claude.ai/code/ session URL and a short label."
                : "Use a private chatgpt.com/c/ or claude.ai/code/ link and a label under 96 bytes. Remove query parameters."
            return
        }
        guard !share || model.canShare(link) else {
            error = "You can share up to 16 saved chats at once."
            return
        }
        model.change { saved in
            saved.links.removeAll { $0.id == link.id }
            saved.links.insert(link, at: 0)
            if share { saved.shared.insert(link.id) } else { saved.shared.remove(link.id) }
            if bind, let row { saved.bindings[row.id] = link.id }
        }
        address = ""
        title = ""
        share = false
        error = ""
        if bind { open(link.url) } else { tab = 1 }
    }

    @ViewBuilder private func addLink(bind: Bool) -> some View {
        TextField(bind ? "https://claude.ai/code/…" : "Private conversation URL", text: $address)
        TextField("Short label", text: $title)
        HStack {
            if model.paired {
                Toggle("Share with paired devices while online", isOn: $share).font(.callout)
            }
            Spacer()
            Button(bind ? "Link & Open" : "Save chat") { save(bind: bind) }
                .buttonStyle(.borderedProminent).disabled(title.isEmpty || address.isEmpty)
        }
    }

    @ViewBuilder private var bookmarks: some View {
        Text("Pick up a conversation").font(.headline)
        Text(
            "Paste a private ChatGPT or Claude Code URL from your browser. Saved chats are shortcuts, with no activity tracking. Public share links aren’t accepted."
        ).foregroundStyle(.secondary)
        addLink(bind: false)
        Divider()
        ForEach(model.saved.links + model.shared) { link in
            let owner = model.saved.links.contains(link)
            HStack {
                Image(systemName: "bubble.left.and.bubble.right").foregroundStyle(.secondary)
                VStack(alignment: .leading) {
                    Text(link.title).lineLimit(1)
                    Text(
                        link.provider.rawValue
                            + (owner
                                ? (model.saved.shared.contains(link.id) ? " · Shared" : " · Local")
                                : " · From another device")
                    )
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if owner {
                    if model.paired {
                        let shared = model.saved.shared.contains(link.id)
                        Button {
                            guard model.canShare(link) else {
                                error = "Up to 16 links can be shared."
                                return
                            }
                            model.change {
                                if shared { $0.shared.remove(link.id) } else { $0.shared.insert(link.id) }
                            }
                        } label: {
                            Image(systemName: shared ? "icloud.slash" : "icloud.and.arrow.up")
                        }
                        .buttonStyle(.plain).help(
                            shared ? "Stop sharing with paired devices" : "Share with paired devices")
                    }
                    Button {
                        model.change { $0.remove(link) }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.plain).help("Remove saved link")
                }
                Button("Open") { open(link.url) }.help(link.url?.absoluteString ?? "")
            }
        }
        if model.saved.links.isEmpty && model.shared.isEmpty {
            Button("Open ChatGPT") { open(URL(string: "https://chatgpt.com/")) }
        }
    }

    @ViewBuilder private func session(_ row: Session) -> some View {
        Text(row.name).font(.headline).lineLimit(2)
        Text(row.source.rawValue + "  ·  " + (row.machine ?? "This Mac")).foregroundStyle(.secondary)
        if row.source == .claude {
            if row.key.hasPrefix("pid-") && row.link == nil {
                Text("Only a process ID is available. Choose the session in Claude Code.")
            } else {
                if let url = model.saved.bindings[row.id].flatMap({ id in model.saved.links.first { $0.id == id }?.url }) ?? row.webLink {
                    Button("Open linked conversation") { open(url) }
                }
                Text("Run /remote-control in the original Claude Code session. Paste its private link to open it now and save it for next time.")
                addLink(bind: true)
            }
            Button("Open Claude Code sessions") { open(URL(string: "https://claude.ai/code")) }
        } else if row.source == .codex {
            Text(
                "Connect to the host’s existing Codex app server. Keep the host online and ensure the CLI is on its PATH. A separate CLI session may not be attached to this server."
            ).foregroundStyle(.secondary)
            if !row.phase.ongoing {
                Toggle("Use existing app server", isOn: $daemon)
            } else {
                Text(
                    "On the host, check codex app-server daemon version. If the session runs only in the desktop app, use Screen Sharing or ChatGPT mobile Remote."
                ).font(.callout)
            }
            let alias = row.deviceID.flatMap { model.saved.ssh[$0.uuidString] }
            if row.deviceID == nil || alias != nil,
                let cmd = ConnectionTarget.codexCommand(thread: row.key, ssh: alias, daemon: daemon)
            {
                Text(cmd).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                HStack {
                    Button("Continue in Terminal…") { confirm = cmd }.buttonStyle(.borderedProminent)
                    Button("Copy command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(cmd, forType: .string)
                    }
                }
            } else if model.saved.action(for: row) == .configureSSH {
                Text("Add an SSH alias for this machine to prepare the resume command.")
            } else {
                Text("No resumable Codex session ID was received.")
            }
        } else if let url = row.webLink {
            Button("Open thread in browser") { open(url) }
        } else {
            Text("No T3 link received. Update AgentPulse on the host and check T3 Connect.")
        }
        if let id = row.deviceID {
            Divider()
            if let host = model.saved.screens[id.uuidString] {
                Button("Open Screen Sharing · " + host) { open(ConnectionTarget.screen(host)) }
            }
            Button("Set up machine…") {
                selected = id
                tab = 2
            }
        }
    }

}
