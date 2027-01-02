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

    static func needsInstall(at app: URL) -> Bool {
        let readOnly = (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
        return needsInstall(path: app.path, readOnly: readOnly)
    }

    #if !APP_STORE
    // Stage on the same volume so Finder never sees a partial app. A second
    // installer or a concurrent drag into Applications must never be overwritten.
    static func install(_ source: URL, at destination: URL) throws {
        let files = FileManager.default
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: destination.deletingLastPathComponent(), create: true)
        defer { try? files.removeItem(at: staging) }
        let copy = staging.appendingPathComponent("Chimebar.app")
        try files.copyItem(at: source, to: copy)
        guard renamex_np(copy.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    @MainActor static func offerInstallation() async {
        let destination = URL(fileURLWithPath: "/Applications/Chimebar.app", isDirectory: true)
        let workspace = NSWorkspace.shared
        func confirm(_ title: String, _ detail: String, action: String) -> Bool {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = title
            alert.informativeText = detail
            alert.addButton(withTitle: action)
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            return alert.runModal() == .alertFirstButtonReturn
        }

        if FileManager.default.fileExists(atPath: destination.path) {
            let direct = Bundle(url: destination)?.object(forInfoDictionaryKey: "SUFeedURL") != nil
            let detail = direct
                ? "Open Chimebar from Applications. To update it, right-click its menu bar icon and choose Check for Updates…"
                : "There’s already a copy in Applications. You can review it in Finder. Nothing has been replaced."
            if confirm("Chimebar is already in Applications", detail, action: "Show in Finder") {
                workspace.activateFileViewerSelecting([destination])
            }
            return
        }

        guard confirm("Install Chimebar?", "Chimebar will copy itself to Applications and open in your menu bar.",
                      action: "Install & Open") else { return }
        do {
            let source = Bundle.main.bundleURL
            try await Task.detached { try install(source, at: destination) }.value
        } catch {
            if confirm("Couldn’t install Chimebar", "Drag Chimebar to Applications in Finder. Your Mac may ask for an administrator password.",
                       action: "Open Applications") {
                workspace.open(destination.deletingLastPathComponent())
            }
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        do {
            _ = try await workspace.openApplication(at: destination, configuration: configuration)
        } catch {
            if confirm("Chimebar was installed", "Open Chimebar from Applications to finish setup.",
                       action: "Show in Finder") {
                workspace.activateFileViewerSelecting([destination])
            }
        }
    }
    #endif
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
