import AppKit
import SwiftUI
import PulseCore
import UserNotifications
import UniformTypeIdentifiers

@main
enum Chimebar {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        #if CHIMEBAR_DEV
        do { try DevProfile.prepare() }
        catch { NSAlert(error: error).runModal(); return }
        #endif
        let delegate = Controller()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class FloatingPanel: NSPanel {
    var handlePointer: ((NSEvent) -> Bool)?
    var anchoredToEdge = false

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        anchoredToEdge ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown:
            if handlePointer?(event) == true { return }
        default: break
        }
        super.sendEvent(event)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// Keep tracking while the editor is frontmost, even as the panel changes size.
final class PulseHost: NSHostingView<AnyView> {
    var onPointer: ((Bool) -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onPointer?(true) }
    override func mouseExited(with event: NSEvent) { onPointer?(false) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class Controller: NSObject, NSApplicationDelegate, ObservableObject {
    @Published var snapshot = Snapshot() {
        didSet { updateSections() }
    }
    @Published private(set) var completions = Completions()
    private var reviewed = ReviewedCompletions()
    private var local = Snapshot()
    private var sync: DeviceSync?
    let connections = Connections()
    let motion = MarkMotion()
    private var screensAsleep = false
    private let t3Installed = URL(string: "t3code://threads").flatMap {
        NSWorkspace.shared.urlForApplication(toOpen: $0)
    } != nil
    private let codexApplication: URL? = {
        guard let scheme = URL(string: "codex://threads"),
              let app = NSWorkspace.shared.urlForApplication(toOpen: scheme),
              Bundle(url: app)?.bundleIdentifier == "com.openai.codex" else { return nil }
        return app
    }()
    var needsMachineSetup: Bool { !connections.unreviewed.isEmpty }
    func action(for row: Session) -> SessionAction {
        connections.saved.action(for: row, t3Installed: t3Installed, codexInstalled: codexApplication != nil)
    }
    private var pairingWindow: PairingWindow?
    private var accountWindow: AccountWindow?
    let softwareUpdates = SoftwareUpdates()
    #if APP_STORE
    let storePurchases = StorePurchases()
    #endif
    private var preferences: PreferencesWindow?
    private var account: Pairing?
    @Published var plan: AccountPlan?
    @Published private(set) var planError: String?
    @Published private(set) var billingBusy = false
    var signedIn: Bool { account != nil }
    var collectorAccess: AccountAccess? { account?.accountAccess }
    var onlineMachines: [UUID: String] { sync?.hosts ?? [:] }
    func lastUpdate(for device: UUID) -> Date? { sync?.lastUpdate(for: device) }
    var savedSSH: [String] { Array(connections.saved.ssh.values) }

    func approveCollector(id: String, fingerprint: String) async throws {
        guard let account, let access = account.accountAccess else { throw AccountError.unauthorized }
        let devices = try await access.devices()
        guard let device = devices.first(where: { $0.id == id && $0.pending && $0.collector == true && $0.fingerprint == fingerprint }),
              access.deviceID == collectorAccess?.deviceID else { throw AccountError.conflict }
        try Task.checkCancellation()
        try await account.approve(device)
    }
    private var deviceCheck: Task<Void, Never>?
    @Published private(set) var pendingDevices = 0
    var syncSummary: String? {
        guard let sync else { return nil }
        if plan?.syncPaused == true { return "Sync paused · See Plan" }
        if !sync.connected { return "Sync reconnecting…" }
        return sync.machines.isEmpty ? "Waiting for another machine" : "\(1 + sync.machines.count) machines online"
    }
    @Published var pinned = false
    @Published var loading = true
    @Published var message: String?
    @Published var availableHeight: CGFloat = 650
    let demo = CommandLine.arguments.contains("--demo")
    private let smoke = CommandLine.arguments.contains("--smoke-test")
    #if CHIMEBAR_DEV
    @Published private(set) var profile = DevProfile(rawValue: UserDefaults.standard.string(forKey: DevProfile.key) ?? "") ?? .empty
    private var generation = 0

    func selectProfile(_ next: DevProfile, persist: Bool = true) {
        generation += 1
        pollTask?.cancel()
        watcher = nil
        pendingSources.removeAll()
        pendingStarts.removeAll()
        pendingForce = false
        updating = false
        replaceCompletions(Completions())
        profile = next
        if persist { UserDefaults.standard.set(next.rawValue, forKey: DevProfile.key) }
        local = next.snapshot
        loading = next == .live
        displayActivity()
        if next == .live {
            connectWatcher()
            activityChanged([.t3])
            refresh(force: true)
        }
    }

    @objc private func devReset() { DevProfile.reset() }
    @objc private func devExamples() { selectProfile(.examples); openPinned() }
    @objc private func devReal() { selectProfile(.live); openPinned() }
    @objc private func devEmpty() { selectProfile(.empty); showWelcome() }
    #endif
    private let monitor = Monitor()
    private var status: NSStatusItem!
    private var notchVisible = false
    private var panel: FloatingPanel!
    private var host: PulseHost!
    @Published private(set) var expanded = false
    @Published private(set) var grouping = SessionGrouping([.status])
    @Published private(set) var editingView = false
    @Published private(set) var sections: [SessionSection] = []
    @Published private(set) var collapsed: Set<SessionSection.ID> = []
    private var dashboardMounted = false
    private var closing = false
    var hasFailure: Bool { snapshot.rows.contains { $0.phase == .failed } }
    var hasWait: Bool { snapshot.rows.contains { $0.phase == .waiting || $0.phase == .queued } }
    var modeLabel: String? {
        #if CHIMEBAR_DEV
        "Dev"
        #else
        demo ? "Demo" : nil
        #endif
    }
    var pillWidth: CGFloat {
        let extraDigits = String(snapshot.running).count + String(snapshot.input).count + String(snapshot.completed).count - 3
        return 166 + CGFloat(extraDigits * 10) + (modeLabel == nil ? 0 : 40)
            + (hasFailure ? 26 : 0) + (hasWait ? 26 : 0)
    }
    private var showingMenu = false
    private var updating = false
    private var watcher: SessionWatcher?
    private let starts = T3Starts()
    private var pendingSources: Set<Source> = []
    private var pendingForce = false
    private var pendingStarts: [Session] = []
    private var pollTask: Task<Void, Never>?
    private var hoverTask: Task<Void, Never>?
    private var menuRevealTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    @Published private(set) var alerts = UserDefaults.standard.bool(forKey: "alerts")
    @Published private(set) var bannerMode = CompletionBanners.current
    @Published private(set) var attentionTone = AlertEvent.attention.tone()
    @Published private(set) var completionTone = AlertEvent.completion.tone()
    @Published private(set) var completionStyle = CompletionBanners.preferredStyle()
    @Published private(set) var previewing: AlertEvent?
    private var previewSound: NSSound?
    private var previewEnd: Task<Void, Never>?

    func tone(for event: AlertEvent) -> AlertTone {
        event == .attention ? attentionTone : completionTone
    }

    func chooseTone(_ tone: AlertTone, for event: AlertEvent) {
        stopPreview()
        notificationFeedback = nil
        if event == .attention { attentionTone = tone } else { completionTone = tone }
        if savesSettings { event.save(tone) }
    }

    func stopPreview() {
        previewEnd?.cancel()
        previewEnd = nil
        previewSound?.stop()
        previewSound = nil
        previewing = nil
    }

    func previewTone(_ event: AlertEvent) {
        let stopping = previewing == event
        stopPreview()
        if stopping { return }
        notificationFeedback = nil
        let tone = tone(for: event)
        if tone == .silent { return }
        if tone == .system { NSSound.beep(); return }
        guard let file = tone.file, let sound = NSSound(contentsOf: file, byReference: false), sound.play() else {
            notificationFeedback = "Sound unavailable. Choose another sound or import the file again."
            return
        }
        previewSound = sound
        previewing = event
        previewEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(sound.duration))
            if !Task.isCancelled { self?.stopPreview() }
        }
    }

