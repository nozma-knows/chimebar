import SwiftUI
import PulseCore

extension Color {
    static let amberPulse = Color(red: 1, green: 0.74, blue: 0.34)
    static let soft = Color(red: 0.74, green: 0.78, blue: 0.82)
    static let dim = Color(red: 0.61, green: 0.66, blue: 0.71)
}

struct CapsuleView: View {
    @ObservedObject var model: Controller
    @State private var hovered = false

    var body: some View {
        Button { model.openPinned() } label: {
            HStack(spacing: 10) {
                if let mode = model.modeLabel { Text(mode.uppercased()).font(.system(size: 9, weight: .bold)).foregroundStyle(Color.soft) }
                HStack(spacing: 7) {
                    ActivityMark(motion: model.motion)
                    Text("\(model.snapshot.running)")
                }
                Capsule().fill(.white.opacity(0.19)).frame(width: 1, height: 13)
                HStack(spacing: 5) {
                    Image(systemName: "hand.raised.fill").font(.system(size: 12))
                    Text("\(model.snapshot.input)")
                }.foregroundStyle(model.snapshot.input > 0 ? Color.amberPulse : .soft)
                HStack(spacing: 4) {
                    Image(systemName: "checkmark").fontWeight(.bold)
                    Text("\(model.snapshot.completed)")
                }.foregroundStyle(model.snapshot.completed > 0 ? Color.mintPulse : .soft)
                if model.hasFailure {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                }
                if model.hasWait {
                    Image(systemName: "clock").foregroundStyle(Color.soft)
                }
            }
            .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(.white)
            .frame(width: model.pillWidth, height: 34)
            .background(.white.opacity(hovered ? 0.07 : 0))
            .contentShape(Capsule())
        }
        .buttonStyle(PressFeedback())
        .clickable(!model.expanded, dragHandle: true)
        .help("Drag to move · Click to open · Right-click for options")
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.1), value: hovered)
        .accessibilityLabel("\(model.snapshot.running) running, \(model.snapshot.input) need input, \(model.snapshot.completed) unseen completions")
    }
}

struct Badge: View {
    let source: Source
    var tint: Color {
        switch source {
        case .t3: return Color(red: 0.77, green: 0.69, blue: 1)
        case .claude: return Color(red: 1, green: 0.64, blue: 0.43)
        case .codex: return Color(red: 0.5, green: 0.79, blue: 1)
        case .cursor: return .white
        case .gemini: return .cyan
        case .opencode: return .mintPulse
        case .copilot: return .purple
        }
    }
    var body: some View {
        ZStack {
            let tile = RoundedRectangle(cornerRadius: 11, style: .continuous)
            tile.fill(LinearGradient(colors: [tint.opacity(0.17), tint.opacity(0.065)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            tile.strokeBorder(tint.opacity(0.12), lineWidth: 0.7)
            switch source {
            case .t3:
                Text("T3").font(.system(size: 15, weight: .bold, design: .rounded)).tracking(-0.8)
            case .claude:
                Image(systemName: "sun.max.fill").font(.system(size: 18))
            case .codex:
                Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: 14, weight: .semibold))
            case .cursor: Image(systemName: "cursorarrow")
            case .gemini: Image(systemName: "sparkle")
            case .opencode: Image(systemName: "terminal")
            case .copilot: Image(systemName: "eyeglasses")
            }
        }.foregroundStyle(tint).frame(width: 34, height: 34).accessibilityHidden(true)
    }
}

private struct SessionView: View {
    let row: Session
    let fields: [GroupField]
    let compact: Bool
    let demo: Bool
    let action: SessionAction
    let open: () -> Void
    @State private var hovered = false

    var color: Color {
        switch row.phase {
        case .input: return .amberPulse
        case .failed: return Color(red: 1, green: 0.5, blue: 0.48)
        case .working: return .mintPulse
        default: return .soft
        }
    }

