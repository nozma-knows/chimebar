import SwiftUI
import PulseCore

#if APP_STORE
struct FolderPath: View {
    let source: Source
    @State private var copied = false
    private var path: String { "~/" + StoreSources.folder(source) }

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(path, forType: .string)
        } label: {
            HStack(spacing: 6) {
                Text(path).font(.system(.callout, design: .monospaced)).lineLimit(1)
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.caption)
                    .foregroundStyle(Color.pulseAccent)
            }.foregroundStyle(.secondary).contentShape(Rectangle())
        }
        .buttonStyle(.plain).clickable()
        .accessibilityLabel(copied ? "Copied \(path)" : "Copy folder path \(path)")
        .help("Copy this path. In the folder picker, press Shift-Command-G and paste it.")
        .task(id: copied) {
            if copied {
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        }
    }
}
#endif

#if !APP_STORE
@MainActor
final class AgentDiscovery: ObservableObject {
    @Published private(set) var states: [Source: IntegrationSetup.State] = [:]
    @Published private(set) var busy = false
    @Published private(set) var notice: String?

    var suggestions: [Source] {
        Source.integrations.filter { states[$0] == .available }
    }

    var order: [Source] {
        Source.integrations.sorted { states[$0] != .missing && states[$1] == .missing }
    }

    func update(_ controller: Controller, _ source: Source? = nil, connect: Bool = false) async {
        #if CHIMEBAR_DEV
        if let source {
            states[source] = connect ? .connected : .available
        } else if controller.profile == .live {
            let result = await Task.detached { try? IntegrationSetup.inspect() }.value
            guard !Task.isCancelled, controller.profile == .live else { return }
            states = result ?? [:]
        } else {
            let state: IntegrationSetup.State = controller.profile == .empty ? .missing : .available
            states = Dictionary(uniqueKeysWithValues: Source.integrations.map { ($0, state) })
        }
        notice = "Dev simulates changes. Your tools and hooks stay untouched."
        #else
        guard !controller.demo, !busy else { return }
        busy = true
        notice = nil
        if source == nil { states = [:] }
        defer { busy = false }
        do {
            states = try await Task.detached {
                if let source { try IntegrationSetup.set(source, connected: connect) }
                return try IntegrationSetup.inspect()
            }.value
            if let source {
                notice = "Restart " + source.rawValue + " to apply the change."
                controller.refresh(force: true)
            }
        } catch IntegrationSetup.SetupError.node {
            notice = "Install Node.js 22 or later with Homebrew or the macOS installer, then check again."
        } catch IntegrationSetup.SetupError.resource {
            notice = "Open the packaged Chimebar app to connect agents."
        } catch {
            notice = "Couldn’t update hooks. Check Node.js, file permissions and the agent’s settings."
        }
        #endif
    }
}
#endif

struct IntegrationSettings: View {
    @ObservedObject var controller: Controller
    #if !APP_STORE
    @ObservedObject var discovery: AgentDiscovery
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            #if APP_STORE
            SetupHeading("Connect more agents", "Cursor, Gemini CLI, OpenCode and Copilot CLI share one events folder.")
            Text("1. Set up a hook for each tool you use, then restart it and start a task.")
            Link("Open hook setup instructions ↗", destination: URL(string: "https://github.com/Milbo-LLC/chimebar/blob/main/collector/README.md#optional-agents-in-v050")!)
            Divider()
            Text("2. Allow read access to the events folder once for all four tools.")
            let connected = StoreSources.directory(.cursor) != nil
            FolderPath(source: .cursor)
            if connected {
                Label("Folder connected · Start a new task to see activity", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.pulseAccent)
            }
            Button(connected ? "Disconnect Folder" : "Choose Events Folder…") {
                controller.chooseSource(.cursor, remove: connected)
            }.buttonStyle(PulseAction(primary: !connected)).disabled(controller.demo)
            #else
            Text("Connect adds a local hook. It saves only session IDs, project names, status and timing. Disconnect removes the hook.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let notice = discovery.notice { Text(notice).font(.callout).foregroundStyle(Color.pulseAccent).textSelection(.enabled) }
            SettingsGroup {
                ForEach(discovery.order, id: \.self) { source in
                    if source != discovery.order.first { Divider() }
                    let state = discovery.states[source]
                    let connected = state == .connected
                    HStack(spacing: 12) {
                        Badge(source: source).background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(source == .cursor ? "Cursor (Preview)" : source.rawValue).fontWeight(.semibold)
                            Text(detail(source, state)).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button(connected ? "Disconnect" : "Connect") {
                            Task { await discovery.update(controller, source, connect: !connected) }
                        }.buttonStyle(PulseAction(primary: !connected))
                            .disabled(controller.demo || state == nil || state == .conflict || discovery.busy)
                    }.frame(minHeight: 44)
                }
            }
            HStack {
                Text("Restart the tool after connecting, then start a task.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Check Again") { Task { await discovery.update(controller) } }
                    .buttonStyle(PulseAction()).disabled(discovery.busy || controller.demo)
            }
            #endif
        }
    }

    #if !APP_STORE
    private func detail(_ source: Source, _ state: IntegrationSetup.State?) -> String {
        switch state {
        case .connected:
            let active = controller.snapshot.rows.contains { $0.source == source && $0.deviceID == nil }
            return active ? "Activity received" : "Hook installed · Start a new session"
        case .conflict: return "Check existing hooks or settings format"
        case .missing: return "Not detected on this Mac"
        case .available: return "Detected on this Mac"
        case nil: return controller.demo ? "Example only" : discovery.notice == nil ? "Checking…" : "Setup unavailable"
        }
    }

    #endif
}
