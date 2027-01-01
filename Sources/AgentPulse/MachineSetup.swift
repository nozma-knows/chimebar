import PulseCore
import SwiftUI

struct MachineSetup: View {
    @ObservedObject var model: Connections
    @Binding var selected: UUID?
    let session: Session?
    @Binding var editing: Bool
    let onReturn: () -> Void
    @State private var ssh = ""
    @State private var screen = ""
    @State private var error = ""
    @State private var saved = false

    private enum Input { case ssh, screen }
    @FocusState private var focus: Input?
    @State private var finder: AddressKind?

    private var returning: Bool { session?.deviceID != nil && session?.deviceID == selected }
    private var dirty: Bool {
        guard let key = selected?.uuidString else { return false }
        return ssh != (model.saved.ssh[key] ?? "") || screen != (model.saved.screens[key] ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let id = selected {
                HStack {
                    Image(systemName: "desktopcomputer").foregroundStyle(.tint)
                    Picker("Machine", selection: $selected) {
                        if model.hosts[id] == nil { Text("Offline").tag(Optional(id)) }
                        ForEach(model.orderedHosts, id: \.self) { host in
                            let suffix = model.saved.reviewed(host) ? "" : " · New"
                            Text((model.hosts[host] ?? "") + " · " + host.uuidString.prefix(6) + suffix).tag(
                                Optional(host))
                        }
                    }.labelsHidden().accessibilityLabel("Machine").disabled(dirty)
                    if dirty {
                        Button("Revert") { load() }.buttonStyle(PulseAction())
                    } else if model.hosts[id] != nil {
                        Label("Online", systemImage: "circle.fill").font(.caption).foregroundStyle(.green)
                    }
                }
                if model.hosts[id] == nil {
                    Text("This machine went offline. Reconnect it before saving, or choose another machine.")
                } else {
                    if returning, let session, model.saved.action(for: session) == .configureSSH {
                        Text(
                            "Find or enter the SSH destination for this machine, then save to review the command for “"
                                + session.name + "”."
                        )
                        .font(.callout).lineLimit(2)
                    } else {
                        Text(
                            "Monitoring is on. Both addresses are optional and stay on this Mac."
                        )
                        .font(.callout).foregroundStyle(.secondary)
                    }
                    routes(id)
                    if !error.isEmpty { Text(error).foregroundStyle(.orange).font(.callout) }
                    HStack {
                        if saved && !dirty {
                            Label("Saved on this Mac", systemImage: "checkmark.circle.fill").foregroundStyle(
                                .green
                            ).font(.callout)
                        }
                        Spacer()
                        if let next = model.unreviewed.first(where: { $0 != id }), !returning {
                            Button("Save & Next") { if save(id) { selected = next } }.buttonStyle(PulseAction())
                        }
                        Button(
                            returning
                                ? "Save & Return" : model.saved.reviewed(id) ? "Save changes" : "Finish setup"
                        ) {
                            if save(id), returning { onReturn() }
                        }.buttonStyle(PulseAction(primary: true))
                            .disabled(!returning && model.saved.reviewed(id) && !dirty)
                    }
                }
            } else {
                ContentUnavailableView(
                    "Waiting for a machine", systemImage: "desktopcomputer",
                    description:
                        Text(
                            "Sign in on the other Mac or start the VM collector after approval. Setup appears here when it connects."
                        )
                )
                .frame(height: 245)
            }
        }
        .onAppear {
            if selected == nil { selected = model.preferredHost }
            load()
            if returning, let session, model.saved.action(for: session) == .configureSSH {
                focus = .ssh
            }
        }
        .onChange(of: dirty) { editing = dirty }
        .onChange(of: selected) { load() }
        .onChange(of: model.hosts) {
            if selected == nil { selected = model.preferredHost }
        }
    }

    private func load() {
        finder = nil
        let key = selected?.uuidString ?? ""
        ssh = model.saved.ssh[key] ?? ""
        screen = model.saved.screens[key] ?? ""
        error = ""
        saved = false
    }