    private var details: [String] {
        var parts = [String]()
        if !fields.contains(.machine), let machine = row.machine { parts.append(machine) }
        if !fields.contains(.project), let project = row.displayProject { parts.append(project) }
        if !fields.contains(.source) { parts.append(row.source.rawValue) }
        return parts
    }

    var hint: String { demo ? "Example session" : action.hint }

    private var actionLabel: some View {
        HStack(spacing: 3) {
            Image(systemName: action.symbol)
            if !compact || hovered { Text(action.label) }
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(Color.mintPulse.opacity(hovered ? 1 : 0.84))
        .fixedSize()
        .accessibilityLabel(action.label)
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: compact ? 7 : 10) {
                Badge(source: row.source).scaleEffect(compact ? 0.61 : 0.88)
                    .frame(width: compact ? 21 : 30, height: compact ? 21 : 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.name).font(.system(size: 13, weight: .medium)).tracking(-0.1).foregroundStyle(.white)
                    if !compact {
                        HStack(spacing: 6) {
                            let parts = details
                            let showAction = !demo && (hovered || !action.isDirect || parts.isEmpty)
                            if let first = parts.first {
                                ViewThatFits(in: .horizontal) {
                                    Text(parts.joined(separator: "  ·  ")).fixedSize()
                                    if parts.count > 2 { Text(parts.prefix(2).joined(separator: "  ·  ")).fixedSize() }
                                    Text(first)
                                }.font(.system(size: 11.5)).foregroundStyle(Color.soft)
                                if showAction { Text("·").foregroundStyle(Color.dim) }
                            }
                            if showAction { actionLabel }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if compact {
                    if !demo { actionLabel }
                    statusLabel
                    duration
                } else {
                    VStack(alignment: .trailing, spacing: 3) {
                        statusLabel
                        duration
                    }.fixedSize()
                }
            }
            .lineLimit(1).padding(.horizontal, 10).frame(height: compact ? 33 : 48)
            .background(hovered && !demo ? Color.white.opacity(0.08) : row.phase.group == .attention ? color.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFeedback()).disabled(demo)
        .clickable(!demo, sessionID: row.id)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.13), value: hovered)
        .help([row.name, row.source.rawValue, row.displayProject, row.machine ?? "This Mac", row.label, hint]
            .compactMap { $0 }.joined(separator: " · ")).accessibilityHint(hint)
    }

    private var statusLabel: some View {
        HStack(spacing: 5) {
            switch row.phase {
            case .working: Circle().fill(color).frame(width: 5, height: 5)
            case .completed: Image(systemName: "checkmark").fontWeight(.semibold)
            case .input: Image(systemName: "hand.raised.fill")
            case .failed: Image(systemName: "exclamationmark.circle")
            case .waiting, .queued: Image(systemName: "clock")
            case .interrupted: Image(systemName: "stop.fill")
            }
            if !compact || row.phase.group == .attention || row.phase == .waiting || row.phase == .queued {
                Text(row.label)
            }
        }.font(.system(size: 11, weight: .medium)).foregroundStyle(color)
            .fixedSize().accessibilityLabel(row.label)
    }

    @ViewBuilder private var duration: some View {
        if row.started != nil {
            TimelineView(.periodic(from: Date(), by: 1)) { context in
                Text(row.duration(now: context.date) ?? "")
                    .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Color.dim)
            }.fixedSize()
        }
    }
}

private struct IconButton: View {
    let symbol: String
    let hint: String
    var selected = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? Color.mintPulse : hovered ? .white : Color.soft)
                .frame(width: 28, height: 28)
                .background(.white.opacity(hovered ? 0.11 : 0), in: Circle())
                .contentShape(Rectangle())
        }.buttonStyle(PressFeedback()).clickable().help(hint).accessibilityLabel(hint)
            .onHover { hovered = $0 }.animation(.easeOut(duration: 0.12), value: hovered)
    }
}

