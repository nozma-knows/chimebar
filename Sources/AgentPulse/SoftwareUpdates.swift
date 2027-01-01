import AppKit
#if !APP_STORE
import Sparkle
#endif
import SwiftUI

enum Distribution {
    static func hasSignedFeed(_ info: [String: Any]) -> Bool {
        guard let feed = info["SUFeedURL"] as? String,
              let url = URLComponents(string: feed), url.scheme == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, url.path.hasSuffix("/appcast.xml"),
              let key = info["SUPublicEDKey"] as? String, Data(base64Encoded: key)?.count == 32,
              info["SURequireSignedFeed"] as? Bool == true else { return false }
        return true
    }

    static func needsInstall(path: String, readOnly: Bool) -> Bool {
        path.hasSuffix(".app") && (readOnly || path.contains("/AppTranslocation/"))
    }

    @MainActor static func runningFromImage() -> Bool {
        let app = Bundle.main.bundleURL
        let readOnly = (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
        return needsInstall(path: app.path, readOnly: readOnly)
    }

    @MainActor static func showInstallInstructions() {
        let alert = NSAlert()
        alert.messageText = "Install Chimebar in Applications"
        alert.informativeText = "Drag Chimebar into the Applications folder, then open it from there. This lets Chimebar update and launch at login."
        alert.addButton(withTitle: "Open Applications")
        alert.addButton(withTitle: "Quit")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
        }
    }
}

@MainActor
final class SoftwareUpdates: ObservableObject {
    #if APP_STORE
    let available = false
    func start() {}
    func check() {}
    #else
    private var driver: SPUStandardUpdaterController?
    @Published private(set) var automatic = false
    @Published private(set) var error: String?
    var available: Bool { driver != nil }

    func start() {
        let info = Bundle.main.infoDictionary ?? [:]
        guard driver == nil, info["SUFeedURL"] != nil else { return }
        guard Distribution.hasSignedFeed(info) else {
            error = "This build has an invalid update configuration."
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        do {
            try controller.updater.start()
            driver = controller
            refresh()
        } catch {
            self.error = "Couldn’t start the updater. Reopen Chimebar and try again."
        }
    }

    func refresh() { automatic = driver?.updater.automaticallyChecksForUpdates ?? false }

    func setAutomatic(_ enabled: Bool) {
        driver?.updater.automaticallyChecksForUpdates = enabled
        refresh()
    }

    func check() { driver?.checkForUpdates(nil) }
    #endif
}

struct UpdatesPanel: View {
    @ObservedObject var updates: SoftwareUpdates

    var body: some View {
        #if APP_STORE
        Label("Updates are managed by the Mac App Store.", systemImage: "app.badge")
        #else
        VStack(alignment: .leading, spacing: 12) {
            Label("Software Updates", systemImage: "arrow.triangle.2.circlepath").font(.headline)
            if updates.available {
                Toggle("Check automatically", isOn: Binding(get: { updates.automatic }, set: updates.setAutomatic))
                    .toggleStyle(.switch)
                Text("Chimebar will ask before installing an update.").foregroundStyle(.secondary)
                Button("Check for Updates…") { updates.check() }
            } else {
                Text(updates.error ?? "This local build uses manual updates. Quit Chimebar and replace the app with a newer copy to update.")
                    .foregroundStyle(.secondary)
            }
        }.fixedSize(horizontal: false, vertical: true).frame(width: 265, alignment: .leading)
            .padding(18).onAppear { updates.refresh() }
        #endif
    }
}