    private func save(_ id: UUID) -> Bool {
        guard model.hosts[id] != nil else { return false }
        do {
            var next = model.saved
            try next.configure(id, ssh: ssh, screen: screen)
            model.change { $0 = next }
            load()
            saved = true
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func route(
        _ title: String, _ icon: String, _ text: String, guide: (String, String)? = nil
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(.tint).frame(width: 20, height: 17)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    if let (label, address) = guide, let url = URL(string: address) {
                        Link(label, destination: url).font(.callout).buttonStyle(.plain).foregroundStyle(Color.pulseAccent).clickable()
                    }
                }
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(
                    horizontal: false, vertical: true)
            }
        }
    }

    private func findButton(_ kind: AddressKind, _ id: UUID) -> some View {
        Button {
            finder = kind
        } label: {
            Label("Find…", systemImage: "magnifyingglass").fixedSize()
        }
        .buttonStyle(PulseAction())
        .help("Find " + kind.rawValue + " addresses")
        .popover(isPresented: Binding(get: { finder == kind }, set: { if !$0 { finder = nil } })) {
            AddressFinder(kind: kind, machine: model.hosts[id] ?? "this machine", address: model.suggestions[id]) { address in
                guard selected == id, model.hosts[id] != nil else { return }
                if kind == .ssh { ssh = address } else { screen = address }
                finder = nil
                error = ""
            }
        }
    }

    @ViewBuilder private func routes(_ id: UUID) -> some View {
        let info = model.routes[id] ?? MachineRoutes()
        VStack(alignment: .leading, spacing: 7) {
            route(
                "T3 Code", "arrow.up.right", info.t3Description,
                guide: ("T3 Connect ↗", "https://t3.codes/docs/remote-access"))
            Divider()
            route(
                "Claude Code", "link", info.claudeDescription,
                guide: ("Remote Control ↗", "https://code.claude.com/docs/en/remote-control"))
            Divider()
            route(
                "Codex", "chevron.left.forwardslash.chevron.right", model.suggestions[id] == nil
                    ? "Choose a saved SSH alias or find a nearby computer."
                    : "Choose Find to use this machine’s shared login address.",
                guide: (
                    "Guide ↗", "https://developers.openai.com/blog/mastering-codex-remote-for-engineering"
                ))
            HStack {
                ConnectionField(icon: "terminal", focused: focus == .ssh) {
                    TextField("SSH alias or user@host", text: $ssh)
                        .focused($focus, equals: .ssh).autocorrectionDisabled()
                }.onTapGesture { focus = .ssh }
                findButton(.ssh, id)
            }.padding(.leading, 30)
            Divider()
            route(
                "Screen Sharing", "rectangle.on.rectangle",
                "Use an existing Screen Sharing or VNC server.")
            HStack {
                ConnectionField(icon: "network", focused: focus == .screen) {
                    TextField("Hostname or IP, e.g. studio.local", text: $screen)
                        .focused($focus, equals: .screen).autocorrectionDisabled()
                }.onTapGesture { focus = .screen }
                findButton(.screen, id)
                if let url = ConnectionTarget.screen(screen) {
                    Button("Open") {
                        if !NSWorkspace.shared.open(url) { error = "Couldn’t launch Screen Sharing." }
                    }.buttonStyle(PulseAction())
                }
            }.padding(.leading, 30)
        }.padding(.horizontal, 13).padding(.vertical, 10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Only count usable links. Don't infer remote access from a device heartbeat.
struct MachineRoutes: Equatable {
    var t3 = 0
    var t3Links = 0
    var claude = 0
    var claudeLinks = 0

    static func count(_ rows: [Session]) -> [UUID: MachineRoutes] {
        var result: [UUID: MachineRoutes] = [:]
        for row in rows {
            guard let id = row.deviceID else { continue }
            switch row.source {
            case .t3:
                result[id, default: MachineRoutes()].t3 += 1
                if row.link != nil { result[id]?.t3Links += 1 }
            case .claude:
                result[id, default: MachineRoutes()].claude += 1
                if row.link != nil { result[id]?.claudeLinks += 1 }
            case .codex: break
            }
        }
        return result
    }

    var t3Description: String {
        if t3 > 0 && t3Links == 0 {
            return "No thread links received. Update the host and check T3 Connect."
        }
        let count = t3 > 0 ? "\(t3Links) of \(t3) linked. " : ""
        return count + "Open linked threads with T3 Connect."
    }
    var claudeDescription: String {
        let count = claude > 0 ? "\(claudeLinks) of \(claude) linked. " : ""
        return count + "Run /remote-control on the host, then link the session."
    }
}