struct Dashboard: View {
    @ObservedObject var model: Controller
    var snapshot: Snapshot { model.snapshot }
    private var visibleSections: [SessionSection] {
        model.sections.filter { $0.id.isVisible(collapsed: model.collapsed) }
    }

    private func showsRows(_ section: SessionSection) -> Bool {
        !model.collapsed.contains(section.id) && !section.hasChildren
    }

    private func headerHeight(_ section: SessionSection) -> CGFloat {
        if section.id.key == .all { return 0 }
        return section.depth == 0 ? 30 : 22
    }

    private var listHeight: CGFloat {
        let rowHeight = model.grouping.compact ? 33 : 48
        return visibleSections.reduce(0) { height, section in
            height + headerHeight(section) + (showsRows(section) ? CGFloat(section.rows.count * rowHeight) : 0)
        }
    }

    var maxList: CGFloat {
        let editor: CGFloat = model.editingView ? 138 + CGFloat(model.grouping.levels.count * 30) : 0
        return max(88, min(460, model.availableHeight - 125) - editor - (model.completions.items.isEmpty ? 0 : 48))
    }

    private var header: some View {
        HStack(spacing: 3) {
            Button { model.togglePin() } label: {
                HStack(spacing: 8) {
                    if model.topAnchor == nil { ActivityMark(motion: model.motion) }
                    Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Chimebar")
                        .font(.system(size: 16, weight: .semibold)).tracking(-0.5)
                        .fixedSize()
                    Spacer(minLength: 0)
                }.frame(height: 34).contentShape(Rectangle())
            }.buttonStyle(PressFeedback()).clickable(dragHandle: model.topAnchor == nil)
                .help(model.topAnchor != nil ? (model.pinned ? "Click to unpin" : "Click to pin") : model.pinned ? "Drag to move · Click to unpin" : "Drag to move · Click to pin")
            Button { model.toggleViewEditor() } label: {
                HStack(spacing: 5) {
                    Image(systemName: model.editingView ? "checkmark" : "slider.horizontal.3")
                    Text(model.editingView ? "Done" : "Display")
                }
                .font(.system(size: 11.5, weight: .medium)).fixedSize()
                .foregroundStyle(model.editingView ? Color.mintPulse : Color(white: 0.85))
                .padding(.horizontal, 9).frame(height: 24)
                .background(model.editingView ? Color.mintPulse.opacity(0.13) : .white.opacity(0.075), in: Capsule())
                .contentShape(Rectangle())
            }.buttonStyle(PressFeedback()).clickable().help("Customize grouping, order and density")
            if !model.demo {
                IconButton(symbol: "bookmark", hint: "Connections & Saved Chats") { model.showConnections(for: nil) }
            }
            IconButton(symbol: model.pinned ? "pin.fill" : "pin", hint: model.pinned ? "Unpin" : "Pin open",
                       selected: model.pinned) { model.togglePin() }
            if !model.demo {
                IconButton(symbol: "gearshape", hint: "Settings") { model.showSettings() }
            }
            IconButton(symbol: "chevron.up", hint: "Collapse") { model.closePanel() }
        }.padding(.leading, 10).padding(.trailing, 3).frame(height: 42)
            .background(alignment: .topLeading) {
                Ribbon().frame(width: 175, height: 42).opacity(0.22)
                    .mask(LinearGradient(colors: [.clear, .clear, .white, .clear], startPoint: .leading, endPoint: .trailing))
                    .mask(LinearGradient(colors: [.clear, .white, .white, .clear], startPoint: .top, endPoint: .bottom))
                    .offset(x: 18).allowsHitTesting(false)
            }
    }

