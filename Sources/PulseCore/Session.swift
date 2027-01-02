import Foundation

public enum Source: String, CaseIterable, Sendable, Codable {
    case t3 = "T3 Code", claude = "Claude Code", codex = "Codex"
    case cursor = "Cursor", gemini = "Gemini CLI", opencode = "OpenCode", copilot = "Copilot CLI"

    public static let builtIn: [Source] = [.t3, .claude, .codex]
    public static let integrations: [Source] = [.cursor, .gemini, .opencode, .copilot]
    public var isIntegration: Bool { Self.integrations.contains(self) }
}

public enum Phase: String, Sendable, Codable {
    case input = "Needs input", working = "Running", queued = "Queued", waiting = "Waiting"
    case completed = "Completed", failed = "Failed", interrupted = "Stopped"

    public var ongoing: Bool { [.working, .queued, .waiting, .input].contains(self) }
    public var group: Group {
        switch self {
        case .input, .failed: return .attention
        case .working, .queued, .waiting: return .working
        case .completed, .interrupted: return .recent
        }
    }
}

public enum Group: String, CaseIterable, Sendable {
    case attention = "Needs attention", working = "Working", recent = "Recently finished"
}

public struct Session: Identifiable, Equatable, Sendable {
    public let source: Source
    public let key: String
    public let run: String?
    public let project: String
    public let name: String
    public var phase: Phase
    public let started: Date?
    public var updated: Date
    let route: T3Route?
    public var claudeRemote: String? {
        didSet {
            if source != .claude || Conversation.claudeURL(claudeRemote) == nil { claudeRemote = nil }
        }
    }
    public var link: URL? { route?.appLink ?? Conversation.claudeURL(claudeRemote) }
    public var webLink: URL? { route?.webLink ?? Conversation.claudeURL(claudeRemote) }
    public internal(set) var deviceID: UUID?
    public internal(set) var machine: String?
    public var id: String { (deviceID.map { $0.uuidString + "/" } ?? "") + source.rawValue + "/" + key }

    public init(_ source: Source, _ key: String, run: String? = nil, project: String,
                name: String, phase: Phase, started: Date? = nil, updated: Date,
                t3Environment: String? = nil, claudeRemote: String? = nil) {
        self.source = source
        self.key = key
        self.run = run
        self.project = project
        self.name = name
        self.phase = phase
        self.started = started
        self.updated = updated
        route = source == .t3 ? T3Route(environment: t3Environment, thread: key) : nil
        let remote = claudeRemote ?? key
        self.claudeRemote = source == .claude && Conversation.claudeURL(remote) != nil ? remote : nil
    }

    public var displayProject: String? {
        let value = project.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.lowercased() != "no project",
              value != source.rawValue else { return nil }
        return value
    }

    public var label: String {
        phase == .working && source == .codex ? "In progress" : phase.rawValue
    }

    public func duration(now: Date) -> String? {
        guard let started else { return nil }
        let end = phase.ongoing ? now : updated
        let seconds = Int(end.timeIntervalSince(started))
        guard seconds >= 0 else { return nil }
        if seconds >= 3600 { return String(format: "%dh %02dm", seconds/3600, seconds/60 % 60) }
        return String(format: "%d:%02d", seconds/60, seconds%60)
    }
}

public struct Snapshot: Sendable {
    public var rows: [Session] = []
    public var issues: [Source: String] = [:]
    // Keep read failures in issues for Activity's recovery/notification logic.
    // Only surface an outage if there is something the user can repair.
    public var unconfiguredSources: Set<Source> = []
    public var actionableIssues: [Source: String] {
        issues.filter { !unconfiguredSources.contains($0.key) }
    }
    public var projects = 0
    public var installedIntegrations: Set<Source> = []
    // A Store user can authorize the shared events folder before a hook emits a row.
    public var eventFolderConnected = false
    public var readySources: Int {
        Source.builtIn.filter { issues[$0] == nil }.count + max(eventFolderConnected ? 1 : 0, installedIntegrations.count)
    }
    public var checked = Date()
    public var running: Int { rows.filter { $0.phase == .working }.count }
    public var input: Int { rows.filter { $0.phase == .input }.count }
    public var completedRows: [Session] { rows.filter { $0.phase == .completed } }
    public var completed: Int { completedRows.count }
    public var hasActivity: Bool { rows.contains { $0.phase.group != .recent } }
    public init() {}

