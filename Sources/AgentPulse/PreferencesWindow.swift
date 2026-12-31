import AppKit
import ServiceManagement
import SwiftUI

enum FirstRun {
    static func shouldShow(in defaults: UserDefaults, paired: Bool) -> Bool {
        // Existing installations may predate the welcome window.
        let keys = ["setupDismissed", "deviceID", "dashboardView", "grouping", "menuOnly", "placement",
                    "completionBanners", "alerts"]
        return !paired && !keys.contains { defaults.object(forKey: $0) != nil }
    }

    static func dismiss(in defaults: UserDefaults) {
        defaults.set(true, forKey: "setupDismissed")
    }
}

enum GuideStep: Int, CaseIterable {
    case welcome, sources, preferences, machines, ready

    var forward: String {
        switch self {
        case .welcome: return "Check My Apps"
        case .ready: return "Open Dashboard"
        default: return "Continue"
        }
    }
}

enum SettingsTab: String, CaseIterable {
    case general = "General", sources = "Sources", alerts = "Notifications", machines = "Machines", plan = "Plan"
}

enum PreferencesPage: Equatable {
    case guide(GuideStep)
    case settings(SettingsTab)
    var inGuide: Bool { if case .guide = self { return true }; return false }
}

@MainActor
final class LoginItem: ObservableObject {
    @Published private(set) var status: SMAppService.Status
    @Published private(set) var error: String?
    private let read: () -> SMAppService.Status
    private let change: (Bool) throws -> Void
    var registered: Bool { status == .enabled || status == .requiresApproval }

    init(read: @escaping () -> SMAppService.Status = { SMAppService.mainApp.status },
         change: @escaping (Bool) throws -> Void = { enabled in
             if enabled { try SMAppService.mainApp.register() }
             else { try SMAppService.mainApp.unregister() }
         }) {
        self.read = read
        self.change = change
        status = read()
    }

    func refresh() {
        status = read()
        if status == .enabled { error = nil }
    }

    func set(_ enabled: Bool) {
        refresh()
        guard enabled != registered else { return }
        do {
            try change(enabled)
            error = nil
        } catch {
            self.error = "Couldn’t change login items. Move AgentPulse to Applications and try again."
        }
        refresh()
    }
}

@MainActor
final class PreferencesWindow: NSObject, NSWindowDelegate, ObservableObject {
    let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
    @Published private(set) var page: PreferencesPage
    let login: LoginItem
    var onClose: ((Bool, Bool) -> Void)?
    private var sawGuide = false
    private var openDashboard = false

    init(controller: Controller, page: PreferencesPage, login: LoginItem? = nil) {
        self.page = page
        self.login = login ?? LoginItem()
        super.init()
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.identifier = .init("AgentPulse.Preferences")
        select(page)
        let host = NSHostingView(rootView: PreferencesView(controller: controller, navigation: self))
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.center()
    }

    func show(_ target: PreferencesPage) {
        select(target)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func select(_ target: PreferencesPage) {
        sawGuide = sawGuide || target.inGuide
        page = target
        window.title = target.inGuide ? "Welcome to AgentPulse" : "AgentPulse Settings"
    }

    func move(_ offset: Int) {
        guard case .guide(let step) = page else { return }
        if let next = GuideStep(rawValue: step.rawValue + offset) { select(.guide(next)) }
        else if offset > 0 { finish() }
    }

    func finish() {
        openDashboard = true
        window.close()
    }

    func windowDidBecomeKey(_ notification: Notification) { login.refresh() }

    func windowWillClose(_ notification: Notification) {
        window.contentView = nil
        onClose?(sawGuide, openDashboard)
        onClose = nil
    }
}