    private func heading(_ section: SessionSection) -> some View {
        let folded = model.collapsed.contains(section.id)
        let child = section.depth > 0
        let field = section.id.key.field
        let warning = section.needsAttention && (folded || field == .status)
        return Button { model.toggleSection(section.id) } label: {
            HStack(spacing: 7) {
                Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .bold))
                    .rotationEffect(.degrees(folded ? 0 : 90))
                    .foregroundStyle(Color.dim).frame(width: 9)
                if let field, field != .status {
                    Image(systemName: field.symbol)
                        .font(.system(size: child ? 10 : 12, weight: .medium))
                        .foregroundStyle(child ? Color.soft : Color.mintPulse)
                }
                Text(section.title)
                    .font(.system(size: child ? 11 : 12.5, weight: .semibold))
                    .foregroundStyle(warning ? Color.amberPulse : child ? .soft : .white)
                    .lineLimit(1)
                if !child || section.rows.count > 1 {
                    Text("\(section.rows.count)").font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.soft).padding(.horizontal, 5).frame(minWidth: 16, minHeight: 15)
                        .background(.white.opacity(0.075), in: Capsule())
                }
                if child {
                    Spacer(minLength: 8)
                } else {
                    Rectangle().fill(.white.opacity(0.1)).frame(height: 0.5).frame(minWidth: 8)
                }
                if folded {
                    let count = section.rows.filter { $0.phase.group == .attention }.count
                    if count > 0 {
                        Label("\(count)", systemImage: "exclamationmark.circle.fill")
                            .font(.system(size: 11)).foregroundStyle(Color.amberPulse)
                    }
                }
            }
            .padding(.leading, 9 + CGFloat(section.depth) * 12).padding(.trailing, 10)
            .frame(height: headerHeight(section)).contentShape(Rectangle())
        }
        .buttonStyle(PressFeedback()).clickable()
        .help((folded ? "Expand " : "Collapse ") + section.title)
        .accessibilityValue(folded ? "Collapsed" : "Expanded")
    }

    private var groups: some View {
        VStack(spacing: 0) {
            ForEach(visibleSections) { section in
                if section.id.key != .all { heading(section) }
                if showsRows(section) {
                    let fields = section.id.path.compactMap(\.field)
                    ForEach(section.rows) { row in
                        SessionView(row: row, fields: fields, compact: model.grouping.compact,
                                    demo: model.demo, action: model.action(for: row)) { model.visit(row) }
                            .padding(.leading, CGFloat(section.depth) * 8)
                    }
                }
            }
        }
    }

    private func completionStrip(_ item: Completions.Item) -> some View {
        let row = item.session
        let count = model.completions.items.count
        return HStack(spacing: 4) {
            Button { model.openCompletion(item.id) } label: {
                HStack(spacing: 9) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 17))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Completed · " + (row.machine ?? "This Mac")).font(.system(size: 11, weight: .medium))
                        Text(row.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    }
                    Spacer(minLength: 3)
                    let action = model.action(for: row)
                    Image(systemName: model.demo ? "chevron.right" : action.symbol).font(.system(size: 12))
                    if !model.demo { Text(action.label).font(.system(size: 11, weight: .medium)).fixedSize() }
                }.lineLimit(1).contentShape(Rectangle())
            }
            .buttonStyle(PressFeedback()).clickable(sessionID: row.id)
            .help("Continue · " + row.name)
            if count > 1 {
                Button("+\(count - 1)") { model.showCompletions() }
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 6).frame(height: 24)
                    .background(Color.mintPulse.opacity(0.12), in: Capsule())
                    .buttonStyle(PressFeedback()).clickable().help("All newly completed sessions")
            }
            IconButton(symbol: "xmark", hint: "Mark as seen") { model.dismissCompletion(item.id) }
        }
        .foregroundStyle(Color.mintPulse)
        .padding(.leading, 10).padding(.trailing, 4).frame(height: 46)
        .background(LinearGradient(colors: [mint.opacity(0.16), mint.opacity(0.06)], startPoint: .leading, endPoint: .trailing),
                    in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(mint.opacity(0.14)))
        .padding(.horizontal, 3).padding(.bottom, 2)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: snapshot.actionableIssues.isEmpty ? "moon.zzz" : "antenna.radiowaves.left.and.right.slash")
                .foregroundStyle(snapshot.actionableIssues.isEmpty ? Color.mintPulse : Color.amberPulse).font(.system(size: 21))
            Text(model.loading ? "Checking sessions…" : snapshot.readySources == 0 ? "No agents connected" : "No recent activity")
                .font(.system(size: 14, weight: .medium))
            if !model.loading {
                Text(snapshot.readySources == 0
                     ? "Connect a tool or try a sample task."
                     : model.menuOnly ? "Start a task and look for the count in your menu bar." : "Start a task to see live activity.")
                    .font(.system(size: 12)).foregroundStyle(Color.soft)
                if !model.demo {
                    HStack(spacing: 18) {
                        Button(snapshot.readySources == 0 ? "Connect agents…" : "Check sources…") { model.showSources() }
                        Button("Try example") { model.showWelcome() }
                    }.buttonStyle(PressFeedback()).clickable().foregroundStyle(Color.mintPulse)
                }
            }
        }.frame(maxWidth: .infinity).frame(height: 136)
        .background { Ribbon().opacity(0.17).mask(LinearGradient(colors: [.white, .clear, .clear, .white],
            startPoint: .leading, endPoint: .trailing)) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.editingView { DisplayEditor(model: model) }
            if let first = model.completions.items.first { completionStrip(first) }
            if snapshot.rows.isEmpty {
                emptyState
            } else if model.sections.isEmpty {
                Button("Show recently finished sessions") { model.editView { $0.showFinished = true } }
                    .buttonStyle(PressFeedback()).clickable().foregroundStyle(Color.mintPulse)
                    .frame(height: 66)
            } else if listHeight > maxList {
                ScrollView { groups }.frame(height: maxList).id(model.grouping)
            } else { groups }
            Divider().padding(.horizontal, 10).padding(.top, 7)
            HStack(spacing: 6) {
                if model.demo {
                    Text("DEMO").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.mintPulse)
                        .padding(.horizontal, 6).padding(.vertical, 3).background(Color.mintPulse.opacity(0.11), in: Capsule())
                } else {
                    Circle().fill(snapshot.actionableIssues.isEmpty ? Color.mintPulse : .amberPulse).frame(width: 6, height: 6)
                }
                if model.pendingDevices > 0 {
                    Button("Review device request…") { model.showAccount() }
                        .buttonStyle(PressFeedback()).clickable().foregroundStyle(Color.amberPulse)
                } else if !model.demo && model.message == nil {
                    Button(footer) {
                        if showsSourceStatus { model.showSources() } else { model.showMachines() }
                    }.buttonStyle(PressFeedback()).clickable().lineLimit(1)
                        .help(showsSourceStatus ? "Check sources" : "Manage machines")
                } else { Text(model.message ?? footer).lineLimit(1) }
                Spacer()
                if !model.demo {
                    if model.needsMachineSetup && model.pendingDevices == 0 {
                        Button("Set up access…") { model.showMachineSetup() }
                            .buttonStyle(PressFeedback()).clickable().foregroundStyle(Color.mintPulse)
                            .fixedSize().help("Choose how to continue sessions on connected machines")
                    }
                    IconButton(symbol: "ellipsis", hint: "More options") { model.showOptions() }
                    IconButton(symbol: "arrow.clockwise",
                               hint: "Refresh · Last checked " + snapshot.checked.formatted(date: .omitted, time: .standard)) {
                        model.refresh(force: true)
                    }
                }
            }.font(.system(size: 11.5)).foregroundStyle(Color.dim)
                .padding(.leading, 10).padding(.trailing, 3).frame(height: 37)
        }
        .padding(.horizontal, 10).padding(.top, 5).padding(.bottom, 3)
        .frame(width: 392)
        .foregroundStyle(.white)
    }

    private var showsSourceStatus: Bool {
        !snapshot.actionableIssues.isEmpty || (model.syncSummary == nil && snapshot.readySources == 0)
    }

    var footer: String {
        #if CHIMEBAR_DEV
        if model.profile == .examples { return "Dev · Example data only" }
        #endif
        if model.demo { return "Example data only" }
        if model.loading { return "Refreshing…" }
        if let issue = Source.allCases.first(where: { snapshot.actionableIssues[$0] != nil }) {
            return "\(issue.rawValue) · \(snapshot.actionableIssues[issue]!)"
        }
        if let summary = model.syncSummary { return summary }
        if snapshot.readySources == 0 { return "Set up a source" }
        if snapshot.projects == 0 { return "Monitoring this Mac" }
        return "Local monitoring active  ·  \(snapshot.projects) T3 project\(snapshot.projects == 1 ? "" : "s")"
    }
}