    public static func dashboardDemo() -> Snapshot {
        var sample = examples()
        let studio = UUID()
        for index in [0, 2] {
            sample.rows[index].deviceID = studio
            sample.rows[index].machine = "Mac Studio"
        }
        return sample
    }

    public static func examples(now: Date = Date()) -> Snapshot {
        var s = Snapshot()
        s.rows = [
            Session(.claude, "1", project: "Northstar", name: "Review permission changes", phase: .input, started: now-186, updated: now),
            Session(.t3, "2", project: "Atlas", name: "Build the command palette", phase: .working, started: now-423, updated: now),
            Session(.codex, "3", project: "Lumen", name: "Run integration tests", phase: .working, started: now-78, updated: now),
            Session(.t3, "4", project: "Orbit", name: "Update onboarding copy", phase: .completed, started: now-295, updated: now-100)
        ]
        return s
    }
}

public struct Activity {
    public static let recent: TimeInterval = 15 * 60
    private var previous: [String: Session] = [:]
    private var available: Set<Source> = []
    public init() {}

    // A missing record is never evidence that a run completed.
    public mutating func merge(_ candidates: [Session], nativeIDs: Set<String>,
                               issues: [Source: String], now: Date) -> (Snapshot, [Session]) {
        var current: [String: Session] = [:]
        for row in candidates {
            guard row.source == .t3 || !nativeIDs.contains(row.key),
                  row.updated <= now + 60 else { continue }
            let age = now.timeIntervalSince(row.updated)
            if !row.phase.ongoing && age > Self.recent { continue }
            if row.phase.ongoing && row.source != .claude && age > 6 * 3600 { continue }
            if let other = current[row.id], other.updated > row.updated { continue }
            current[row.id] = row
        }
        var alerts: [Session] = []
        for (id, row) in current where [.input, .failed, .completed].contains(row.phase) {
            guard available.contains(row.source), issues[row.source] == nil else { continue }
            let old = previous[id]
            if old?.phase == row.phase && old?.run == row.run { continue }
            if row.phase == .input || old?.phase.ongoing == true || now.timeIntervalSince(row.updated) < 15 {
                alerts.append(row)
            }
        }
        previous = current
        available = Set(Source.allCases).subtracting(issues.keys)
        var s = Snapshot()
        s.issues = issues
        s.checked = now
        s.rows = current.values.sorted(by: Self.ordered)
        return (s, alerts)
    }

    static func ordered(_ lhs: Session, _ rhs: Session) -> Bool {
        let order = Group.allCases
        if lhs.phase.group != rhs.phase.group {
            return order.firstIndex(of: lhs.phase.group)! < order.firstIndex(of: rhs.phase.group)!
        }
        if lhs.phase == .input && rhs.phase != .input { return true }
        if rhs.phase == .input && lhs.phase != .input { return false }
        return lhs.updated == rhs.updated ? lhs.id < rhs.id : lhs.updated > rhs.updated
    }
}

extension Snapshot {
    /// Only supplement the local snapshot. A newer or already confirmed row wins.
    public mutating func includeStarts(_ starts: [Session]) {
        guard !starts.isEmpty else { return }
        let environments = Set(rows.filter { $0.deviceID == nil }.compactMap { $0.route?.environment })
        for row in starts where row.source == .t3 && row.phase == .working {
            let old = rows.first { $0.id == row.id }
            if let old {
                if old.run == row.run {
                    guard old.phase == .queued else { continue }
                } else if old.updated >= row.updated { continue }
            }
            let environment = old?.route?.environment ?? (environments.count == 1 ? environments.first : nil)
            rows.removeAll { $0.id == row.id }
            rows.append(Session(.t3, row.key, run: row.run, project: row.project, name: row.name,
                                phase: row.phase, started: row.started, updated: row.updated, t3Environment: environment))
        }
        rows.sort(by: Activity.ordered)
    }
}
