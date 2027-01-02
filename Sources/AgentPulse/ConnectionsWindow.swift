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
    private(set) var scope = "local"
    var paired: Bool { scope != "local" }
    var onChange: (() -> Void)?

    private var store: String { "connections." + scope }
    var outgoing: [Conversation] { saved.links.filter { saved.shared.contains($0.id) } }

    func load(_ scope: String = "local") {
        self.scope = scope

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

}

private enum Destination: String, CaseIterable {
    case session = "Session", chats = "Saved chats", machines = "Remote access"

    var icon: String {
        switch self {
        case .session: "text.bubble"
        case .chats: "bookmark"
        case .machines: "desktopcomputer"
        }
    }
}

struct ChatDraft {
    let provider: Conversation.Provider?
    let validTitle: Bool
    let conversation: Conversation?

    init(address: String, title: String, claudeOnly: Bool) {
        validTitle = Conversation.validTitle(title.trimmingCharacters(in: .whitespacesAndNewlines))
        // Identify the provider with the same strict URL parser before a name has been entered.
        let link = Conversation(address: address, title: validTitle ? title : "Preview")
        provider = claudeOnly && link?.provider != .claude ? nil : link?.provider
        conversation = validTitle && provider != nil ? link : nil
    }
}

struct ConnectionsView: View {
    @ObservedObject var model: Connections
    let row: Session?
    private enum Input { case url, title }
    @FocusState private var focus: Input?
    @State private var checkedURL = false
    @State private var tab: Destination
    @State private var selected: UUID?
    @State private var address = ""
    @State private var title = ""
    @State private var share = false
    @State private var daemon = true
    @State private var error = ""
    @State private var confirm: String?
    @Binding var editingMachine: Bool
    private let onOpened: (Session) -> Void

    init(model: Connections, row: Session?, machines: Bool, host: UUID?, editing: Binding<Bool>,
         onOpened: @escaping (Session) -> Void = { _ in }) {
        self.onOpened = onOpened
        _editingMachine = editing
        self.model = model
        self.row = row
        _tab = State(initialValue: machines ? .machines : row == nil ? .chats : .session)
        _selected = State(initialValue: host ?? row?.deviceID ?? model.preferredHost)
        if let row, row.source == .claude {
            _title = State(initialValue: String(row.name.prefix(24)))
        }
    }

