import AppKit
import ServiceManagement
import SwiftUI
import PulseCore

struct SettingsGroup<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 13)
            .background(.primary.opacity(0.022), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.secondary.opacity(0.17)))
    }
}

private struct AlertSwitch: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule()
                .fill(configuration.isOn ? Color.pulseAccent : Color.secondary.opacity(0.32))
                .frame(width: 37, height: 22)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).padding(2).frame(width: 22, height: 22)
                        .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: configuration.isOn)
        }
        .buttonStyle(.plain).clickable()
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

private struct SettingSwitch: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: $isOn).labelsHidden()
        }
    }
}

private struct LoginControl: View {
    @ObservedObject var login: LoginItem
    var body: some View {
        SettingSwitch("Launch at login", isOn: Binding(get: { login.registered }, set: login.set))
        if login.status == .requiresApproval {
            HStack {
                Text("Waiting for approval in Login Items.").foregroundStyle(.secondary)
                Spacer()
                Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
            }
        } else if let error = login.error {
            Text(error).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

enum SetupStatus: Equatable {
    case checking, missing, ready(Int), active

    init(snapshot: Snapshot, loading: Bool) {
        let count = snapshot.readySources
        if loading { self = .checking }
        else if !snapshot.rows.isEmpty { self = .active }
        else if count == 0 { self = .missing }
        else { self = .ready(count) }
    }

    var hint: String {
        switch self {
        case .checking: return "Looking for activity on this Mac…"
        case .missing:
            #if APP_STORE
            return "Choose one folder to start monitoring this Mac."
            #else
            return "Start a task in one tool or connect another agent."
            #endif
        case .ready(1): return "One source is ready. You can continue."
        case .ready(let count): return "\(count) sources are ready. You can continue."
        case .active: return "Click a session to open it or see ways to continue."
        }
    }
}

struct SourceHealth {
    let source: Source
    let issue: String?
    let loading: Bool
    let unconfigured: Bool
    let projects: Int

    init(_ source: Source, snapshot: Snapshot, loading: Bool) {
        self.source = source
        self.issue = snapshot.issues[source]
        self.unconfigured = snapshot.unconfiguredSources.contains(source)
        self.projects = snapshot.projects
        self.loading = loading
    }

    var label: String {
        if loading { return "Checking…" }
        if unconfigured { return "Not detected" }
        if let issue { return issue.contains("projects unavailable") ? "Limited" : "Unavailable" }
        return "Ready"
    }

    var message: String {
        if loading { return "Checking local activity…" }
        if unconfigured { return "Start a task in \(source.rawValue) to connect." }
        if let issue {
            #if APP_STORE
            return issue
            #else
            switch source {
            case .t3: return issue + ". Open T3 Code on this Mac and check again."
            case .claude: return "Open Claude Code in Terminal and start a task."
            case .codex: return "Open Codex and start a task on this Mac."
            default: return issue
            }
            #endif
        }
        switch source {
        case .t3: return projects == 1 ? "Watching 1 local project" : "Watching \(projects) local projects"
        case .claude: return "Watching Claude Code sessions"
        case .codex: return "Reading local turn metadata"
        default: return "Watching local events"
        }
    }
}

struct PreferencesView: View {
    @ObservedObject var controller: Controller
    @ObservedObject var navigation: PreferencesWindow
    @State private var showUpdates = false
    @State private var moreAgents = false
    @State private var copiedSetup = false
    @State private var showCollector = false
    #if !APP_STORE
    @StateObject private var discovery = AgentDiscovery()
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            switch navigation.page {
            case .guide(let step):
                guide(step)
                    .id(step).transition(.opacity)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 80)
                Divider()
                footer(step)
            case .settings(let tab):
                settings(tab)
            }
        }
        .frame(width: 728, height: 556)
        #if CHIMEBAR_DEV
        .padding(.top, 46)
        .overlay(alignment: .top) { DevToolbar(controller: controller) }
        #endif
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: navigation.page, initial: true) { _, page in
            if page == .settings(.alerts) || page == .guide(.preferences) { controller.checkNotificationSettings() }
        }
        .toggleStyle(.switch)
        .tint(Color.pulseAccent)
        #if !APP_STORE
        .sheet(isPresented: $showCollector) { CollectorSetup(controller: controller, model: CollectorSetupModel()) }
        #endif
    }

    private var setupStatus: SetupStatus {
        SetupStatus(snapshot: controller.snapshot, loading: controller.loading)
    }

    @ViewBuilder private func guide(_ step: GuideStep) -> some View {
        switch step {
        case .welcome:
            VStack(spacing: 22) {
                VStack(spacing: 8) {
                    Text("Your agents, at a glance").font(.system(size: 26, weight: .semibold)).tracking(-0.8)
                        .accessibilityAddTraits(.isHeader)
                    Text("Check the counts in your menu bar. Click the Chimebar icon to see each task.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary).font(.system(size: 14))
                }
                SetupPreview(snapshot: controller.snapshot, loading: controller.loading)
                Text("Monitoring this Mac is free. No account needed.").foregroundStyle(.secondary)
            }
        case .sources:
            sourcePane.padding(.top, 23)
        case .preferences:
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    SetupHeading("Make Chimebar yours", "Choose where to see activity. The menu bar is always available.")
                    DisplayChoice(controller: controller)
                    LoginControl(login: navigation.login)
                    notificationControls
                    testControls
                    Label("Add another Mac or Linux VM anytime in Settings → Machines.", systemImage: "desktopcomputer")
                        .font(.callout).foregroundStyle(.secondary)
                }.padding(.vertical, 12).padding(.horizontal, 3)
            }.onDisappear { controller.stopPreview() }
        }
    }

    private var machineHeading: some View {
        SetupHeading("Work across machines", "Sync is optional. Each machine monitors the tools running there.")
    }

    private var sourcePane: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 24) {
                sourceTab("Built-in", icon: "desktopcomputer", more: false)
                sourceTab("More agents", icon: "puzzlepiece.extension", more: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .bottom) { Divider() }
            ScrollView {
                if moreAgents {
                    #if APP_STORE
                    IntegrationSettings(controller: controller).padding(.trailing, 4)
                    #else
                    IntegrationSettings(controller: controller, discovery: discovery).padding(.trailing, 4)
                    #endif
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        #if APP_STORE
                        SetupHeading("Connect your agents", "Choose a folder for each app you use.\nYou can revoke read access anytime.")
                        #else
                        SetupHeading("Your agents on this Mac", "Chimebar tracks session status without saving messages.")
                        #endif
                        sources
                        Button { moreAgents = true } label: {
                            Label(moreAgentsLabel, systemImage: "plus.circle")
                        }.buttonStyle(.plain).foregroundStyle(Color.pulseAccent).clickable()
                    }.padding(.trailing, 4)
                }
            }.id(moreAgents)
        }
        #if !APP_STORE
        #if CHIMEBAR_DEV
        .task(id: controller.profile) { await discovery.update(controller) }
        #else
        .task { await discovery.update(controller) }
        #endif
        #endif
    }

    private var moreAgentsLabel: String {
        #if !APP_STORE
        let names = discovery.suggestions.map(\.rawValue)
        if !names.isEmpty { return "Detected " + names.joined(separator: ", ") + " · Set up" }
        #endif
        return "Connect Cursor, Gemini CLI, OpenCode or Copilot CLI"
    }

    private func sourceTab(_ title: String, icon: String, more: Bool) -> some View {
        let active = moreAgents == more
        return Button { moreAgents = more } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? Color.pulseAccent : .secondary)
                .padding(.horizontal, 3).padding(.bottom, 11).padding(.top, 3)
                .contentShape(Rectangle())
                .overlay(alignment: .bottom) {
                    Capsule().fill(active ? Color.pulseAccent : .clear).frame(height: 2)
                }
        }
        .buttonStyle(.plain).clickable()
        .accessibilityAddTraits(active ? .isSelected : [])
        .onMoveCommand { direction in
            if direction == .right { moreAgents = true }
            if direction == .left { moreAgents = false }
        }
    }

    private func footer(_ step: GuideStep) -> some View {
        HStack {
            if step == .welcome {
                Button(setupStatus == .active ? step.forward : "Open Dashboard") {
                    if setupStatus == .active { move(1) } else { navigation.finish() }
                }.buttonStyle(PulseAction())
            } else {
                Button { move(-1) } label: { Label("Back", systemImage: "chevron.left") }.buttonStyle(.plain).clickable()
            }
            Spacer()
            if step == .sources && setupStatus == .active {
                Button("Open Dashboard") { navigation.finish() }.buttonStyle(.link)
            }
            Button(forwardLabel(step)) {
                if step == .welcome && setupStatus == .active { navigation.finish() }
                else { move(1) }
            }.keyboardShortcut(.defaultAction).buttonStyle(PulseAction(primary: true))
        }
        .overlay {
            HStack(spacing: 6) {
                ForEach(GuideStep.allCases, id: \.self) { item in
                    Capsule().fill(item.rawValue <= step.rawValue ? Color.pulseAccent : .secondary.opacity(0.25))
                        .frame(width: item == step ? 18 : 6, height: 6)
                }
            }.accessibilityElement(children: .ignore)
                .accessibilityLabel("Step \(step.rawValue + 1) of \(GuideStep.allCases.count)")
        }
        .padding(.horizontal, 32).frame(height: 66)
    }

    private func forwardLabel(_ step: GuideStep) -> String {
        if step == .welcome && setupStatus == .active { return "Open Dashboard" }
        if step == .sources && setupStatus == .missing { return "Set Up Later" }
        return step.forward
    }

    private func move(_ offset: Int) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { navigation.move(offset) }
    }

    private var sources: some View {
        let order = Source.builtIn.sorted {
            !controller.snapshot.unconfiguredSources.contains($0) && controller.snapshot.unconfiguredSources.contains($1)
        }
        return VStack(spacing: 14) {
            SettingsGroup {
                ForEach(order, id: \.self) { source in
                    let health = SourceHealth(source, snapshot: controller.snapshot, loading: controller.loading)
                    if source != order.first { Divider() }
                    #if APP_STORE
                    let authorized = StoreSources.directory(source) != nil
                    #endif
                    HStack(spacing: 12) {
                        Badge(source: source).background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(source.rawValue).fontWeight(.semibold)
                            #if APP_STORE
                            if !authorized {
                                FolderPath(source: source)
                            } else {
                                Text(health.message).font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            #else
                            Text(health.message).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            #endif
                        }
                        Spacer(minLength: 4)
                        #if APP_STORE
                        Button(authorized ? "Disconnect" : "Choose Folder…") {
                            controller.chooseSource(source, remove: authorized)
                        }.buttonStyle(PulseAction(primary: !authorized))
                        #else
                        HStack(spacing: 6) {
                            Circle().fill(health.loading || health.unconfigured ? Color.secondary : health.issue == nil ? Color.pulseAccent : .orange)
                                .frame(width: 7, height: 7)
                            Text(health.label).font(.system(size: 11, weight: .medium))
                        }.fixedSize().padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.primary.opacity(0.05), in: Capsule())
                        #endif
                    }.frame(minHeight: 47)
                }
            }
            HStack {
                Text(setupStatus == .active ? "Sessions are visible in your dashboard." : setupStatus.hint)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Check Again") {
                    controller.refresh(force: true)
                    #if !APP_STORE
                    Task { await discovery.update(controller) }
                    #endif
                }.buttonStyle(PulseAction()).disabled(controller.loading)
            }
        }
    }

    @ViewBuilder private var notificationNotice: some View {
        let access = controller.notificationAccess
        if let warning = access?.warning {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "bell.slash.fill")
                    .foregroundStyle(Color.orange).font(.system(size: 16))
                VStack(alignment: .leading, spacing: 3) {
                    Text(warning.title).fontWeight(.semibold)
                    Text(warning.detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if access == .unavailable {
                    Button("Try Again", action: controller.enableNotifications).buttonStyle(PulseAction())
                }
                Button("Open Settings", action: controller.openNotificationSettings)
                    .buttonStyle(PulseAction(primary: true))
                    .help("Open System Settings → Notifications → Chimebar")
            }
            .padding(12)
            .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var attentionEnabled: Binding<Bool> {
        Binding(get: { controller.alerts }, set: { value in
            if value != controller.alerts { controller.toggleAlerts() }
        })
    }

    private var completionEnabled: Binding<Bool> {
        Binding(get: { controller.bannerMode != .off }, set: { value in
            controller.setBanners(value ? controller.completionStyle : .off)
        })
    }

    @ViewBuilder private var notificationControls: some View {
        notificationNotice
        SettingsGroup {
            alertRow(.attention, enabled: attentionEnabled)
            Divider()
            alertRow(.completion, enabled: completionEnabled)
        }.disabled(controller.requestingAlerts)
        if let message = controller.notificationFeedback {
            Text(message).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func alertRow(_ event: AlertEvent, enabled: Binding<Bool>) -> some View {
        let attention = event == .attention
        let tone = controller.tone(for: event)
        let playing = controller.previewing == event
        let accent = attention ? Color.orange : Color.pulseAccent
        return HStack(spacing: 10) {
            Image(systemName: attention ? "bell.fill" : "checkmark.circle.fill")
                .font(.system(size: 16, weight: .medium)).foregroundStyle(accent)
                .frame(width: 34, height: 34)
                .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(event.title).font(.system(size: 13, weight: .semibold))
                Text(attention ? "Input requests and failures" : "When an agent finishes")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                ForEach([AlertTone.chime, .bloom, .system, .silent], id: \.title) { choice in
                    Button {
                        controller.chooseTone(choice, for: event)
                    } label: {
                        if choice == tone { Label(choice.title, systemImage: "checkmark") }
                        else { Text(choice.title) }
                    }
                }
                Divider()
                if case .custom = tone { Label("Custom", systemImage: "checkmark") }
                Button("Choose Audio File…") { controller.importTone(for: event) }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: tone == .silent ? "speaker.slash" : "waveform")
                        .foregroundStyle(Color.pulseAccent)
                    Text(tone.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 2)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10).frame(width: 160, height: 32)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.1)))
                .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().clickable()
            .accessibilityLabel(event.title + " sound").accessibilityValue(tone.title)
            Button { controller.previewTone(event) } label: {
                Image(systemName: playing ? "stop.fill" : "play.fill")
                    .font(.system(size: 11)).padding(.leading, playing ? 0 : 2)
                    .frame(width: 30, height: 30).background(Color.primary.opacity(0.065), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain).disabled(tone == .silent).clickable(tone != .silent)
            .help(playing ? "Stop preview" : tone == .silent ? "Sound is off" : "Preview " + tone.title)
            .accessibilityLabel(playing ? "Stop preview" : "Preview " + event.title + " sound")
            Toggle(event.title, isOn: enabled).labelsHidden().toggleStyle(AlertSwitch())
                .padding(.leading, 6)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var testControls: some View {
        if case .allowed = controller.notificationAccess {
            HStack {
                if controller.alerts && controller.bannerMode != .off {
                    Menu {
                        ForEach(AlertEvent.allCases, id: \.rawValue) { event in
                            Button(event.title + " · " + controller.tone(for: event).title) {
                                controller.testNotification(event)
                            }
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Text("Send test").fontWeight(.medium)
                            Image(systemName: "chevron.down").font(.caption)
                        }
                        .padding(.horizontal, 12).frame(height: 29)
                        .background(Color.primary.opacity(0.065), in: Capsule())
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().clickable()
                } else {
                    Button("Send test") { controller.testNotification(controller.alerts ? .attention : .completion) }
                        .buttonStyle(PulseAction()).disabled(!controller.alerts && controller.bannerMode == .off)
                }
                Spacer()
                #if CHIMEBAR_DEV
                Text("Dev · Simulated notifications").font(.callout).foregroundStyle(.secondary)
                #else
                if controller.notificationAccess?.warning == nil {
                    Button(action: controller.openNotificationSettings) {
                        HStack(spacing: 4) {
                            Text("macOS settings")
                            Image(systemName: "arrow.up.right").font(.caption)
                        }
                    }.buttonStyle(.plain).foregroundStyle(Color.pulseAccent).clickable()
                }
                #endif
            }.disabled(controller.requestingAlerts)
        } else if controller.notificationAccess == .unrequested {
            #if CHIMEBAR_DEV
            Text("Dev simulates alerts and launch at login. Sound previews play on this Mac.")
                .font(.callout).foregroundStyle(.secondary)
            #else
            Text("Preview a sound with ▶. Turn on an alert and choose Allow to send a test.")
                .font(.callout).foregroundStyle(.secondary)
            #endif
        }
    }

    private func machineRow(_ title: String, detail: String, button: String, primary: Bool = true,
                            action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.semibold)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(action: action) {
                Text(button).fixedSize().frame(minWidth: primary ? 133 : 141)
            }.buttonStyle(PulseAction(primary: primary))
        }
    }

    private var canInstallVM: Bool {
        #if APP_STORE
        false
        #else
        controller.signedIn
        #endif
    }

    private var machines: some View {
        SettingsGroup {
            machineRow(controller.signedIn ? "Chimebar account" : controller.syncSummary == nil ? "This Mac only" : "File sync",
                       detail: controller.syncSummary ?? "Activity stays on this Mac.",
                       button: controller.signedIn ? "Account & Devices…" : "Sign In…") { controller.showAccount() }
            if controller.collectorAccess?.needsServiceMigration == true {
                Text("This Mac is still connected to the earlier beta. Keep it signed in until you’re ready to pair all devices again.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if controller.pendingDevices > 0 {
                Button("Review device request…") { controller.showAccount() }
                    .buttonStyle(PulseAction(primary: true))
            }
            if controller.plan?.syncPaused == true {
                Button("View Chimebar Pro…") { navigation.select(.settings(.plan)) }
                    .buttonStyle(PulseAction(primary: true))
            }
            Divider()
            machineRow("Another Mac", detail: "Install Chimebar there and sign in with the same account. Match the codes before approving it here.",
                       button: "Copy Setup Link", primary: false) {
                NSPasteboard.general.clearContents()
                copiedSetup = NSPasteboard.general.setString("https://chimebar.com/setup.html", forType: .string)
            }
            if copiedSetup {
                Label("Setup link copied. Open it on the other Mac.", systemImage: "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(Color.pulseAccent)
                    .task {
                        try? await Task.sleep(for: .seconds(4))
                        copiedSetup = false
                    }
            }
            Divider()
            if canInstallVM {
                machineRow("Linux VM", detail: "Install a background helper using SSH. You can close SSH after setup.",
                           button: "Add or Manage VM…") { showCollector = true }
            } else {
                machineRow("Linux VM", detail: controller.signedIn
                           ? "Run the helper on the VM as the user running your agents, then approve it here."
                           : "Sign in on this Mac first. Use the same Linux user as your agents on the VM.",
                           button: "VM Instructions ↗", primary: false) {
                    NSWorkspace.shared.open(URL(string: "https://github.com/Milbo-LLC/chimebar/blob/main/collector/README.md#connect-a-linux-vm")!)
                }
            }
            if controller.syncSummary == nil {
                Divider()
                Button("Pair with a file…") { controller.pair() }.buttonStyle(.plain).foregroundStyle(Color.pulseAccent).clickable()
            } else {
                Divider()
                machineRow("Remote access", detail: "Open sessions on another machine.",
                           button: "Set Up Access…") { controller.showMachineSetup() }
            }
        }
    }

    private func sidebar(_ tab: SettingsTab) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                ActivityMark(motion: controller.motion)
                Text("Chimebar").font(.system(size: 17, weight: .semibold)).tracking(-0.6)
            }.padding(.horizontal, 10).frame(height: 44)
                .background { Ribbon().opacity(0.19).allowsHitTesting(false) }
            Button { navigation.finish() } label: {
                Label("Dashboard", systemImage: "chevron.left")
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(Color.mintPulse).clickable()
            Divider().overlay(.white.opacity(0.12)).padding(.vertical, 9)
            ForEach(SettingsTab.allCases, id: \.self) { item in
                Button {
                    navigation.select(.settings(item))
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.icon).frame(width: 17)
                        Text(item.rawValue).fontWeight(item == tab ? .semibold : .regular)
                        Spacer(minLength: 0)
                        if item == .machines && controller.pendingDevices > 0 {
                            Circle().fill(Color.amberPulse).frame(width: 7, height: 7)
                        }
                    }.frame(height: 35).padding(.horizontal, 10)
                        .background(item == tab ? mint.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 9))
                        .foregroundStyle(item == tab ? mint : .white.opacity(0.84)).contentShape(Rectangle())
                }.buttonStyle(PressFeedback()).clickable().accessibilityAddTraits(item == tab ? .isSelected : [])
            }
            Spacer()
            Button { navigation.select(.guide(.welcome)) } label: {
                Label("Getting Started", systemImage: "book")
            }.buttonStyle(.plain).foregroundStyle(Color.soft).clickable().padding(10)
        }
        .padding(12).frame(width: 175).foregroundStyle(.white)
        .background(LinearGradient(colors: [Color(red: 0.11, green: 0.19, blue: 0.20), .pulseInk],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .disabled(navigation.editingMachine)
    }

    private func settings(_ tab: SettingsTab) -> some View {
        HStack(spacing: 0) {
            sidebar(tab)
            VStack(alignment: .leading, spacing: 17) {
                HStack {
                    Text(tab.rawValue).font(.system(size: 22, weight: .semibold)).tracking(-0.6)
                    Spacer()
                    Button("Done") { navigation.window.performClose(nil) }
                        .keyboardShortcut(.cancelAction).buttonStyle(PulseAction(primary: true))
                        .disabled(navigation.editingMachine)
                }
                if tab != .connections { Divider() }
                pane(tab).id(tab)
                Spacer(minLength: 0)
            }.padding(22).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private func pane(_ tab: SettingsTab) -> some View {
            switch tab {
            case .general:
                DisplayChoice(controller: controller)
                SettingsGroup {
                    LoginControl(login: navigation.login)
                    Divider()
                    SettingSwitch("Compact session rows", isOn: Binding(get: { controller.grouping.compact },
                        set: { value in controller.editView { $0.compact = value } }))
                    SettingSwitch("Show recently finished sessions", isOn: Binding(get: { controller.grouping.showFinished },
                        set: { value in controller.editView { $0.showFinished = value } }))
                    Divider()
                    HStack {
                        Button("Reset Position") { controller.resetPosition() }.buttonStyle(PulseAction())
                            .disabled(controller.topAnchor != nil || controller.menuOnly)
                        Spacer()
                        Button("Customize Dashboard…") { navigation.window.close(); controller.customizeView() }.buttonStyle(PulseAction())
                    }
                }
                updates
            case .connections:
                let route = navigation.route
                ConnectionsView(model: controller.connections, row: route.row, machines: route.machines,
                                host: route.host, editing: $navigation.editingMachine, onOpened: controller.markOpened)
                    .id(route.id)
            case .sources:
                sourcePane
            case .alerts:
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        notificationControls
                        BannerPreview(style: Binding(get: { controller.completionStyle }, set: controller.setCompletionStyle),
                                      enabled: controller.bannerMode != .off)
                            .disabled(controller.requestingAlerts)
                        Divider()
                        testControls
                    }.padding(2)
                }.onDisappear { controller.stopPreview() }
            case .plan:
                #if APP_STORE
                ScrollView {
                    PlanView(controller: controller) { navigation.select(.settings(.machines)) }
                        .padding(.trailing, 4).padding(.vertical, 2)
                }.onAppear { if controller.signedIn { controller.checkDevices() } }
                #else
                PlanView(controller: controller) { navigation.select(.settings(.machines)) }
                #endif
            case .machines:
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        machineHeading
                        machines
                        let hosts = controller.onlineMachines
                        if !hosts.isEmpty {
                            Text("Online now").font(.headline)
                            SettingsGroup {
                                ForEach(hosts.keys.sorted { (hosts[$0] ?? "") < (hosts[$1] ?? "") }, id: \.self) { id in
                                    HStack(spacing: 9) {
                                        Circle().fill(Color.pulseAccent).frame(width: 7, height: 7)
                                        Text(hosts[id] ?? "").lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        let count = controller.snapshot.rows.filter { $0.deviceID == id }.count
                                        Text(count == 1 ? "1 session" : "\(count) sessions").foregroundStyle(.secondary)
                                        if let date = controller.lastUpdate(for: id) {
                                            Text(date, style: .time).foregroundStyle(.secondary)
                                                .help("Last update from this machine")
                                        }
                                    }
                                }
                            }
                        }
                        if controller.syncSummary != nil {
                            SettingsGroup {
                                SettingSwitch("Share this Mac’s address", isOn: Binding(
                                    get: { controller.connections.saved.shareAddress == true },
                                    set: { _ in controller.toggleAddressSharing() }))
                            }
                        }
                    }.padding(2)
                }
            }
    }

    @ViewBuilder private var updates: some View {
                if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                   Bundle.main.bundleURL.pathExtension == "app" {
                    Button { showUpdates.toggle() } label: {
                        let suffix = (Bundle.main.object(forInfoDictionaryKey: "AgentPulsePrerelease") as? String).map { "-" + $0 } ?? ""
                        Label("Chimebar " + version + suffix, systemImage: "arrow.triangle.2.circlepath")
                            .font(.callout).foregroundStyle(.secondary)
                    }.buttonStyle(.plain).clickable().help("Software Updates")
                        .popover(isPresented: $showUpdates, arrowEdge: .top) {
                            UpdatesPanel(updates: controller.softwareUpdates)
                        }
                }
    }
}

/// A shared surround for native text and password editors. The editor keeps its
/// own first responder, text selection, keyboard navigation and accessibility.
struct ConnectionField<Content: View>: View {
    let icon: String
    let focused: Bool
    var invalid = false
    @ViewBuilder var content: Content
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let border = invalid ? Color.red : focused ? .pulseAccent : Color.primary.opacity(hovering ? 0.3 : 0.16)
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium)).frame(width: 17)
                .foregroundStyle(focused ? Color.pulseAccent : .secondary).accessibilityHidden(true)
            content
        }
        .font(.system(size: 13))
        .textFieldStyle(.plain)
        .padding(.leading, 11).padding(.trailing, 9)
        .frame(minHeight: 38)
        .background { shape.fill(scheme == .dark ? Color.white.opacity(0.055) : Color.white).allowsHitTesting(false) }
        .overlay(shape.strokeBorder(border, lineWidth: focused ? (differentiate ? 2 : 1.5) : 1)
            .allowsHitTesting(false))
        .background(shape.inset(by: -2).fill(focused ? Color.pulseAccent.opacity(0.10) : .clear).allowsHitTesting(false))
        .onHover { hovering = $0 }
    }
}
