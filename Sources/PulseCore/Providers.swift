import Foundation

struct ClaudeEntry: Decodable {
    let sessionId: String?
    let id: String?
    let pid: Int?
    let cwd: String?
    let name: String?
    let state: String?
    let status: String?

    var key: String? { sessionId ?? id ?? pid.map { "pid-\($0)" } }
    var phase: Phase? {
        if state == "blocked" || status == "waiting" { return .input }
        if state == "working" || status == "busy" { return .working }
        if state == "failed" { return .failed }
        if state == "stopped" { return .interrupted }
        if state == "done" || status == "idle" { return .completed }
        return nil
    }
}

struct ClaudeReader {
    private var known: [String: Session] = [:]
    fileprivate var cli: String? {
        [Local.home.path + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    mutating func poll(now: Date) throws -> [Session] {
        guard let cli else { throw ReadError.unavailable }
        let data = try Local.command(URL(fileURLWithPath: cli), ["agents", "--json", "--all"])
        return sessions(try JSONDecoder().decode([ClaudeEntry].self, from: data), now: now)
    }

    mutating func sessions(_ items: [ClaudeEntry], now: Date) -> [Session] {
        var next = known.filter { !$0.value.phase.ongoing && now.timeIntervalSince($0.value.updated) < Activity.recent }
        for item in items {
            guard let key = item.key, let phase = item.phase else { continue }
            // Claude supplies a process start, not a turn start. Only show finishes
            // observed after active work, never a whole history of idle shells.
            guard phase.ongoing || known[key]?.phase.ongoing == true else { continue }
            next[key] = Session(.claude, key, project: projectName(item.cwd),
                                name: item.name ?? "Session " + String(key.prefix(8)),
                                phase: phase, updated: now)
        }
        known = next
        return Array(known.values)
    }
}

private func projectName(_ cwd: String?) -> String {
    guard let cwd, !cwd.isEmpty else { return "Local project" }
    return (cwd as NSString).lastPathComponent
}

struct CodexReader {
    static func rows(dir: URL, now: Date) throws -> [Session] {
        var threads: [String: (String, String)] = [:]
        try Database.read(dir.appendingPathComponent("state_5.sqlite")) { db in
            try db.rows("""
                SELECT id,cwd,name FROM threads WHERE archived=0 AND agent_role IS NULL
                AND attached_thread_parent_id IS NULL AND source IN ('cli','vscode','exec')
                AND lower(coalesce(originator,'')) NOT LIKE 't3%'
                """) { row in
                guard let id = row[0] else { return }
                threads[id] = (projectName(row[1]), row[2] ?? "Session " + String(id.prefix(8)))
            }
        }
        guard !threads.isEmpty else { return [] }
        var result: [Session] = []
        try Database.read(dir.appendingPathComponent("thread_history_1.sqlite")) { db in
            // Lookup by id uses the thread_turns_page index, never the item or rollout tables.
            for (id, info) in threads where UUID(uuidString: id) != nil {
                try db.rows("""
                    SELECT turn_id,status,started_at,completed_at FROM thread_turns
                    WHERE thread_id='\(id)' ORDER BY rollout_ordinal DESC LIMIT 1
                    """) { row in
                    let start = row[2].flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
                    let end = row[3].flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
                    let phase: Phase
                    switch row[1] {
                    case "inProgress": phase = .working
                    case "completed": phase = .completed
                    case "failed": phase = .failed
                    case "interrupted": phase = .interrupted
                    default: return
                    }
                    guard let stamp = phase.ongoing ? start : end, now.timeIntervalSince(stamp) < 21600 else { return }
                    result.append(Session(.codex, id, run: row[0], project: info.0, name: info.1,
                                          phase: phase, started: start, updated: stamp))
                }
            }
        }
        return result
    }
}

public actor Monitor {
    private var t3 = T3Reader()
    private var claude = ClaudeReader()
    private var activity = Activity()
    private var rows: [Source: [Session]] = [:]
    private var issues: [Source: String] = [:]
    private var configured: Set<Source> = []
    private var projects = 0
    private var nativeIDs: Set<String> = []

    public init() {}

    public func read(force: Bool = false, sources: Set<Source> = Set(Source.allCases)) -> (Snapshot, [Session]) {
        let now = Date()
        let selected = rows.isEmpty || force ? Set(Source.allCases) : sources
        for source in selected { issues[source] = nil }
        #if APP_STORE
        for source in selected where !source.isIntegration {
            rows[source] = []
            if source == .t3 { nativeIDs = []; projects = 0 }
            guard let dir = StoreSources.directory(source) else {
                issues[source] = "Choose ~/" + StoreSources.folder(source)
                continue
            }
            do {
                switch source {
                case .t3:
                    let file = dir.appendingPathComponent("statev2.sqlite")
                    let index = try T3Index.read(file)
                    let environment = try? String(contentsOf: dir.appendingPathComponent("environment-id"), encoding: .utf8)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    projects = index.projects.count
                    nativeIDs = index.nativeIDs
                    rows[source] = try index.storeSessions(file: file, environment: environment, now: now)
                case .codex: rows[source] = try CodexReader.rows(dir: dir, now: now)
                case .claude: rows[source] = try claude.registeredSessions(in: dir, now: now)
                default: break
                }
            } catch { issues[source] = "Session metadata unavailable" }
        }
        #else
        if selected.contains(.t3) {
            projects = 0
            nativeIDs = []
            rows[.t3] = t3.poll(now: now, force: force, nativeIDs: &nativeIDs, projects: &projects, issues: &issues)
        }
        if selected.contains(.claude) {
            do { rows[.claude] = try claude.poll(now: now) }
            catch { rows[.claude] = []; issues[.claude] = "Session list unavailable" }
        }
        if selected.contains(.codex) {
            do { rows[.codex] = try CodexReader.rows(dir: Local.home.appendingPathComponent(".codex"), now: now) }
            catch { rows[.codex] = []; issues[.codex] = "Turn metadata unavailable" }
        }
        #endif
        if !selected.isDisjoint(with: Source.integrations) {
            #if APP_STORE
            let directory = StoreSources.directory(.cursor)
            #else
            let directory: URL? = Local.home.appendingPathComponent(HookEvent.folder)
            #endif
            let events = directory.map { HookEvent.read($0, now: now) } ?? []
            for source in Source.integrations { rows[source] = events.filter { $0.source == source } }
        }
        var result = activity.merge(rows.values.flatMap { $0 }, nativeIDs: nativeIDs, issues: issues, now: now)
        result.0.projects = projects
        for source in Source.builtIn where selected.contains(source) {
            #if APP_STORE
            if StoreSources.hasGrant(source) { configured.insert(source) }
            else { configured.remove(source) }
            #else
            // A previously readable source disappearing mid-session is an outage.
            if !configured.contains(source) {
                let detected: Bool
                switch source {
                case .t3: detected = FileManager.default.fileExists(atPath: Local.home.path + "/.t3/userdata/statev2.sqlite")
                case .codex: detected = FileManager.default.fileExists(atPath: Local.home.path + "/.codex/state_5.sqlite")
                case .claude: detected = claude.cli != nil
                default: detected = false
                }
                if detected || issues[source] == nil { configured.insert(source) }
            }
            #endif
        }
        result.0.unconfiguredSources = Set(Source.builtIn).subtracting(configured).intersection(issues.keys)
        #if APP_STORE
        result.0.eventFolderConnected = StoreSources.directory(.cursor) != nil
        result.0.installedIntegrations = Set(result.0.rows.map(\.source).filter(\.isIntegration))
        #else
        result.0.installedIntegrations = IntegrationSetup.installed
        #endif
        return result
    }
}