extension AgentMark.State {
    init(_ snapshot: Snapshot) {
        if snapshot.rows.contains(where: { $0.phase.group == .attention }) { self = .attention }
        else if snapshot.running > 0 { self = .working }
        else if snapshot.completed > 0 && !snapshot.hasActivity { self = .done }
        else { self = .idle }
    }
}

/// One clock for the menu bar, pill and dashboard. Only running work loops.
@MainActor final class MarkMotion: ObservableObject {
    @Published private(set) var mark = AgentMark()
    private var state = AgentMark.State.idle
    private var running = false
    private var animated = false
    private var task: Task<Void, Never>?
    weak var button: NSStatusBarButton?

    deinit { task?.cancel() }

    func update(_ snapshot: Snapshot, animate: Bool) {
        let next = AgentMark.State(snapshot)
        let active = snapshot.running > 0
        guard next != state || active != running || animate != animated else { return }
        state = next
        running = active
        animated = animate
        task?.cancel()
        let start = mark
        guard animate else {
            display(start.morph(to: next, after: 3))
            return
        }
        task = Task { [weak self] in
            let begin = ProcessInfo.processInfo.systemUptime
            // A new request still rings the bell. If other agents are running,
            // return to a moving waveform while keeping the attention color.
            let mixed = next == .attention && active
            let bellDuration = 2.3
            let bell = mixed ? start.morph(to: .attention, after: bellDuration) : nil
            let duration: Double = switch next {
            case .idle: 1
            case .done: 1.35
            case .attention: bellDuration
            case .working: .infinity
            }
            while !Task.isCancelled {
                let t = ProcessInfo.processInfo.systemUptime - begin
                if let bell, t >= bellDuration {
                    var wave = bell.morph(to: .working, after: t - bellDuration)
                    wave.warmth = 1
                    self?.display(wave)
                } else {
                    self?.display(start.morph(to: next, after: t))
                }
                if !active && t >= duration { break }
                try? await Task.sleep(for: .milliseconds(32))
            }
        }
    }

    private func display(_ value: AgentMark) {
        mark = value
        button?.image = AgentMark.menuImage(value)
    }
}

struct ActivityMark: View {
    @ObservedObject var motion: MarkMotion
    var body: some View {
        let t = Double(motion.mark.warmth)
        motion.mark.fill(LinearGradient(colors: [
            Color(red: 0.81 + 0.19*t, green: 1 - 0.04*t, blue: 0.94 - 0.16*t),
            Color(red: 0.40 + 0.60*t, green: 0.97 - 0.21*t, blue: 0.80 - 0.44*t),
            Color(red: 0.10 + 0.87*t, green: 0.73 - 0.23*t, blue: 0.74 - 0.55*t)
        ], startPoint: .topLeading, endPoint: .bottomTrailing))
        .frame(width: 21, height: 20).accessibilityHidden(true)
    }
}