    private var destinations: some View {
        let choices = Destination.allCases.filter { $0 != .session || row != nil }
        return HStack(spacing: 24) {
            ForEach(choices, id: \.self) { choice in
                let active = tab == choice
                Button {
                    tab = choice
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: choice.icon).accessibilityHidden(true)
                        Text(choice.rawValue)
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(active ? Color.pulseAccent : .secondary)
                    .padding(.horizontal, 3).padding(.bottom, 11).padding(.top, 3)
                    .contentShape(Rectangle())
                    .overlay(alignment: .bottom) {
                        Capsule().fill(active ? Color.pulseAccent : .clear).frame(height: 2)
                    }
                }
                .buttonStyle(.plain).clickable(!editingMachine)
                .accessibilityAddTraits(active ? .isSelected : [])
                .onMoveCommand { direction in
                    guard let i = choices.firstIndex(of: tab) else { return }
                    if direction == .right, i + 1 < choices.count { tab = choices[i + 1] }
                    if direction == .left, i > 0 { tab = choices[i - 1] }
                }
            }
            Spacer(minLength: 0)
        }
        .background(alignment: .bottom) { Divider() }
        .disabled(editingMachine)
    }

    var body: some View {
        VStack(spacing: 18) {
            destinations
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if tab == .session, let row { session(row) }
                    if tab == .chats { bookmarks }
                    if tab == .machines {
                        MachineSetup(model: model, selected: $selected, session: row, editing: $editingMachine) {
                            editingMachine = false
                            tab = .session
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(3)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
            .onChange(of: tab) {
                error = ""
                focus = nil
                checkedURL = false
            }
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

    private func open(_ url: URL?, session: Session? = nil) {
        if let url, NSWorkspace.shared.open(url) {
            if let session { onOpened(session) }
            error = ""
        } else {
            error = "Couldn’t open the destination. Check that the app is installed."
        }
    }

    // Only a locally configured, validated host and a canonical UUID can be
    // interpolated into the fixed command. Never use the remote name or title.
    private func launch(_ command: String) {
        #if !APP_STORE
        do {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(
                "Chimebar-" + UUID().uuidString + ".command")
            let text =
                "#!/bin/sh\n/bin/rm -f \"$0\"\nexport PATH=\"$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH\"\nexec "
                + command + "\n"
            try Data(text.utf8).write(to: file, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            NSWorkspace.shared.open(
                [file], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                configuration: .init()
            ) { _, failure in
                if failure == nil, let row {
                    DispatchQueue.main.async { onOpened(row) }
                } else if failure != nil {
                    try? FileManager.default.removeItem(at: file)
                    DispatchQueue.main.async { error = "Terminal couldn’t open. Copy the command instead." }
                }
            }
        } catch { self.error = "Couldn’t prepare Terminal. Copy the command instead." }
        #endif
    }

    private func save(bind: Bool) {
        guard let link = ChatDraft(address: address, title: title, claudeOnly: bind).conversation else { return }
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
        focus = nil
        address = ""
        title = ""
        share = false
        error = ""
        if bind { open(link.url, session: row) } else { tab = .chats }
    }

    private func addLink(bind: Bool) -> some View {
        let draft = ChatDraft(address: address, title: title, claudeOnly: bind)
        let invalidURL = !address.isEmpty && draft.provider == nil && (focus != .url || checkedURL)
        let invalidTitle = !title.isEmpty && !draft.validTitle
        let canSave = draft.conversation != nil
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Conversation URL").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    if let provider = draft.provider {
                        Label(provider.rawValue, systemImage: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.pulseAccent)
                    }
                }
                ConnectionField(icon: "link", focused: focus == .url, invalid: invalidURL) {
                    TextField("Conversation URL", text: $address,
                              prompt: Text(bind ? "https://claude.ai/code/…" : "Paste a private conversation link"))
                        .labelsHidden().focused($focus, equals: .url).accessibilityLabel("Conversation URL")
                        .autocorrectionDisabled()
                        .onSubmit {
                            checkedURL = true
                            focus = draft.provider == nil ? .url : .title
                        }
                    if address.isEmpty {
                        Button {
                            guard let text = NSPasteboard.general.string(forType: .string),
                                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                                error = "Copy a conversation link first."
                                return
                            }
                            error = ""
                            address = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            checkedURL = true
                            focus = ChatDraft(address: address, title: title, claudeOnly: bind).provider == nil ? .url : .title
                        } label: {
                            Text("Paste").font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.pulseAccent).padding(.horizontal, 9).frame(height: 23)
                                .background(Color.pulseAccent.opacity(0.09), in: Capsule()).contentShape(Capsule())
                        }
                        .buttonStyle(.plain).clickable()
                        .accessibilityLabel("Paste conversation URL")
                    } else {
                        Button {
                            address = ""
                            checkedURL = false
                            focus = .url
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain).clickable().accessibilityLabel("Clear conversation URL")
                    }
                }
                .background { Color.clear.contentShape(Rectangle()).onTapGesture { focus = .url } }
                if invalidURL {
                    fieldError(bind ? "Use a private claude.ai/code/ link without extra parameters."
                               : "Use a private chatgpt.com/c/ or claude.ai/code/ link without extra parameters.")
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("Chat name").font(.system(size: 12, weight: .semibold))
                ConnectionField(icon: "tag", focused: focus == .title, invalid: invalidTitle) {
                    TextField("Chat name", text: $title, prompt: Text("e.g. Website redesign"))
                        .labelsHidden().focused($focus, equals: .title).accessibilityLabel("Chat name")
                        .onSubmit {
                            if canSave { save(bind: bind) }
                            else if draft.provider == nil { focus = .url }
                        }
                }
                .background { Color.clear.contentShape(Rectangle()).onTapGesture { focus = .title } }
                if invalidTitle { fieldError("Choose a shorter name with at least one visible character.") }
            }
            HStack(spacing: 12) {
                if model.paired {
                    Toggle(isOn: $share) {
                        Text("Share with paired devices while online")
                    }
                    .toggleStyle(.switch).controlSize(.small).font(.callout)
                }
                Spacer(minLength: 0)
                Button(bind ? "Link & Open" : "Save chat") { save(bind: bind) }
                    .buttonStyle(PulseAction(primary: true)).disabled(!canSave)
            }
        }
        .onChange(of: address) { old, value in
            if value.isEmpty { checkedURL = false }
            else {
                if value.count > old.count + 1 { checkedURL = true }
                error = ""
            }
        }
        .onChange(of: title) { if !title.isEmpty { error = "" } }
    }

    private func fieldError(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.circle")
            .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var bookmarks: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Add a shortcut").font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Text("Use a private link from ChatGPT or Claude Code to reopen a conversation.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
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
                Button("Open") { open(link.url) }.buttonStyle(PulseAction()).help(link.url?.absoluteString ?? "")
            }
        }
        if model.saved.links.isEmpty && model.shared.isEmpty {
            HStack(spacing: 14) {
                Label("Saved chats aren’t tracked", systemImage: "lock")
                    .foregroundStyle(.secondary)
                Spacer()
                ForEach([Conversation.Provider.chatGPT, .claude], id: \.self) { provider in
                    Button {
                        open(URL(string: provider == .chatGPT ? "https://chatgpt.com/" : "https://claude.ai/code"))
                    } label: {
                        HStack(spacing: 3) {
                            Text(provider.rawValue)
                            Image(systemName: "arrow.up.right").font(.caption)
                        }
                    }
                    .buttonStyle(.plain).foregroundStyle(Color.pulseAccent).clickable()
                    .accessibilityLabel("Open " + provider.rawValue)
                }
            }.font(.callout)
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
                    Button("Open linked conversation") { open(url, session: row) }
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
                    #if !APP_STORE
                    Button("Continue in Terminal…") { confirm = cmd }.buttonStyle(.borderedProminent)
                    #endif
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
        } else if row.source.isIntegration {
            if let command = ConnectionTarget.resumeCommand(for: row) {
                Text("Run this command from the original project on " + (row.machine ?? "this Mac") + ".")
                    .foregroundStyle(.secondary)
                Text(command).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                Button("Copy Resume Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }.buttonStyle(PulseAction(primary: true))
            } else {
                Text(row.phase.ongoing ? "Continue in the original session on " + (row.machine ?? "this Mac") + "."
                     : "This session has no direct conversation link.").foregroundStyle(.secondary)
                Text(row.key).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                Button("Copy Session ID") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(row.key, forType: .string)
                }.buttonStyle(PulseAction())
            }
        } else if let url = row.webLink {
            Button("Open thread in browser") { open(url, session: row) }
        } else {
            Text("No T3 link received. Update Chimebar on the host and check T3 Connect.")
        }
        if let id = row.deviceID {
            Divider()
            if let host = model.saved.screens[id.uuidString] {
                Button("Open Screen Sharing · " + host) { open(ConnectionTarget.screen(host)) }
            }
            Button("Set up machine…") {
                selected = id
                tab = .machines
            }
        }
    }

}
