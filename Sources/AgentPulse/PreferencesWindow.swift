import AppKit
import PulseCore
import ServiceManagement
import SwiftUI

enum FirstRun {
    static func shouldShow(in defaults: UserDefaults, paired: Bool) -> Bool {
        // Existing installations may predate the welcome window.
        let keys = ["setupDismissed", "deviceID", "dashboardView", "grouping", "menuOnly", "placement", "overlaySettings",
                    "completionBanners", "alerts"]
        return !paired && !keys.contains { defaults.object(forKey: $0) != nil }
    }

    static func dismiss(in defaults: UserDefaults) {
        defaults.set(true, forKey: "setupDismissed")
    }
}

enum GuideStep: Int, CaseIterable {
    case welcome, sources, preferences

    var forward: String {
        switch self {
        case .welcome:
            #if APP_STORE
            return "Choose My Apps"
            #else
            return "Check My Apps"
            #endif
        case .preferences: return "Open Dashboard"
        default: return "Continue"
        }
    }
}

enum SettingsTab: String, CaseIterable {
    case general = "General", sources = "Sources", alerts = "Notifications", machines = "Machines"
    case connections = "Connections", plan = "Plan"

    var icon: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .sources: "square.stack.3d.up"
        case .alerts: "bell"
        case .machines: "desktopcomputer"
        case .connections: "bookmark"
        case .plan: "creditcard"
        }
    }
}

struct ConnectionRoute: Equatable, Identifiable {
    let id = UUID()
    var row: Session?
    var machines = false
    var host: UUID?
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
            self.error = "Couldn’t change login items. Move Chimebar to Applications and try again."
        }
        refresh()
    }
}

@MainActor
final class PreferencesWindow: NSObject, NSWindowDelegate, ObservableObject {
    let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
    @Published private(set) var page: PreferencesPage
    @Published private(set) var route = ConnectionRoute()
    @Published var editingMachine = false
    let login: LoginItem
    private weak var controller: Controller?
    var onClose: ((Bool, Bool) -> Void)?
    private var sawGuide = false
    private var openDashboard = false

    init(controller: Controller, page: PreferencesPage, login: LoginItem? = nil) {
        self.page = page
        self.controller = controller
        #if CHIMEBAR_DEV
        self.login = login ?? DevProfile.loginItem()
        #else
        self.login = login ?? LoginItem()
        #endif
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

    func openConnections(_ route: ConnectionRoute) {
        guard !editingMachine, window.attachedSheet == nil else { return }
        self.route = route
        select(.settings(.connections))
    }

    func anchor(to rect: NSRect, on screen: NSScreen) {
        let bounds = screen.visibleFrame
        let x = max(bounds.minX, min(rect.midX - window.frame.width/2, bounds.maxX - window.frame.width))
        let y = min(bounds.maxY, max(rect.maxY, bounds.minY + window.frame.height))
        window.setFrameTopLeftPoint(NSPoint(x: x, y: y))
    }

    func show(_ target: PreferencesPage) {
        select(target)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func select(_ target: PreferencesPage) {
        guard !editingMachine, window.attachedSheet == nil else { return }
        if target != .settings(.connections) { route = ConnectionRoute() }
        sawGuide = sawGuide || target.inGuide
        page = target
        window.title = target.inGuide ? "Welcome to Chimebar" : "Chimebar Settings"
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

    #if CHIMEBAR_DEV
    func windowDidResignKey(_ notification: Notification) {
        window.level = .normal
    }
    #endif

    func windowDidBecomeKey(_ notification: Notification) {
        #if CHIMEBAR_DEV
        // The regular app may have a pinned panel on the same screen during testing.
        window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        #endif
        login.refresh()
        controller?.checkNotificationSettings()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard editingMachine else { return true }
        let alert = NSAlert()
        alert.messageText = "Discard unsaved machine changes?"
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Discard")
        alert.beginSheetModal(for: sender) { [weak self] result in
            if result == .alertSecondButtonReturn { self?.window.close() }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        window.contentView = nil
        onClose?(sawGuide, openDashboard)
        onClose = nil
    }
}
