#if CHIMEBAR_DEV
#if APP_STORE || !DEBUG
#error("Chimebar Dev requires a dedicated debug build")
#endif
import AppKit
import SwiftUI
import PulseCore

/// A Dev launch is empty until the tester explicitly selects an activity source.
enum DevProfile: String, CaseIterable {
    case empty, examples, live
    private static let uiTest = Bundle.main.bundleIdentifier == "local.chimebar.dev.qa"
    static let bundleID = uiTest ? "local.chimebar.dev.qa" : "local.chimebar.dev"
    static let key = "developerProfile"
    static let storage = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(uiTest ? "Chimebar Dev UI Tests" : "Chimebar Dev", isDirectory: true)

    var label: String {
        switch self {
        case .empty: "Empty"
        case .examples: "Load Example Data"
        case .live: "Use Real Agents"
        }
    }

    var snapshot: Snapshot {
        if self == .examples {
            var result = Snapshot.dashboardDemo()
            result.projects = 2
            return result
        }
        var result = Snapshot()
        result.unconfiguredSources = Set(Source.allCases)
        for source in Source.builtIn { result.issues[source] = "No sessions" }
        return result
    }

    @MainActor static func prepare() throws {
        // A mispackaged binary must never run against the Direct or Store domain.
        guard Bundle.main.bundleIdentifier == bundleID else { throw CocoaError(.executableLoad) }
        guard CommandLine.arguments.contains("--dev-reset") else { return }
        for _ in 0..<60 {
            let active = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .contains { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }
            if !active {
                if FileManager.default.fileExists(atPath: storage.path) {
                    try FileManager.default.removeItem(at: storage)
                }
                UserDefaults.standard.removePersistentDomain(forName: bundleID)
                return
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw CocoaError(.fileLocking)
    }

    @MainActor static func reset() {
        let alert = NSAlert()
        alert.messageText = "Restart Chimebar Dev from scratch?"
        alert.informativeText = "Erase only Dev settings, sample activity and imported sounds. Your regular Chimebar and agent tools stay as they are."
        alert.addButton(withTitle: "Reset & Restart")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            // Let Launch Services start a fresh process after this menu closes.
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = ["-n", Bundle.main.bundlePath, "--args", "--dev-reset"]
            try open.run()
            NSApp.terminate(nil)
        } catch { NSAlert(error: error).runModal() }
    }

    @MainActor static func loginItem() -> LoginItem {
        LoginItem(read: { UserDefaults.standard.bool(forKey: "devLogin") ? .enabled : .notRegistered },
                  change: { UserDefaults.standard.set($0, forKey: "devLogin") })
    }
}

struct DevToolbar: View {
    @ObservedObject var controller: Controller

    var body: some View {
        HStack(spacing: 12) {
            Label("DEV", systemImage: "hammer.fill")
                .font(.system(size: 11, weight: .bold)).foregroundStyle(Color.mintPulse)
            ForEach(DevProfile.allCases, id: \.self) { profile in
                Button { controller.selectProfile(profile) } label: {
                    Text(profile.label).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(controller.profile == profile ? Color.pulseInk : .white)
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(controller.profile == profile ? Color.mintPulse : Color.white.opacity(0.09), in: Capsule())
                }.buttonStyle(.plain).clickable()
                    .accessibilityIdentifier("dev." + profile.rawValue)
                    .accessibilityValue(controller.profile == profile ? "Selected" : "")
            }
            if controller.display?.housing == nil {
                Button(action: controller.toggleSimulator) {
                    Label("Notch", systemImage: "macbook")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(controller.simulateNotch ? Color.pulseInk : .white)
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(controller.simulateNotch ? Color.mintPulse : Color.white.opacity(0.09), in: Capsule())
                }.buttonStyle(.plain).clickable().help("Simulate a MacBook notch at the top edge")
                    .accessibilityIdentifier("dev.notch")
                    .accessibilityValue(controller.simulateNotch ? "Selected" : "")
            }
            Spacer()
            Button(action: DevProfile.reset) {
                Label("Reset & Restart", systemImage: "arrow.counterclockwise")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
            }.buttonStyle(.plain).clickable().accessibilityIdentifier("dev.reset")
        }.padding(.horizontal, 18).frame(height: 46).background(Color.pulseInk)
    }
}
#endif
