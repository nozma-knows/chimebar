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
        let count = Source.allCases.filter { snapshot.issues[$0] == nil }.count
        if loading { self = .checking }
        else if !snapshot.rows.isEmpty { self = .active }
        else if count == 0 { self = .missing }
        else { self = .ready(count) }
    }

    var hint: String {
        switch self {
        case .checking: return "Looking for activity on this Mac…"
        case .missing: return "Start a session in any one app, then check again."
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
    let projects: Int

    init(_ source: Source, snapshot: Snapshot, loading: Bool) {
        self.source = source
        self.issue = snapshot.issues[source]
        self.projects = snapshot.projects
        self.loading = loading
    }

    var label: String {
        if loading { return "Checking…" }
        if let issue { return issue.contains("projects unavailable") ? "Limited" : "Unavailable" }
        return "Ready"
    }

    var message: String {
        if loading { return "Checking local activity…" }
        if let issue {
            switch source {
            case .t3: return issue + ". Open T3 Code on this Mac and check again."
            case .claude: return "Open Claude Code in Terminal and start a task."
            case .codex: return "Open Codex and start a task on this Mac."
            }
        }
        switch source {
        case .t3: return projects == 1 ? "Watching 1 local project" : "Watching \(projects) local projects"
        case .claude: return "Reading sessions from the Claude Code CLI"
        case .codex: return "Reading local turn metadata"
        }
    }
}

struct PreferencesView: View {
    @ObservedObject var controller: Controller
    @ObservedObject var navigation: PreferencesWindow
    @State private var showUpdates = false
    @State private var showCollector = false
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
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: navigation.page, initial: true) { _, page in
            if page == .settings(.alerts) || page == .guide(.preferences) { controller.checkNotificationSettings() }
        }
        .toggleStyle(.switch)
        .tint(Color.pulseAccent)
        .sheet(isPresented: $showCollector) { CollectorSetup(controller: controller, model: CollectorSetupModel()) }
    }

    private var setupStatus: SetupStatus {
        SetupStatus(snapshot: controller.snapshot, loading: controller.loading)
    }

    @ViewBuilder private func guide(_ step: GuideStep) -> some View {
        switch step {
        case .welcome:
            VStack(spacing: 18) {
                SetupPreview()
                VStack(spacing: 8) {
                    Text("Your agents, at a glance").font(.system(size: 26, weight: .semibold)).tracking(-0.8)
                        .accessibilityAddTraits(.isHeader)
                    Text("Track T3 Code, Claude Code and Codex from your menu bar.\nLocal monitoring is free. No sign-in required.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary).font(.system(size: 14))
                        .lineSpacing(2)
                }
                Label("Click the preview to collapse or expand it", systemImage: "cursorarrow.click")
                    .font(.callout).foregroundStyle(Color.pulseAccent)
            }
        case .sources:
            sourcePane
        case .preferences:
            VStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Choose where to see activity").font(.system(size: 22, weight: .semibold))
                        .tracking(-0.6).accessibilityAddTraits(.isHeader)
                    Text("Counts stay in the menu bar. The floating pill hides when idle.")
                        .foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                DisplayChoice(controller: controller)
                SettingsGroup {
                    LoginControl(login: navigation.login)
                    Divider()
                    notificationControls
                }
            }
        case .machines:
            VStack(spacing: 16) {
                machineHeading
                ViewThatFits(in: .vertical) {
                    machines.fixedSize(horizontal: false, vertical: true)
                    ScrollView { machines }
                }
            }
        case .ready:
            VStack(spacing: 18) {
                HStack(spacing: 10) {
                    AgentMark().frame(width: 21, height: 18)
                    Text("\(controller.snapshot.running)")
                    Image(systemName: "hand.raised.fill")
                    Text("\(controller.snapshot.input)")
                    Image(systemName: "checkmark")
                    Text("\(controller.snapshot.completed)")
                }.font(.system(size: 17, weight: .medium)).monospacedDigit()
                    .foregroundStyle(.white).padding(.horizontal, 22).padding(.vertical, 12)
                    .background(Color.pulseInk, in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.22)))
                    .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
                    .frame(maxWidth: .infinity).frame(height: 94)
                    .background { BrandBackdrop() }.clipShape(RoundedRectangle(cornerRadius: 15))
                    .accessibilityLabel("Menu bar counts for running, needs input and completed")
                VStack(spacing: 6) {
                    Text("Chimebar is in your menu bar").font(.system(size: 22, weight: .semibold))
                        .tracking(-0.6).accessibilityAddTraits(.isHeader)
                    Text("Open the dashboard and click the gear for settings.").foregroundStyle(.secondary)
                }
                SettingsGroup {
                    tip(nil, "Running", "Agents working right now")
                    Divider()
                    tip("hand.raised.fill", "Needs input", "Sessions waiting for your response")
                    Divider()
                    tip("checkmark", "Completed", "Finished in the last 15 minutes")
                }
                if setupStatus == .missing {
                    Button("Review sources") { navigation.select(.guide(.sources)) }.buttonStyle(.link)
                } else {
                    Text(controller.snapshot.rows.isEmpty && !controller.loading
                         ? "Start a task in a connected app to see your first session." : setupStatus.hint)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var machineHeading: some View {
        let detail = if controller.signedIn {
            "Manage your Macs and Linux workspaces."
        } else if navigation.page.inGuide {
            "Connect another Mac or Linux workspace.\nYou can also do this later in Settings."
        } else {
            "See activity from your Macs and Linux workspaces in one dashboard."
        }
        return SetupHeading("Work across machines", detail)
    }

    private var sourcePane: some View {
        VStack(spacing: 14) {
            SetupHeading("Your agents on this Mac", "Chimebar checks local activity without reading chat messages.")
            sources
        }
    }

    private func footer(_ step: GuideStep) -> some View {
        HStack {
            if step == .welcome {
                Button("Open Dashboard") { navigation.finish() }.buttonStyle(.plain).foregroundStyle(.secondary).clickable()
            } else {
                Button { move(-1) } label: { Label("Back", systemImage: "chevron.left") }.buttonStyle(.plain).clickable()
            }
            Spacer()
            if step == .sources && setupStatus == .active {
                Button("Open Dashboard") { navigation.finish() }.buttonStyle(.link)
            }
            Button(forwardLabel(step)) { move(1) }
                .keyboardShortcut(.defaultAction).buttonStyle(PulseAction(primary: true))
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
        if step == .machines && controller.syncSummary == nil { return "Use This Mac Only" }
        if step == .sources && setupStatus == .missing { return "Set Up Later" }
        return step.forward
    }

    private func move(_ offset: Int) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { navigation.move(offset) }
    }

    private func tip(_ icon: String?, _ label: String, _ detail: String) -> some View {
        HStack(spacing: 10) {
            Group {
                if let icon { Image(systemName: icon) }
                else { AgentMark().frame(width: 16, height: 14) }
            }.frame(width: 22).foregroundStyle(Color.pulseAccent)
            Text(label).fontWeight(.medium)
            Spacer()
            Text(detail).foregroundStyle(.secondary)
        }.frame(minHeight: 22)
    }

    private var sources: some View {
        VStack(spacing: 14) {
            SettingsGroup {
                ForEach(Source.allCases, id: \.self) { source in
                    let health = SourceHealth(source, snapshot: controller.snapshot, loading: controller.loading)
                    if source != Source.allCases.first { Divider() }
                    HStack(spacing: 12) {
                        Badge(source: source).background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(source.rawValue).fontWeight(.semibold)
                            Text(health.message).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        HStack(spacing: 6) {
                            Circle().fill(health.loading ? Color.secondary : health.issue == nil ? Color.pulseAccent : .orange)
                                .frame(width: 7, height: 7)
                            Text(health.label).font(.system(size: 11, weight: .medium))
                        }.fixedSize().padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.primary.opacity(0.05), in: Capsule())
                    }.frame(minHeight: 47)
                }
            }
            HStack {
                Text(setupStatus == .active ? "You only need one source to get started." : setupStatus.hint)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Check Again") { controller.refresh(force: true) }.buttonStyle(PulseAction()).disabled(controller.loading)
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
        Group {
            if navigation.page.inGuide {
                SettingSwitch("Input and failure alerts", isOn: attentionEnabled)
                Divider()
                SettingSwitch("Completion banners", isOn: completionEnabled)
            } else {
                SettingsGroup {
                    alertRow(.attention, enabled: attentionEnabled)
                    Divider()
                    alertRow(.completion, enabled: completionEnabled)
                }
            }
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
                if controller.notificationAccess?.warning == nil {
                    Button(action: controller.openNotificationSettings) {
                        HStack(spacing: 4) {
                            Text("macOS settings")
                            Image(systemName: "arrow.up.right").font(.caption)
                        }
                    }.buttonStyle(.plain).foregroundStyle(Color.pulseAccent).clickable()
                }
            }.disabled(controller.requestingAlerts)
        } else if controller.notificationAccess == .unrequested {
            Text("Turn on an alert, then choose Allow when macOS asks.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var machines: some View {
        SettingsGroup {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(controller.signedIn ? "Chimebar account" : controller.syncSummary == nil ? "This Mac only" : "File sync")
                        .fontWeight(.semibold)
                    Text(controller.syncSummary ?? "Activity stays on this Mac.").foregroundStyle(.secondary)
                }
                Spacer()
                Button(controller.signedIn ? "Account & Devices…" : "Sign In…") { controller.showAccount() }
                    .buttonStyle(PulseAction(primary: true))
            }
            Divider()
            if controller.collectorAccess?.needsServiceMigration == true {
                Text("This Mac is still connected to the earlier beta. Keep it signed in until you’re ready to pair all devices again.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if controller.pendingDevices > 0 {
                Button("Review device request…") { controller.showAccount() }
            }
            Text(controller.signedIn
                 ? "To add a Mac, sign in there with the same account and approve it here."
                 : "Cloud sync is optional. Sign in on both Macs, then compare the codes and approve the new Mac here. You can add Linux over SSH after sign-in.")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            if controller.plan?.syncPaused == true {
                Button("View Chimebar Pro…") { navigation.select(.settings(.plan)) }
                    .buttonStyle(PulseAction(primary: true))
            }
            if controller.signedIn {
                HStack {
                    Label("Linux workspace", systemImage: "terminal")
                    Spacer()
                    Button("Add or Manage VM…") { showCollector = true }
                }
            }
            if controller.syncSummary == nil {
                Divider()
                Button("Pair with a file…") { controller.pair() }.buttonStyle(.plain).foregroundStyle(Color.pulseAccent).clickable()
            } else {
                Divider()
                HStack {
                    Text("Opening remote sessions requires separate access.").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Set Up Access…") { controller.showMachineSetup() }
                }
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
                        Spacer()
                        Button("Customize Dashboard…") { navigation.window.close(); controller.customizeView() }.buttonStyle(PulseAction())
                    }
                }
                updates
            case .connections:
                let route = navigation.route
                ConnectionsView(model: controller.connections, row: route.row, machines: route.machines,
                                host: route.host, editing: $navigation.editingMachine)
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
                PlanView(controller: controller) { navigation.select(.settings(.machines)) }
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

struct PulseAction: ButtonStyle {
    var primary = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark
        let fill = primary ? (dark ? mint : Color.pulseInk) : Color.primary.opacity(0.065)
        configuration.label
            .font(.system(size: 13, weight: primary ? .semibold : .medium))
            .foregroundStyle(primary ? (dark ? Color.pulseInk : .white) : Color.primary)
            .padding(.horizontal, primary ? 16 : 12).frame(height: primary ? 33 : 29)
            .background(fill, in: Capsule())
            .overlay(Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.15 : hovered ? 0.075 : 0))
                .allowsHitTesting(false))
            .opacity(enabled ? 1 : 0.5).contentShape(Capsule())
            .onHover { hovered = $0 }.clickable(enabled)
    }
}