    func importTone(for event: AlertEvent) {
        guard savesSettings, let window = preferences?.window, window.attachedSheet == nil else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.wav, .aiff]
        picker.message = "Choose a WAV or AIFF under 30 seconds. Chimebar saves a local copy in Library/Sounds until you change this sound."
        picker.prompt = "Use Sound"
        picker.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let url = picker.url, let self else { return }
            Task {
                do {
                    let tone = try await Task.detached(priority: .userInitiated) {
                        try AlertTone.imported(from: url)
                    }.value
                    self.chooseTone(tone, for: event)
                } catch {
                    self.notificationFeedback = "Choose a mono or stereo WAV or AIFF under 30 seconds."
                }
            }
        }
    }

    func setCompletionStyle(_ style: CompletionBanners) {
        guard style != .off, !requestingAlerts else { return }
        if bannerMode == .off {
            completionStyle = style
            if savesSettings { UserDefaults.standard.set(style.rawValue, forKey: "completionStyle") }
        } else {
            setBanners(style)
        }
    }

    @Published private(set) var notificationAccess: NotificationAccess?
    @Published private(set) var requestingAlerts = false
    @Published private(set) var notificationFeedback: String?
    private var permissionCheck: Task<Void, Never>?

    // UNUserNotificationCenter.current() requires an installed app bundle, even for reads.
    private var notificationCenter: UNUserNotificationCenter?
    lazy var notificationTargets = NotificationTargets()
    private var pendingNotification: String?
    private var notificationOpen: Task<Void, Never>?
    private var reopenTask: Task<Void, Never>?
    private var lastNotificationClick: ContinuousClock.Instant?

    private func readAccess() async -> NotificationAccess {
        guard let notificationCenter else { return .unavailable }
        return NotificationAccess(await notificationCenter.notificationSettings())
    }

    func checkNotificationSettings() {
        guard notificationCenter != nil, !requestingAlerts else { return }
        permissionCheck?.cancel()
        permissionCheck = Task {
            let current = await readAccess()
            guard !Task.isCancelled else { return }
            if current == .unrequested && notificationAccess == .unavailable { return }
            if current != notificationAccess { notificationFeedback = nil }
            notificationAccess = current
        }
    }
    @Published private(set) var screens: [OverlayDisplay] = []
    @Published private(set) var overlay = OverlaySettings()
    private var mountedAnchor: TopAnchor?
    var display: OverlayDisplay? { overlay.target(in: screens) }
    var style: OverlayStyle { display.map { overlay.style(on: $0.id) } ?? .docked }
    var menuOnly: Bool { style == .menu }
    private var dockingDisplay: OverlayDisplay? {
        #if CHIMEBAR_DEV
        if simulateNotch, var screen = display, screen.housing == nil {
            screen.housing = .simulation(in: screen.frame)
            return screen
        }
        #endif
        return display
    }
    var housing: TopAnchor? { dockingDisplay?.housing }
    var topAnchor: TopAnchor? {
        guard style == .docked, let display = dockingDisplay else { return nil }
        return display.dockAnchor(statusItem: status?.button?.window?.frame)
    }

    #if CHIMEBAR_DEV
    @Published private(set) var simulateNotch = false
    @objc func toggleSimulator() {
        simulateNotch.toggle()
        if savesSettings { UserDefaults.standard.set(simulateNotch, forKey: "simulateNotch") }
        if simulateNotch { chooseStyle(.docked) }
        else { layout() }
    }
    #endif
    private var drag: PanelDrag?
    @Published private(set) var pillOffset = CGSize.zero
    private var savesSettings: Bool { !demo && !smoke }

    func applicationWillFinishLaunching(_ notification: Notification) {
        #if CHIMEBAR_DEV
        notificationAccess = alerts || bannerMode != .off ? .allowed(banners: true, sounds: true) : .unrequested
        #else
        if savesSettings, Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil {
            notificationCenter = .current()
            notificationCenter?.delegate = self
        }
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if !APP_STORE && !CHIMEBAR_DEV
        if savesSettings && Distribution.needsInstall(at: Bundle.main.bundleURL) {
            Task {
                await Distribution.offerInstallation()
                NSApp.terminate(nil)
            }
            return
        }
        #endif
        if savesSettings, let bundleID = Bundle.main.bundleIdentifier {
            // A manually installed upgrade can coexist with the old filename.
            if let other = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first(where: { app in
                    // The image copy may still be waiting for this launch to finish.
                    guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                          !app.isTerminated else { return false }
                    #if !APP_STORE
                    if let url = app.bundleURL, Distribution.needsInstall(at: url) { return false }
                    #endif
                    return true
                }) {
                let alert = NSAlert()
                alert.messageText = "Another copy is running"
                alert.informativeText = "Quit " + (other.localizedName ?? "the other copy") +
                    " from the menu bar, then open Chimebar again. Your settings and pairings stay on this Mac."
                alert.addButton(withTitle: "Close")
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
                NSApp.terminate(nil)
                return
            }
            #if !CHIMEBAR_DEV
            softwareUpdates.start()
            #endif
        }
        if savesSettings { reviewed = ReviewedCompletions(defaults: .standard) }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = status.button {
            motion.button = button
            button.image = AgentMark.menuImage()
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(statusClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        panel = FloatingPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.acceptsMouseMovedEvents = true
        panel.handlePointer = { [weak self] event in self?.handlePointer(event) ?? false }
        screens = OverlayDisplay.current()
        // Exercise legacy pill geometry first, then verify the attached layouts.
        if smoke, let display { overlay.set(.pill, on: display.id) }
        if savesSettings {
            overlay = .restored(from: .standard)
            #if CHIMEBAR_DEV
            simulateNotch = UserDefaults.standard.bool(forKey: "simulateNotch")
            #endif
        }
        host = PulseHost(rootView: AnyView(EmptyView()))
        if !smoke { host.onPointer = { [weak self] inside in self?.hover(inside) } }
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        NotificationCenter.default.addObserver(self, selector: #selector(reposition),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake),
            name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(reposition),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        if let itemWindow = status.button?.window {
            NotificationCenter.default.addObserver(self, selector: #selector(reposition),
                name: NSWindow.didMoveNotification, object: itemWindow)
        }
        for name in [NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(motionChanged(_:)),
                                                              name: name, object: nil)
        }
        if demo {
            grouping = SessionGrouping([.machine, .status])
            snapshot = .dashboardDemo()
            loading = false
            openPinned()
            updateStatus()
            if smoke { verify() }
        } else {
            if !smoke {
                connections.load()
                connections.onChange = { [weak self] in
                    self?.publishActivity()
                    self?.displayActivity()
                }
                #if CHIMEBAR_DEV
                restoreView(paired: false)
                let previewNotch = CommandLine.arguments.contains("--preview-notch")
                if previewNotch || CommandLine.arguments.contains("--preview-docked") {
                    simulateNotch = previewNotch
                    if let display { overlay.set(.docked, on: display.id) }
                    selectProfile(.examples, persist: false)
                } else {
                    selectProfile(profile)
                }
                #else
                if let credentials = try? PairingFile.read() { beginSync(credentials) }
                else { restoreView(paired: false) }
                #endif
                let args = CommandLine.arguments
                #if CHIMEBAR_DEV
                if previewNotch || args.contains("--preview-docked") { return }
                #endif
                if args.contains("--account") { showAccount() }
                else if args.contains("--plan") { showPlan() }
                else if args.contains("--machines") { showMachines() }
                else if args.contains("--notifications") { presentPreferences(.settings(.alerts)) }
                else if args.contains("--settings") { showSettings() }
                else if args.contains("--welcome") || FirstRun.shouldShow(in: .standard, paired: sync != nil) {
                    showWelcome()
                }
                #if !CHIMEBAR_DEV
                connectWatcher()
                #if !APP_STORE
                activityChanged([.t3])
                #endif
                #endif
            }
            #if !CHIMEBAR_DEV
            refresh(force: true)
            #endif
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // AppKit can also deliver a reopen on either side of a notification click.
        // Give the notification delegate priority over the generic dashboard.
        if let lastNotificationClick, lastNotificationClick.duration(to: .now) < .seconds(1) { return false }
        reopenTask?.cancel()
        reopenTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, notificationOpen == nil else { return }
            if let preferences { preferences.show(preferences.page) }
            else if let accountWindow { accountWindow.show() }
            else if let pairingWindow { pairingWindow.show() }
            else { openPinned() }
        }
        return false
    }

    @objc func checkForUpdates() { softwareUpdates.check() }
    @objc func showSettings() { presentPreferences(.settings(.general)) }
    @objc func showPlan() { presentPreferences(.settings(.plan)) }
    @objc func showMachines() { presentPreferences(.settings(.machines)) }
    @objc func showWelcome() { presentPreferences(.guide(.welcome)) }
    @objc func showSources() { presentPreferences(.settings(.sources)) }

    private func presentPreferences(_ page: PreferencesPage) {
        guard savesSettings else { return }
        let anchor = panel?.isVisible == true ? panel.frame : nil
        let screen = panel?.screen
        let fromDashboard = expanded
        closePanel()
        if let preferences {
            preferences.show(page)
            return
        }
        let setup = PreferencesWindow(controller: self, page: page)
        if let anchor, let screen { setup.anchor(to: anchor, on: screen) }
        setup.onClose = { [weak self] sawGuide, open in
            guard let self else { return }
            if sawGuide { FirstRun.dismiss(in: .standard) }
            preferences = nil
            if open || fromDashboard { openPinned() }
            else { layout() }
        }
        preferences = setup
        hideOverlay()
        setup.show(page)
    }

    @objc private func didWake() {
        reposition()
        refresh(force: true)
        if signedIn { checkDevices() }
    }
    @objc private func reposition() {
        let current = OverlayDisplay.current()
        if screens != current { screens = current }
        layout()
    }

    private func connectWatcher() {
        watcher = SessionWatcher { [weak self] sources in self?.activityChanged(sources) }
    }

    #if APP_STORE
    func chooseSource(_ source: Source, remove: Bool = false) {
        if remove {
            StoreSources.forget(source)
        } else {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = false
            panel.showsHiddenFiles = true
            panel.prompt = "Allow Access"
            let path = "~/" + StoreSources.folder(source)
            // Suggest the actual user folder to the system picker, not the
            // sandbox container. No read access until the user confirms.
            panel.directoryURL = FileManager.default.homeDirectory(forUser: NSUserName())?
                .appendingPathComponent(StoreSources.folder(source), isDirectory: true)
            panel.message = "Allow read-only access to " + path + ". If it isn’t shown, press ⇧⌘G and enter the path."
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do { try StoreSources.authorize(url, for: source) }
            catch {
                let alert = NSAlert()
                alert.messageText = "Choose " + path
                alert.informativeText = "Open the app and start a session if this folder is missing. In the folder picker, press ⇧⌘G and enter " + path + "."
                alert.runModal()
                return
            }
        }
        connectWatcher()
        refresh(force: true)
    }
    #endif

    private func activityChanged(_ sources: Set<Source>) {
        #if APP_STORE
        refresh(force: false, sources: sources)
        #else
        #if CHIMEBAR_DEV
        guard profile == .live else { return }
        let run = generation
        #endif
        Task {
            var changed = sources
            if sources.contains(.t3) {
                if let batch = await starts.changes() {
                    #if CHIMEBAR_DEV
                    guard run == generation else { return }
                    #endif
                    if !batch.isEmpty {
                        if updating { pendingStarts += batch }
                        local.includeStarts(batch)
                        publishActivity()
                        displayActivity()
                    }
                } else { changed.remove(.t3) }
            }
            if !changed.isEmpty { refresh(force: false, sources: changed) }
        }
        #endif
    }

    func refresh(force: Bool, sources: Set<Source> = Set(Source.allCases)) {
        guard !demo else { return }
        #if CHIMEBAR_DEV
        guard profile == .live else { return }
        let run = generation
        #endif
        if updating {
            pendingSources.formUnion(sources)
            pendingForce = pendingForce || force
            return
        }
        let full = force || sources.count == Source.allCases.count
        if full {
            pollTask?.cancel()
            watcher?.reconnect()
        }
        updating = true
        if force { loading = true }
        Task {
            let (next, changes) = await monitor.read(force: force, sources: sources)
            #if CHIMEBAR_DEV
            guard run == generation else { return }
            #endif
            // A CLI lookup may predate a start observed while it was in flight.
            // Keep that row until the queued re-read verifies it.
            let previous = local
            local = next
            local.includeStarts(pendingStarts)
            pendingStarts.removeAll()
            loading = false
            updating = false
            if full || local.rows != previous.rows || local.issues != previous.issues ||
                local.unconfiguredSources != previous.unconfiguredSources ||
                local.projects != previous.projects || !changes.isEmpty || pendingNotification != nil {
                publishActivity()
                displayActivity(changes: changes)
            }
            if smoke { verify(); return }
            // Event-driven reads never reset the fallback timer for other sources.
            if full {
                pollTask = Task {
                    try? await Task.sleep(for: .seconds(next.hasActivity || self.expanded ? 4 : 8))
                    if !Task.isCancelled { self.refresh(force: false) }
                }
            }
            if !pendingSources.isEmpty {
                let queued = pendingSources, forced = pendingForce
                pendingSources.removeAll()
                pendingForce = false
                refresh(force: forced, sources: queued)
            }
        }
    }

    private func publishActivity() {
        sync?.publish(connections.saved.applying(to: local, sharing: true), bookmarks: connections.outgoing,
                      address: connections.saved.shareAddress == true ? LocalAddress.thisMac : nil)
    }

    private func displayActivity(changes: [Session] = []) {
        let activity = connections.saved.applying(to: sync?.combined(local) ?? local)
        connections.receive(sync, rows: activity.rows)
        snapshot = reviewed.visible(activity, scope: connections.scope)
        if savesSettings {
            let now = Date()
            var next = completions
            next.reconcile(snapshot.rows, now: now)
            #if !CHIMEBAR_DEV
            for event in changes {
                guard let row = snapshot.rows.first(where: { $0.id == event.id && $0.phase == event.phase }) else { continue }
                if row.phase == .completed {
                    if let item = next.record(row, now: now) {
                        deliver(bannerMode.request(for: item, tone: completionTone), for: row)
                    }
                } else if alerts {
                    deliver(NotificationTargets.attention(for: row, tone: attentionTone), for: row)
                }
            }
            #endif
            replaceCompletions(next)
        }
        updateStatus()
        layout()
        if let pendingNotification { visitNotification(pendingNotification) }
    }

    private func beginSync(_ credentials: Pairing) {
        stopSync()
        if credentials.accountAccess != nil { account = credentials }
        let defaults = UserDefaults.standard
        restoreView(paired: true)
        let id = defaults.string(forKey: "deviceID").flatMap(UUID.init(uuidString:)) ?? UUID()
        defaults.set(id.uuidString, forKey: "deviceID")
        let link = DeviceSync(config: credentials, id: id, name: Host.current().localizedName ?? "Mac")
        sync = link
        link.onDevicesChanged = { [weak self] in self?.checkDevices() }
        link.onChange = { [weak self] in self?.displayActivity() }
        link.onTransition = { [weak self] row in self?.displayActivity(changes: [row]) }
        connections.load(credentials.preferenceScope)
        publishActivity()
        link.start()
        #if APP_STORE
        storePurchases.start(self)
        #endif
        if signedIn { checkDevices() }
    }

    private func stopSync() {
        deviceCheck?.cancel()
        plan = nil
        billingBusy = false
        planError = nil
        pendingDevices = 0
        sync?.stop()
        sync = nil
        if preferences?.page == .settings(.connections) {
            preferences?.editingMachine = false
            preferences?.select(.settings(.machines))
        }
        connections.load()
        account = nil
        #if APP_STORE
        storePurchases.start(self)
        #endif
    }

    private func applyPlan(_ next: AccountPlan) {
        plan = next
        planError = nil
        sync?.pauseCloudSync(next.syncPaused)
        displayActivity()
    }

    #if APP_STORE
    func acceptVerifiedPlan(_ next: AccountPlan) {
        // An older overview may still be returning the pre-purchase plan.
        deviceCheck?.cancel()
        applyPlan(next)
    }
    #else
    func billing(_ action: BillingAction) {
        guard let access = collectorAccess, !billingBusy else { return }
        billingBusy = true
        planError = nil
        Task {
            defer { if collectorAccess?.deviceID == access.deviceID { billingBusy = false } }
            do {
                if action == .trial {
                    let next = try await access.startTrial()
                    guard collectorAccess?.deviceID == access.deviceID else { return }
                    deviceCheck?.cancel()
                    applyPlan(next)
                } else {
                    let url = try await access.billingURL(for: action)
                    guard collectorAccess?.deviceID == access.deviceID else { return }
                    guard NSWorkspace.shared.open(url) else { throw AccountError.unavailable }
                }
            } catch {
                guard collectorAccess?.deviceID == access.deviceID else { return }
                planError = "Couldn’t complete that step. Refresh your plan and try again."
            }
        }
    }

    #endif
    func checkDevices() {
        guard let access = account?.accountAccess else { return }
        deviceCheck?.cancel()
        deviceCheck = Task {
            do {
                let (devices, next) = try await access.overview()
                guard !Task.isCancelled else { return }
                applyPlan(next)
                pendingDevices = devices.filter(\.pending).count
                accountWindow?.reload()
                updateStatus()
            } catch AccountError.unauthorized {
                guard !Task.isCancelled, accountWindow?.busy != true else { return }
                accountWindow?.dismiss()
                disconnect()
            } catch {
                if !Task.isCancelled { planError = "Couldn’t refresh your plan. Check your connection." }
            }
        }
    }

    @objc func showAccount() {
        #if CHIMEBAR_DEV
        let alert = NSAlert()
        alert.messageText = "Chimebar Dev stays local"
        alert.informativeText = "Account sign-in, pairing and billing are disabled. Use Load Example Data to preview multiple machines."
        alert.runModal()
        #else
        DispatchQueue.main.async { [weak self] in
            guard let self, !demo, !smoke else { return }
            if let accountWindow { accountWindow.show(); return }
            if let pairingWindow { pairingWindow.show(); return }
            if preferences == nil { showMachines() }
            guard let parent = preferences?.window, parent.attachedSheet == nil else { return }
            let setup = AccountWindow(credentials: account, replacingFile: sync != nil && account == nil)
            setup.onSwitch = { [weak self] config in
                guard let self else { return }
                if let config { self.beginSync(config) } else { self.stopSync() }
                self.displayActivity()
            }
            setup.onPlan = { [weak self] in self?.showPlan() }
            setup.onSetup = { [weak self] in self?.showMachineSetup() }
            setup.onClose = { [weak self] in self?.accountWindow = nil }
            accountWindow = setup
            setup.show(attachedTo: parent)
        }
        #endif
    }

    @objc func pair() {
        #if CHIMEBAR_DEV
        showAccount()
        #else
        // Let the status menu finish tracking before activating the setup window.
        DispatchQueue.main.async { [weak self] in
            guard let self, sync == nil, !demo, !smoke else { return }
            if let pairingWindow { pairingWindow.show(); return }
            if let accountWindow { accountWindow.show(); return }
            if preferences == nil { showMachines() }
            guard let parent = preferences?.window, parent.attachedSheet == nil else { return }
            let setup = PairingWindow { [weak self] credentials in
                guard let self else { return }
                pairingWindow = nil
                if let credentials {
                    beginSync(credentials)
                    displayActivity()
                    preferences?.select(.settings(.machines))
                }
            }
            pairingWindow = setup
            setup.show(attachedTo: parent)
        }
        #endif
    }

    @objc private func disconnect() {
        stopSync()
        displayActivity()
        do { try PairingFile.remove() }
        catch { openPinned(); toast("Could not remove saved pairing") }
    }

    @objc private func motionChanged(_ note: Notification) {
        if note.name == NSWorkspace.screensDidSleepNotification { screensAsleep = true }
        if note.name == NSWorkspace.screensDidWakeNotification { screensAsleep = false }
        updateMotion()
    }

    private func updateMotion() {
        motion.update(snapshot, animate: !smoke && !screensAsleep && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    // macOS places the status item independently. A full title can start
    // behind the right wing and leave half a second set of counters exposed.
    private func setNotchVisible(_ visible: Bool) {
        guard notchVisible != visible else { return }
        notchVisible = visible
        updateStatus()
    }

    private func hideOverlay() {
        panel?.orderOut(nil)
        setNotchVisible(false)
    }

    private func updateStatus() {
        updateMotion()
        let a = snapshot.running, b = snapshot.input
        let summary = "Chimebar · \(a) running · \(b) need input · \(snapshot.completed) unseen completions"
        let hint = pendingDevices > 0 ? "Right-click to review a device request" : "Click for activity · Right-click for options"
        guard let button = status.button else { return }
        button.toolTip = summary + "\n" + hint
        button.setAccessibilityLabel(summary)
        if notchVisible {
            button.attributedTitle = NSAttributedString(string: "")
            button.imagePosition = .imageOnly
            return
        }
        let title = NSMutableAttributedString(string: modeLabel.map { " " + $0 } ?? "")
        title.append(NSAttributedString(string: " \(a)  "))
        let hand = NSTextAttachment()
        hand.image = NSImage(systemSymbolName: "hand.raised.fill", accessibilityDescription: "Needs input")
        hand.bounds = NSRect(x: 0, y: -2, width: 13, height: 14)
        title.append(NSAttributedString(attachment: hand))
        title.append(NSAttributedString(string: " \(b)  ✓ \(snapshot.completed)"))
        if !snapshot.actionableIssues.isEmpty || snapshot.rows.contains(where: { $0.phase == .failed }) {
            title.append(NSAttributedString(string: " !"))
        }
        if pendingDevices > 0 {
            title.append(NSAttributedString(string: "  +\(pendingDevices)"))
        }
        button.attributedTitle = title
        button.imagePosition = .imageLeading
    }

    @objc private func statusClicked() {
        if preferences != nil && NSApp.currentEvent?.type == .rightMouseUp { preferences?.window.makeKeyAndOrderFront(nil) }
        else if NSApp.currentEvent?.type == .rightMouseUp { showOptions() }
        else if let preferences {
            if let sheet = preferences.window.attachedSheet { sheet.makeKeyAndOrderFront(nil) }
            else { preferences.window.performClose(nil) }
        }
        else if expanded && pinned { closePanel() }
        else { openPinned() }
    }

    // No accessibility permissions or global keyboard listener. Uncover
    // long application menus on demand without changing the saved style.
    @objc private func revealMenuBar() {
        menuRevealTask?.cancel()
        closePanel()
        menuRevealTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self else { return }
            menuRevealTask = nil
            layout()
        }
        hideOverlay()
    }

    func openPinned() {
        menuRevealTask?.cancel()
        menuRevealTask = nil
        hoverTask?.cancel()
        pinned = true
        reveal(true)
    }

    func togglePin() {
        pinned.toggle()
        if !pinned { hover(false) }
    }

    func closePanel() {
        hoverTask?.cancel()
        pinned = false
        reveal(false)
    }

    private func hover(_ inside: Bool) {
        hoverTask?.cancel()
        if inside, topAnchor != nil, !showingMenu, NSEvent.modifierFlags.contains(.option) {
            revealMenuBar()
            return
        }
        guard drag == nil, !pinned, !editingView, !showingMenu, !closing else { return }
        hoverTask = Task {
            try? await Task.sleep(for: .milliseconds(inside ? 160 : 330))
            guard !Task.isCancelled, !pinned, !showingMenu, panel.isVisible else { return }
            setHoverState(panel.frame.contains(NSEvent.mouseLocation))
        }
    }

    private func setHoverState(_ inside: Bool) {
        guard expanded != inside, !pinned else { return }
        reveal(inside)
    }

    private func updateSections() {
        let next = grouping.sections(for: snapshot.rows)
        if !collapsed.isEmpty {
            let old = Dictionary(uniqueKeysWithValues: sections.map { ($0.id, $0) })
            collapsed = Set(next.compactMap { section in
                guard collapsed.contains(section.id), let prior = old[section.id],
                      !section.hasNewAttention(since: prior) else { return nil }
                return section.id
            })
        }
        sections = next
    }

    func toggleSection(_ id: SessionSection.ID) {
        if !collapsed.insert(id).inserted { collapsed.remove(id) }
        layout()
    }

    private func restoreView(paired: Bool) {
        let defaults = UserDefaults.standard
        grouping = SessionGrouping.restored(from: defaults.data(forKey: "dashboardView"),
                                             legacy: defaults.string(forKey: "grouping"), paired: paired)
    }

    func editView(_ change: (inout SessionGrouping) -> Void) {
        var next = grouping
        change(&next)
        guard next != grouping else { return }
        if next.levels != grouping.levels {
            collapsed.removeAll()
        }
        grouping = next
        if savesSettings, let data = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(data, forKey: "dashboardView")
        }
        updateSections()
        layout()
    }

    private enum LevelAction {
        case add(GroupField), replace(GroupField, GroupField), move(GroupField, Int)
    }

    func groupingChoices(for current: GroupField? = nil) {
        present(levelMenu(for: current))
    }

    private func levelMenu(for current: GroupField?) -> NSMenu {
        let menu = NSMenu()
        func add(_ name: String, symbol: String, action: LevelAction) {
            let item = menu.addItem(withTitle: name, action: #selector(applyLevel), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.target = self
            item.representedObject = action
        }
        for field in grouping.available {
            let action = current.map { LevelAction.replace($0, field) } ?? .add(field)
            add(field.rawValue, symbol: field.symbol, action: action)
        }
        if let current, let index = grouping.levels.firstIndex(of: current), grouping.levels.count > 1 {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            if index > 0 { add("Move Up", symbol: "arrow.up", action: .move(current, index - 1)) }
            if index + 1 < grouping.levels.count {
                add("Move Down", symbol: "arrow.down", action: .move(current, index + 1))
            }
        }
        return menu
    }

    @objc private func applyLevel(_ item: NSMenuItem) {
        guard let action = item.representedObject as? LevelAction else { return }
        editView { view in
            switch action {
            case .add(let field): view.add(field)
            case .replace(let field, let next): view.replace(field, with: next)
            case .move(let field, let index): view.move(field, to: index)
            }
        }
    }

    func toggleViewEditor() {
        hoverTask?.cancel()
        editingView.toggle()
        layout()
    }

    @objc func customizeView() {
        openPinned()
        if !editingView { toggleViewEditor() }
    }

    func foldAll(_ fold: Bool) {
        collapsed = fold ? Set(sections.filter { $0.depth == 0 && $0.id.key != .all }.map(\.id)) : []
        layout()
    }

    // Prepare the target frame first, then reveal it from the pill. Keep the
    // window large during dismissal and release that hit area on completion.
    private func reveal(_ open: Bool) {
        guard expanded != open else { return }
        let motion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        closing = !open
        if open {
            if !updating && !smoke && Date().timeIntervalSince(local.checked) > 1 { refresh(force: false) }
            layout(prepare: true)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
        let animation: Animation? = !motion ? nil : topAnchor != nil
            ? .spring(duration: open ? 0.36 : 0.24, bounce: 0)
            : .timingCurve(0.25, 0.78, 0.25, 1, duration: open ? 0.30 : 0.20)
        withAnimation(animation) {
            expanded = open
        } completion: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, expanded == open else { return }
                closing = false
                if !open { editingView = false }
                layout()
                panel.invalidateShadow()
            }
        }
    }

    // Handle only the pill and title. The rest of the panel uses ordinary
    // SwiftUI buttons, menus and scrolling. Window coordinates move during a drag,
    // so measure every delta in global screen coordinates from the first press.
    private func handlePointer(_ event: NSEvent) -> Bool {
        let point = panel.convertPoint(toScreen: event.locationInWindow)
        switch event.type {
        case .rightMouseDown:
            guard drag == nil else { return true }
            if let id = cursorTargets(in: host).first(where: { target in
                target.sessionID != nil && target.visibleRect.contains(target.convert(event.locationInWindow, from: nil))
            })?.sessionID, let row = snapshot.rows.first(where: { $0.id == id }) {
                present(threadMenu(row))
                return true
            }
            showOptions()
        case .leftMouseDown:
            guard !closing, cursorTargets(in: host).contains(where: { target in
                target.dragHandle && target.visibleRect.contains(target.convert(event.locationInWindow, from: nil))
            }) else { return false }
            hoverTask?.cancel()
            drag = PanelDrag(start: point, frame: panel.frame, wasExpanded: expanded)
        case .leftMouseDragged, .leftMouseUp:
            guard var current = drag else { return false }
            if topAnchor == nil, let proposed = current.proposedFrame(at: point),
               let display = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? panel.screen {
                drag = current
                NSCursor.closedHand.set()
                overlay.move(to: Placement.moved(frame: proposed, pillWidth: pillWidth,
                                                 display: display.placementID, visible: display.visibleFrame))
                layout()
            }
            if event.type == .leftMouseUp {
                drag = nil
                if current.moved {
                    if panel.frame.contains(point) { NSCursor.pointingHand.set() }
                    else { NSCursor.arrow.set() }
                    saveOverlay()
                    layout()
                    if !panel.frame.contains(point) { hover(false) }
                } else if current.wasExpanded { togglePin() }
                else { openPinned() }
            }
        default: return false
        }
        return true
    }

    private func layout(prepare: Bool = false) {
        guard preferences == nil, menuRevealTask == nil else { hideOverlay(); return }
        let dashboard = prepare || expanded || closing
        let anchor = topAnchor
        let active = snapshot.hasActivity || (style == .docked && snapshot.completed > 0)
        guard dashboard || drag != nil || (active && !menuOnly), let display else {
            hideOverlay()
            return
        }
        setNotchVisible(anchor?.isFlat == false)
        let visible = display.usable
        let height = anchor.map { min(visible.maxY, $0.center.y - $0.height) - visible.minY } ?? visible.height
        if availableHeight != height { availableHeight = height }
        if !panel.isVisible || dashboardMounted != dashboard || mountedAnchor != anchor {
            panel.anchoredToEdge = anchor != nil
            panel.level = anchor == nil ? .statusBar : NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            panel.hasShadow = anchor == nil || dashboard
            // TopEdgeSurface reserves the physical camera gap and height.
            // Don't let SwiftUI inset both wings below the camera as well.
            host.safeAreaRegions = anchor?.isFlat == false ? [] : .all
            host.rootView = AnyView(PulseSurface(model: self, dashboard: dashboard, anchor: anchor))
            dashboardMounted = dashboard
            mountedAnchor = anchor
        }
        host.layoutSubtreeIfNeeded()
        let rect: CGRect
        if let anchor {
            rect = anchor.frame(size: host.intrinsicContentSize)
        } else {
            let size = dashboard ? host.intrinsicContentSize : CGSize(width: pillWidth, height: 34)
            let frames = Placement.frames(at: overlay.positions[display.id], visible: visible,
                                          pillWidth: pillWidth, size: size)
            rect = frames.panel
            let offset = CGSize(width: frames.pill.midX - rect.midX, height: rect.maxY - frames.pill.maxY)
            if pillOffset != offset { pillOffset = offset }
        }
        if panel.frame != rect {
            panel.setFrame(rect, display: true)
            panel.invalidateShadow()
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func replaceCompletions(_ next: Completions) {
        guard completions != next else { return }
        let dropped = Set(completions.items.map(\.id)).subtracting(next.items.map(\.id))
        completions = next
        if !dropped.isEmpty, notificationCenter != nil {
            notificationTargets.remove(dropped)
            notificationCenter?.removeDeliveredNotifications(withIdentifiers: Array(dropped))
        }
    }

    func dismissCompletion(_ id: String) {
        if let item = completions.items.first(where: { $0.id == id }) {
            markOpened(item.session)
        }
    }

    private func markSeen(_ rows: [Session]) {
        let finished = rows.filter { $0.phase == .completed }
        guard !finished.isEmpty else { return }
        let scope = connections.scope
        reviewed.mark(finished, scope: scope)
        snapshot = reviewed.visible(snapshot, scope: scope)
        var next = completions
        next.reconcile(snapshot.rows, now: Date())
        replaceCompletions(next)
        // A delivered banner can outlive its in-memory shortcut after relaunch.
        if let notificationCenter {
            let tokens = notificationTargets.removeReviewed(finished, scope: scope)
            if !tokens.isEmpty { notificationCenter.removeDeliveredNotifications(withIdentifiers: Array(tokens)) }
        }
        if status != nil {
            updateStatus()
            layout()
        }
    }

    func openCompletion(_ id: String) {
        guard let item = completions.items.first(where: { $0.id == id }),
              Date().timeIntervalSince(item.session.updated) <= Activity.recent else {
            openPinned()
            return
        }
        visit(item.session)
    }

    func markOpened(_ row: Session) {
        markSeen([row])
    }

    var openThreadURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }

    func visit(_ row: Session, browser: Bool = false) {
        guard !demo else { return }
        #if CHIMEBAR_DEV
        if row.phase == .completed { markOpened(row) }
        else { toast("Preview only · No session opened") }
        return
        #else
        let next = action(for: row)
        if case .codexDesktop(let url) = next, let app = codexApplication {
            // Target the registered Codex app explicitly. No shell, commands or prompt text.
            closePanel()
            Task {
                do {
                    _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())
                    markOpened(row)
                } catch {
                    showConnections(for: row)
                }
            }
        } else if let url = (browser || next == .browser) ? row.webLink : row.link {
            if openThreadURL(url) {
                markOpened(row)
                closePanel()
            } else if let web = row.webLink {
                copyText(web.absoluteString, message: "Couldn’t open · Thread link copied")
            }
        } else {
            showConnections(for: row, machines: next == .configureSSH)
        }
        #endif
    }

    @objc func showMachineSetup() { showConnections(for: nil, machines: true) }

    @objc private func configureHost(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        showConnections(for: nil, machines: true, host: id)
    }

    @objc private func showConnectionsMenu() { showConnections(for: nil) }

    func showConnections(for row: Session?, machines: Bool = false, host: UUID? = nil) {
        guard !demo, !smoke else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.presentPreferences(.settings(.connections))
            self.preferences?.openConnections(ConnectionRoute(row: row, machines: machines, host: host))
        }
    }

    private enum ThreadAction: Int { case app, browser, link, id, options, screen, configure, seen }

    func threadMenu(_ row: Session) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: ThreadAction) {
            let item = menu.addItem(withTitle: title, action: #selector(threadAction), keyEquivalent: "")
            item.target = self
            item.tag = action.rawValue
            item.representedObject = row
        }
        #if !CHIMEBAR_DEV
        let next = action(for: row)
        if case .codexDesktop = next {
            add("Open in Codex", .app)
            add("Continue in Terminal…", .options)
            menu.addItem(.separator())
            add("Copy Thread Link", .link)
        } else if row.link != nil {
            if row.source == .t3 && t3Installed { add("Open in T3 Code", .app) }
            add("Open in Browser", .browser)
            menu.addItem(.separator())
            add("Copy Thread Link", .link)
        }
        if let id = row.deviceID {
            if let host = connections.saved.screens[id.uuidString], ConnectionTarget.screen(host) != nil {
                add("Open Screen Sharing · " + host, .screen)
            }
            add("Set Up Machine…", .configure)
        }
        if row.deviceID != nil || row.source == .claude || next == .terminal || next == .options {
            add("Connection Options…", .options)
        }
        #endif
        if row.phase == .completed { add("Mark as Seen", .seen) }
        add(row.key.hasPrefix("pid-") ? "Copy Process ID" : "Copy Session ID", .id)
        return menu
    }

    @objc private func threadAction(_ item: NSMenuItem) {
        guard !demo, let row = item.representedObject as? Session,
              let action = ThreadAction(rawValue: item.tag) else { return }
        switch action {
        case .seen: markOpened(row)
        case .app: visit(row)
        case .browser: visit(row, browser: true)
        case .link:
            if case .codexDesktop(let url) = self.action(for: row) {
                copyText(url.absoluteString, message: "Local Codex link copied")
            } else if let web = row.webLink {
                copyText(web.absoluteString, message: "Thread link copied")
            }
        case .id: copyID(row)
        case .options: showConnections(for: row)
        case .configure: showConnections(for: row, machines: true)
        case .screen:
            guard let id = row.deviceID, let host = connections.saved.screens[id.uuidString],
                  let url = ConnectionTarget.screen(host) else { return }
            if NSWorkspace.shared.open(url) { closePanel() }
            else { toast("Couldn’t open Screen Sharing") }
        }
    }

    private func copyID(_ row: Session) {
        let pid = row.source == .claude && row.key.hasPrefix("pid-")
        copyText(pid ? String(row.key.dropFirst(4)) : row.key, message: pid ? "Process ID copied" : "Session ID copied")
    }

    private func copyText(_ text: String, message: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        toast(pasteboard.setString(text, forType: .string) ? message : "Couldn’t copy to clipboard")
    }

    private func toast(_ text: String) {
        toastTask?.cancel()
        message = text
        toastTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { message = nil }
        }
    }

    func completionMenu(newOnly: Bool = false) -> NSMenu {
        let menu = NSMenu()
        let rows = newOnly ? completions.items.map(\.session) : snapshot.completedRows
        for row in rows {
            let name = String(row.name.prefix(56)) + (row.name.count > 56 ? "…" : "")
            let entry = menu.addItem(withTitle: name + "  ·  " + (row.machine ?? "This Mac"),
                                     action: #selector(selectCompletion), keyEquivalent: "")
            entry.target = self
            entry.representedObject = row
            entry.toolTip = [row.name, row.displayProject, row.source.rawValue].compactMap { $0 }.joined(separator: " · ")
        }
        if !rows.isEmpty {
            menu.addItem(.separator())
            let clear = menu.addItem(withTitle: "Mark All as Seen", action: #selector(clearCompletions), keyEquivalent: "")
            clear.target = self
            clear.representedObject = rows
        }
        return menu
    }

    func showCompletions() { present(completionMenu(newOnly: true)) }
    @objc private func clearCompletions(_ sender: NSMenuItem) {
        // A new finish may have arrived while the menu was open.
        if let rows = sender.representedObject as? [Session] { markSeen(rows) }
    }
    @objc private func selectCompletion(_ sender: NSMenuItem) {
        guard let selected = sender.representedObject as? Session,
              let current = snapshot.completedRows.first(where: { $0.id == selected.id && $0.run == selected.run && $0.updated == selected.updated })
        else { openPinned(); return }
        visit(current)
    }

    func showOptions() {
        let menu = NSMenu()
        func add(_ title: String, _ selector: Selector? = nil, checked: Bool = false) {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
            item.target = self
            item.state = checked ? .on : .off
        }
        #if CHIMEBAR_DEV
        add("Simulate Notch", #selector(toggleSimulator), checked: simulateNotch)
        add("Reset & Restart…", #selector(devReset))
        add("Empty", #selector(devEmpty), checked: profile == .empty)
        add("Load Example Data", #selector(devExamples), checked: profile == .examples)
        add("Use Real Agents", #selector(devReal), checked: profile == .live)
        menu.addItem(.separator())
        #endif
        if snapshot.completed > 0 {
            add("✓  Completed (\(snapshot.completed))")
            menu.items.last?.submenu = completionMenu()
            menu.addItem(.separator())
        }
        if !demo {
            add("Settings…", #selector(showSettings))
            menu.items.last?.keyEquivalent = ","
            menu.addItem(.separator())
        }
        add("Menu Bar Only", #selector(toggleOverlay), checked: menuOnly)
        if !menuOnly {
            if style == .pill { add("Use Docked", #selector(useDocked)) }
            else { add("Use Floating Pill", #selector(usePill)) }
            if topAnchor != nil { add("Reveal Menu Bar for 10 Seconds", #selector(revealMenuBar)) }
        }
        if topAnchor == nil && !menuOnly { add("Reset Position", #selector(resetPosition)) }
        menu.addItem(.separator())
        if demo { add("Demo · Example data only") }
        else {
            for source in Source.allCases where !snapshot.unconfiguredSources.contains(source) &&
                (!source.isIntegration || snapshot.installedIntegrations.contains(source)) {
                let info = snapshot.issues[source] ?? (source == .t3 ? "\(snapshot.projects) projects" : "Connected")
                add("\(source.rawValue)   ·   \(info)")
            }
            menu.addItem(.separator())
            add("Connect Agents…", #selector(showSources))
            add("Manage Machines…", #selector(showMachines))
            if plan?.syncPaused == true { add("Resume Sync…", #selector(showPlan)) }
            add("Connections & Saved Chats…", #selector(showConnectionsMenu))
            if account != nil {
                add(pendingDevices > 0 ? "Review Device Request…" : "Account & Devices…", #selector(showAccount))
            } else { add("Sign In to Chimebar…", #selector(showAccount)) }
            if sync != nil {
                add(syncSummary ?? "Device sync")
                add("Machine Setup…", #selector(showMachineSetup))
                add(connections.saved.shareAddress == true ? "Stop Sharing This Mac’s Address" : "Share This Mac’s Address…",
                    #selector(toggleAddressSharing))
                for id in connections.orderedHosts {
                    guard let name = connections.hosts[id] else { continue }
                    add("    " + name + (connections.saved.reviewed(id) ? "  ·  Edit…" : "  ·  Set Up…"), #selector(configureHost))
                    menu.items.last?.representedObject = id
                }
                if account == nil { add("Disconnect This Mac", #selector(disconnect)) }
            } else { add("Pair with File…", #selector(pair)) }
            menu.addItem(.separator())
            add("Completion Banners")
            let choices = NSMenu()
            for (option, title) in [(CompletionBanners.off, "Off"), (.discreet, "Private"), (.detailed, "Show Session and Machine")] {
                let item = choices.addItem(withTitle: title, action: #selector(changeBanners), keyEquivalent: "")
                item.tag = option.rawValue
                item.target = self
                item.state = option == CompletionBanners.current ? .on : .off
            }
            menu.items.last?.submenu = choices
            add("Input and Failure Alerts", #selector(toggleAlerts), checked: alerts)
            add("Refresh now", #selector(refreshNow))
        }
        menu.addItem(.separator())
        add("Customize View…", #selector(customizeView))
        menu.addItem(.separator())
        if !demo { add("Getting Started…", #selector(showWelcome)) }
        if softwareUpdates.available { add("Check for Updates…", #selector(checkForUpdates)) }
        #if CHIMEBAR_DEV
        add("Quit Chimebar Dev", #selector(quit))
        #else
        add("Quit Chimebar", #selector(quit))
        #endif
        present(menu)
    }

    private func present(_ menu: NSMenu) {
        showingMenu = true
        hoverTask?.cancel()
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        showingMenu = false
        if !pinned { hover(false) }
    }

    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func refreshNow() { refresh(force: true) }
    @objc func toggleAddressSharing() {
        guard connections.paired else { return }
        if connections.saved.shareAddress == true {
            connections.change { $0.shareAddress = false }
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, connections.paired, let group = sync else { return }
            let alert = NSAlert()
            guard let address = LocalAddress.thisMac else {
                alert.messageText = "No local address available"
                alert.informativeText = "Check this Mac’s local hostname in System Settings → General → Sharing."
                alert.runModal()
                return
            }
            alert.messageText = "Share this Mac’s address?"
            alert.informativeText = "Paired devices will receive \(address.ssh) in encrypted updates and can save it as a suggestion. This does not enable Remote Login or Screen Sharing. Stopping sharing won’t erase saved copies."
            alert.addButton(withTitle: "Share Address")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            if alert.runModal() == .alertFirstButtonReturn, sync === group {
                connections.change { $0.shareAddress = true }
            }
        }
    }

    private func saveOverlay() {
        if savesSettings, let data = try? JSONEncoder().encode(overlay) {
            UserDefaults.standard.set(data, forKey: "overlaySettings")
        }
    }

    func chooseDisplay(_ id: String?) {
        overlay.preferred = id
        saveOverlay()
        layout()
    }

    func chooseStyle(_ next: OverlayStyle) {
        guard let display else { return }
        overlay.set(next, on: display.id)
        saveOverlay()
        closePanel()
        layout()
    }

    @objc private func useDocked() { chooseStyle(.docked) }
    @objc private func usePill() { chooseStyle(.pill) }

    @objc func toggleOverlay() {
        guard let display else { return }
        overlay.toggleMenu(on: display.id)
        saveOverlay()
        closePanel()
        layout()
    }
    @objc func resetPosition() {
        if let display { overlay.positions.removeValue(forKey: display.id) }
        saveOverlay()
        layout()
    }
    @objc private func changeBanners(_ sender: NSMenuItem) {
        if let mode = CompletionBanners(rawValue: sender.tag) { setBanners(mode) }
    }

    private var canConfigureNotifications: Bool {
        #if CHIMEBAR_DEV
        true
        #else
        notificationCenter != nil && !requestingAlerts
        #endif
    }

    func setBanners(_ mode: CompletionBanners) {
        guard canConfigureNotifications else { return }
        if mode != .off {
            completionStyle = mode
            UserDefaults.standard.set(mode.rawValue, forKey: "completionStyle")
        }
        bannerMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "completionBanners")
        notificationFeedback = nil
        if mode != .off { enableNotifications() }
    }

    @objc func toggleAlerts() {
        guard canConfigureNotifications else { return }
        // Older versions derived completion banners from the alerts preference.
        UserDefaults.standard.set(bannerMode.rawValue, forKey: "completionBanners")
        alerts.toggle()
        UserDefaults.standard.set(alerts, forKey: "alerts")
        notificationFeedback = nil
        if alerts { enableNotifications() }
    }

    func enableNotifications() {
        #if CHIMEBAR_DEV
        notificationAccess = .allowed(banners: true, sounds: true)
        notificationFeedback = "Dev simulates notification permission. No system alerts will be sent."
        #else
        guard let notificationCenter, !requestingAlerts else { return }
        permissionCheck?.cancel()
        requestingAlerts = true
        Task {
            var redirected = false
            notificationAccess = await NotificationAccess.enable(read: readAccess, request: {
                _ = try await notificationCenter.requestAuthorization(options: [.alert, .sound])
            }, openSettings: {
                redirected = true
                openNotificationSettings()
            })
            requestingAlerts = false
            if preferences == nil && !redirected && notificationAccess?.warning != nil {
                presentPreferences(.settings(.alerts))
            }
        }
        #endif
    }

    func openNotificationSettings() {
        let workspace = NSWorkspace.shared
        let urls = NotificationAccess.settingsURLs(bundleID: Bundle.main.bundleIdentifier)
        notificationFeedback = nil
        Task {
            // A cold launch can drop the app-specific link while the sidebar loads.
            let settings = "com.apple.systempreferences"
            if NSRunningApplication.runningApplications(withBundleIdentifier: settings).isEmpty,
               let app = workspace.urlForApplication(withBundleIdentifier: settings) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false
                _ = try? await workspace.openApplication(at: app, configuration: config)
            }
            for url in urls {
                if workspace.open(url) { return }
            }
            notificationFeedback = "Open System Settings → Notifications → Chimebar."
        }
    }

    func testNotification(_ event: AlertEvent) {
        guard event == .attention ? alerts : bannerMode != .off else { return }
        #if CHIMEBAR_DEV
        previewTone(event)
        notificationFeedback = "Simulated test · " + event.title + " · " + tone(for: event).title
        #else
        stopPreview()
        guard let notificationCenter, !requestingAlerts else { return }
        let selection = tone(for: event)
        requestingAlerts = true
        permissionCheck?.cancel()
        Task {
            defer { requestingAlerts = false }
            notificationAccess = await readAccess()
            guard case .allowed = notificationAccess else { return }
            let content = UNMutableNotificationContent()
            content.title = "Chimebar test · " + event.title
            content.body = "This is a test notification. No action needed."
            do {
                content.sound = try selection.resolvedSound()
            } catch {
                notificationFeedback = "Couldn’t load \(selection.title). Choose another sound or import the file again."
                return
            }
            do {
                try await notificationCenter.add(UNNotificationRequest(
                    identifier: "chimebar.test", content: content, trigger: nil))
                notificationFeedback = "\(event.title) test sent · \(selection.title)"
            } catch {
                notificationFeedback = "Couldn’t send the test. Check notification settings."
            }
        }
        #endif
    }

    private func deliver(_ request: UNNotificationRequest?, for row: Session) {
        guard let notificationCenter, let request else { return }
        notificationTargets.register(request, for: row, scope: connections.scope)
        let token = request.identifier
        notificationCenter.add(request) { [weak self] error in
            if error != nil {
                Task { @MainActor in self?.notificationTargets.remove([token]) }
            }
        }
    }

    func openNotification(_ token: String) {
        lastNotificationClick = .now
        reopenTask?.cancel()
        notificationOpen?.cancel()
        notificationOpen = nil
        pendingNotification = nil
        if token == "chimebar.test" { presentPreferences(.settings(.alerts)); return }
        // Handle existing in-memory completion shortcuts as well as system banners.
        if let item = completions.items.first(where: { $0.id == token }) {
            visit(item.session)
            return
        }
        guard notificationTargets.contains(token) else { unavailableNotification(); return }
        if visitNotification(token) { return }
        // macOS can relaunch us from Notification Center before the first
        // local scan or peer snapshot. Wait for that exact thread to arrive.
        pendingNotification = token
        if !updating { refresh(force: false) }
        notificationOpen = Task {
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, pendingNotification == token else { return }
            pendingNotification = nil
            notificationOpen = nil
            unavailableNotification()
        }
    }

    @discardableResult
    private func visitNotification(_ token: String) -> Bool {
        guard let row = notificationTargets.resolve(token, rows: snapshot.rows, scope: connections.scope) else {
            return false
        }
        // The early T3 snapshot can precede its validated thread link.
        if row.source == .t3 && row.link == nil && updating { return false }
        pendingNotification = nil
        notificationOpen?.cancel()
        notificationOpen = nil
        notificationTargets.remove([token])
        visit(row)
        return true
    }

    private func unavailableNotification() {
        let alert = NSAlert()
        alert.messageText = "This thread is no longer available"
        alert.informativeText = "The alert may have expired or the machine running the session may be offline."
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func cursorTargets(in view: NSView) -> [HandRegion] {
        if let target = view as? HandRegion, !target.visibleRect.isEmpty { return [target] }
        return view.subviews.flatMap { cursorTargets(in: $0) }
    }

    // Dispatch to this demo window only. No system input, real preferences or
    // other applications are touched by these drag and menu checks.
    private func demoDrag(by delta: CGSize) -> Bool {
        guard let target = cursorTargets(in: host).first(where: { $0.dragHandle }) else { return false }
        let rect = target.convert(target.visibleRect, to: nil)
        let start = panel.convertPoint(toScreen: CGPoint(x: rect.midX, y: rect.midY))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
            let end = CGPoint(x: start.x + delta.width, y: start.y + delta.height)
            let location = panel.convertPoint(fromScreen: type == .leftMouseDown ? start : end)
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { return false }
            panel.sendEvent(event)
        }
        return drag == nil
    }

    private func verifyEditor() async -> Bool {
        let handles = cursorTargets(in: host).filter { $0.bounds.size == CGSize(width: 26, height: 28) }
            .map { $0.convert($0.visibleRect, to: nil) }.sorted { $0.midY > $1.midY }
        guard handles.count == 2 else { return false }
        let start = handles[0]
        for (type, dy) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseDragged, 6.0),
                           (.leftMouseDragged, 30.0), (.leftMouseUp, 30.0)] {
            guard let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: start.midX, y: start.midY - dy),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { return false }
            panel.sendEvent(event)
            try? await Task.sleep(for: .milliseconds(60))
        }
        guard grouping.levels == [.status, .machine] else { return false }
        let menu = levelMenu(for: nil)
        guard let item = menu.items.first(where: { $0.title == "Project" }) else { return false }
        menu.performActionForItem(at: menu.index(of: item))
        guard grouping.levels == [.status, .machine, .project] else { return false }
        editView { $0.move(.status, to: 2); $0.compact = true }
        try? await Task.sleep(for: .milliseconds(150))
        captureDemo("--capture-stack")
        return grouping.levels == [.machine, .project, .status] && panel.frame.width == 392
    }

    private func verifyPlacement() async -> Bool {
        guard let screen = NSScreen.screens.first else { return false }
        let initial = panel.frame
        let area = screen.visibleFrame.insetBy(dx: 5, dy: 5)
        let bottomLeft = CGRect(origin: area.origin, size: initial.size)
        guard demoDrag(by: CGSize(width: bottomLeft.midX - initial.midX, height: bottomLeft.midY - initial.midY)),
              panel.frame == bottomLeft, !expanded, !pinned else { return false }
        guard demoDrag(by: .zero) else { return false }
        try? await Task.sleep(for: .milliseconds(380))
        guard pinned, expanded, area.contains(panel.frame), panel.frame.contains(bottomLeft) else { return false }
        closePanel()
        try? await Task.sleep(for: .milliseconds(310))
        guard panel.frame == bottomLeft else { return false }
        resetPosition()
        guard panel.frame == initial else { return false }
        openPinned()
        try? await Task.sleep(for: .milliseconds(380))
        let before = panel.frame
        guard demoDrag(by: CGSize(width: -48, height: -40)), pinned,
              panel.frame == before.offsetBy(dx: -48, dy: -40) else { return false }
        resetPosition()
        toggleOverlay()
        try? await Task.sleep(for: .milliseconds(310))
        guard menuOnly, !panel.isVisible, status.button != nil else { return false }
        statusClicked()
        try? await Task.sleep(for: .milliseconds(380))
        guard menuOnly, panel.isVisible, pinned else { return false }
        statusClicked()
        try? await Task.sleep(for: .milliseconds(310))
        guard !panel.isVisible else { return false }
        toggleOverlay()
        guard panel.isVisible, panel.frame == initial else { return false }
        toggleOverlay()
        guard !panel.isVisible else { return false }
        toggleOverlay()
        overlay.preferred = "missing-display"
        layout()
        let fallback = panel.frame == initial
        resetPosition()
        return fallback && panel.isVisible && !NSApp.isActive
    }

    private func verifyTopEdge(docked: Bool) async -> Bool {
        guard let display else { return false }
        #if CHIMEBAR_DEV
        simulateNotch = !docked
        #endif
        overlay.set(.docked, on: display.id)
        let name = docked ? "docked" : "notch"
        snapshot = .dashboardDemo()
        updateStatus()
        layout()
        guard let anchor = topAnchor, anchor.isFlat == docked, anchor.center.y == display.frame.maxY else { return false }
        guard let button = status.button else { return false }
        let title = button.attributedTitle
        func statusMatches(_ showCounts: Bool) -> Bool {
            button.image != nil && button.imagePosition == (showCounts ? .imageLeading : .imageOnly) &&
                (showCounts ? button.attributedTitle.string.contains("✓ ") : button.attributedTitle.length == 0)
        }
        // A refresh must not restore duplicate counters over a visible notch.
        updateStatus()
        guard statusMatches(docked), title.string == button.attributedTitle.string else { return false }
        let compact = panel.frame
        print("\(name) compact \(compact)")
        guard panel.isVisible, compact.height == anchor.height,
              abs(compact.midX - anchor.center.x) <= 0.5, compact.maxY == anchor.center.y,
              compact.width == anchor.compactWidth(snapshot, failure: false, waiting: false) else { return false }
        captureDemo("--capture-\(name)")
        setHoverState(true)
        try? await Task.sleep(for: .milliseconds(500))
        print("\(name) expanded \(panel.frame)")
        guard expanded, !pinned, statusMatches(docked), panel.frame.contains(compact), panel.frame.width >= 392,
              panel.frame.maxY == compact.maxY, panel.frame.height > 200,
              !panel.canBecomeKey, !NSApp.isActive else { return false }
        captureDemo("--capture-\(name)-open")
        openPinned()
        setHoverState(false)
        guard expanded, pinned else { return false }
        closePanel()
        try? await Task.sleep(for: .milliseconds(380))
        guard panel.frame == compact, !expanded, statusMatches(docked) else { return false }
        snapshot.rows.removeAll { $0.phase != .completed }
        layout()
        guard panel.isVisible else { return false }
        snapshot = Snapshot()
        updateStatus()
        layout()
        guard !panel.isVisible, statusMatches(true), button.attributedTitle.string.contains("✓ 0") else { return false }
        snapshot = .dashboardDemo()
        updateStatus()
        toggleOverlay()
        guard menuOnly, !panel.isVisible, statusMatches(true) else { return false }
        toggleOverlay()
        guard panel.frame == compact, panel.isVisible, statusMatches(docked) else { return false }
        #if CHIMEBAR_DEV
        simulateNotch = false
        #endif
        overlay.set(.pill, on: display.id)
        layout()
        return panel.frame.height == 34 && topAnchor == nil && panel.frame.width == pillWidth && statusMatches(true)
    }

    private func captureDemo(_ flag: String) {
        if demo, let index = CommandLine.arguments.firstIndex(of: flag),
           CommandLine.arguments.count > index + 1 {
            let bounds = host.bounds
            if let rep = host.bitmapImageRepForCachingDisplay(in: bounds) {
                host.cacheDisplay(in: bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to:
                    URL(fileURLWithPath: CommandLine.arguments[index + 1]))
            }
        }
    }

    private func verify() {
        Task {
            let activeBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier
            if !expanded { statusClicked() }
            try? await Task.sleep(for: .milliseconds(410))
            layout()
            let dashboardSize = panel.frame.size
            @MainActor func check(_ passed: Bool, _ line: Int = #line) -> Bool {
                if !passed { print("Smoke assertion failed at line \(line), panel \(panel.frame)") }
                return passed
            }
            var ok = panel.isVisible && dashboardSize.width == 392 && dashboardSize.height > 120
                && !panel.canBecomeKey && !NSApp.isActive && status.button != nil
            captureDemo("--capture")
            let targets = cursorTargets(in: host)
            ok = check(targets.count >= 4 && targets.allSatisfy { $0.visibleRect.height <= 54 }) && ok
            if !demo && !snapshot.rows.isEmpty {
                ok = check(targets.contains { $0.bounds.height == 48 }) && ok
            }
            if demo {
                let anchor = panel.frame.maxY
                if let row = snapshot.rows.first(where: { $0.phase == .completed }) {
                    var inbox = Completions()
                    inbox.record(row, now: Date())
                    replaceCompletions(inbox)
                    updateStatus()
                    layout()
                    try? await Task.sleep(for: .milliseconds(150))
                    let shown = status.button?.attributedTitle.string.contains("✓ 1") == true &&
                        panel.frame.height == dashboardSize.height + 48 && panel.frame.maxY == anchor &&
                        completionMenu().items.first?.representedObject as? Session == row
                    captureDemo("--capture-completion")
                    let before = snapshot
                    if let shortcut = inbox.items.first { dismissCompletion(shortcut.id) }
                    try? await Task.sleep(for: .milliseconds(120))
                    let cleared = completions.items.isEmpty && panel.frame.height < dashboardSize.height &&
                        status.button?.attributedTitle.string.contains("✓ 0") == true &&
                        completionMenu().items.isEmpty && snapshot.completed == 0
                    reviewed = ReviewedCompletions()
                    snapshot = before
                    updateStatus()
                    layout()
                    print("Completion badge and shortcut: \(shown && cleared ? "PASS" : "FAIL")")
                    ok = check(shown && cleared) && ok
                } else { ok = false }
                let recent = SessionSection.ID([.machine(nil), .status(.recent)])
                let local = SessionSection.ID([.machine(nil)])
                toggleSection(recent)
                try? await Task.sleep(for: .milliseconds(120))
                let foldedSize = panel.frame.size
                ok = check(foldedSize.height == dashboardSize.height - 48 && panel.frame.maxY == anchor) && ok
                toggleSection(local)
                try? await Task.sleep(for: .milliseconds(120))
                ok = check(panel.frame.height == foldedSize.height - 92 && panel.frame.maxY == anchor) && ok
                toggleSection(local)
                try? await Task.sleep(for: .milliseconds(120))
                ok = check(panel.frame.size == foldedSize) && ok
                toggleSection(recent)
                toggleViewEditor()
                try? await Task.sleep(for: .milliseconds(120))
                captureDemo("--capture-editor")
                ok = check(editingView && panel.frame.height > dashboardSize.height) && ok
                let editorOK = await verifyEditor()
                print("Reorder and add grouping: \(editorOK ? "PASS" : "FAIL")")
                ok = check(editorOK) && ok
                for mode in [SessionGrouping([.project, .machine]), SessionGrouping([.source]),
                             SessionGrouping(), SessionGrouping([.status, .project, .machine, .source]),
                             SessionGrouping([.machine, .status])] {
                    editView { $0 = mode }
                    try? await Task.sleep(for: .milliseconds(80))
                    ok = check(grouping == mode && panel.frame.width == 392 && panel.frame.maxY == anchor) && ok
                }
                toggleViewEditor()
                try? await Task.sleep(for: .milliseconds(120))
                ok = check(panel.frame.size == dashboardSize) && ok

                // A new request must reveal its own machine and status while
                // preserving a fold on the other device.
                let example = snapshot
                let remote = example.rows[0].deviceID
                let attention = SessionSection.ID([.machine(remote), .status(.attention)])
                toggleSection(recent)
                toggleSection(attention)
                toggleSection(.init([.machine(remote)]))
                snapshot = example
                ok = check(collapsed.count == 3) && ok
                snapshot.rows[2].phase = .input
                ok = check(collapsed == [recent]) && ok
                toggleSection(recent)
                snapshot = example
                for index in 1...12 {
                    snapshot.rows.append(Session(.t3, "overflow-\(index)", project: "Atlas",
                                                 name: "Example", phase: .working, updated: Date()))
                }
                layout()
                try? await Task.sleep(for: .milliseconds(100))
                ok = check(panel.frame.height <= 556 && panel.frame.maxY == anchor) && ok
                snapshot = example
                layout()
                try? await Task.sleep(for: .milliseconds(100))
                ok = check(panel.frame.size == dashboardSize) && ok
            }
            closePanel()
            try? await Task.sleep(for: .milliseconds(310))
            layout()
            if snapshot.hasActivity && !menuOnly {
                let pillTargets = cursorTargets(in: host)
                ok = check(panel.isVisible && panel.frame.height == 34 && pillTargets.count == 1) && ok
            } else { ok = ok && !panel.isVisible }
            ok = check(activeBefore == NSWorkspace.shared.frontmostApplication?.processIdentifier) && ok
            print("Chimebar: projects=\(snapshot.projects) running=\(snapshot.running) input=\(snapshot.input) recent=\(snapshot.rows.filter { !$0.phase.ongoing }.count) nativeLinks=\(snapshot.rows.filter { $0.link != nil }.count)")
            let runningT3 = snapshot.rows.filter { $0.source == .t3 && $0.phase == .working }
            let timed = runningT3.filter { $0.duration(now: Date()) != nil }
            print("T3 running timers: \(timed.count)/\(runningT3.count)")
            print("Dashboard \(dashboardSize), pill \(panel.frame.size), active=\(NSApp.isActive) visible=\(panel.isVisible)")
            for (source, reason) in snapshot.issues { print("\(source.rawValue): \(reason)") }
            #if APP_STORE
            // A clean sandbox should show the exact folder it needs for every ungranted source.
            let connected = demo || [Source.t3, .codex, .claude].allSatisfy { source in
                if StoreSources.directory(source) == nil {
                    return snapshot.issues[source] == "Choose ~/" + StoreSources.folder(source) &&
                        !snapshot.rows.contains { $0.source == source && $0.deviceID == nil }
                }
                return snapshot.issues[source] == nil
            }
            #else
            let connected = snapshot.issues[.t3] == nil
            #endif
            if panel.isVisible {
                setHoverState(true)
                try? await Task.sleep(for: .milliseconds(380))
                ok = check(!pinned && panel.frame.size == dashboardSize) && ok
                setHoverState(false)
                try? await Task.sleep(for: .milliseconds(300))
                ok = check(panel.frame.height == 34) && ok
                if demo {
                    // Reversing during the opening animation must not leave an
                    // invisible dashboard-sized window over the user's editor.
                    setHoverState(true)
                    try? await Task.sleep(for: .milliseconds(90))
                    setHoverState(false)
                    try? await Task.sleep(for: .milliseconds(380))
                    ok = check(!expanded && !closing && panel.frame.height == 34) && ok
                    let positioned = await verifyPlacement()
                    print("Dragging and menu bar only: \(positioned ? "PASS" : "FAIL")")
                    ok = check(positioned) && ok
                    let flat = display?.housing == nil
                    let docked = await verifyTopEdge(docked: flat)
                    print("Docked (\(flat ? "flat" : "notch")): \(docked ? "PASS" : "FAIL")")
                    ok = check(docked) && ok
                    #if CHIMEBAR_DEV
                    if flat {
                        let anchored = await verifyTopEdge(docked: false)
                        print("Simulated notch: \(anchored ? "PASS" : "FAIL")")
                        ok = check(anchored) && ok
                    }
                    #endif
                }
            }
            snapshot = Snapshot()
            updateStatus()
            layout()
            ok = check(!panel.isVisible && status.button?.attributedTitle.string.contains("✓ 0") == true) && ok
            statusClicked()
            try? await Task.sleep(for: .milliseconds(380))
            ok = check(panel.isVisible && pinned && panel.frame.height > 200) && ok
            statusClicked()
            try? await Task.sleep(for: .milliseconds(300))
            ok = check(!panel.isVisible && !NSApp.isActive && connected) && ok
            print(ok ? "PASS" : "FAIL")
            exit(ok ? 0 : 1)
        }
    }
}
