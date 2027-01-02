import SwiftUI
import PulseCore

struct IntegrationSettings: View {
    @ObservedObject var controller: Controller
    #if !APP_STORE
    @State private var states: [Source: IntegrationSetup.State] = [:]
    @State private var busy = false
    @State private var notice: String?
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            #if APP_STORE
            Text("Already set up the Chimebar hooks for Cursor, Gemini CLI, OpenCode or Copilot CLI? Allow read access to ~/.local/share/chimebar/events.")
                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            let connected = StoreSources.directory(.cursor) != nil
            Button(connected ? "Disconnect Folder" : "Choose Events Folder…") {
                controller.chooseSource(.cursor, remove: connected)
            }.buttonStyle(PulseAction(primary: !connected)).disabled(controller.demo)
            #else
            Text("Connect adds a local hook. It saves only session IDs, project names, status and timing. Disconnect removes the hook.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let notice { Text(notice).font(.callout).foregroundStyle(Color.pulseAccent).textSelection(.enabled) }
            SettingsGroup {
                ForEach(Source.integrations, id: \.self) { source in
                    if source != Source.integrations.first { Divider() }
                    let state = states[source]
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
                            Task { await update(source, connect: !connected) }
                        }.buttonStyle(PulseAction(primary: !connected))
                            .disabled(controller.demo || state == nil || state == .conflict || busy)
                    }.frame(minHeight: 44)
                }
            }
            .task { await update() }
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
        case nil: return controller.demo ? "Example only" : notice == nil ? "Checking…" : "Setup unavailable"
        }
    }

    @MainActor private func update(_ source: Source? = nil, connect: Bool = false) async {
        guard !controller.demo, !busy else { return }
        busy = true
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
            notice = "Install Node.js 22 or later with Homebrew or the macOS installer, then reopen Sources."
        } catch IntegrationSetup.SetupError.resource {
            notice = "Open the packaged Chimebar app to connect agents."
        } catch {
            notice = "Couldn’t update hooks. Check Node.js, file permissions and the agent’s settings."
        }
    }
    #endif
}
