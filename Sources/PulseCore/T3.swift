import Foundation

// Construct both destinations here. Peers supply identifiers only, never a URL
// or an action. T3 IDs can contain literal colons and nested, escaped colons.
struct T3Route: Equatable, Sendable {
    let environment: String
    let appLink: URL
    let webLink: URL

    init?(environment: String?, thread: String) {
        guard let environment, UUID(uuidString: environment) != nil,
              environment.utf8.count == 36, (1...1024).contains(thread.utf8.count),
              thread != ".", thread != ".." else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        let plain = thread.replacingOccurrences(of: "%3A", with: ":", options: .caseInsensitive)
        guard plain.unicodeScalars.allSatisfy({ allowed.contains($0) || $0 == ":" }),
              let segment = thread.addingPercentEncoding(withAllowedCharacters: allowed),
              let app = URL(string: "t3code://threads/\(environment)/\(segment)"),
              let web = URL(string: "https://app.t3.codes/threads/\(environment)/\(segment)") else { return nil }
        self.environment = environment
        appLink = app
        webLink = web
    }
}

struct T3Thread: Decodable {
    let threadId: String
    let title: String?
    let status: String
    let latestRunId: String?
    let waitingForInput: Bool?
    let relationshipToParent: String?
    let blockedOnThreadWait: Bool?
    let settled: Bool?
    let snoozed: Bool?
    let updatedAt: String?
    let link: String?

    var phase: Phase? {
        if waitingForInput == true { return .input }
        if relationshipToParent == "subagent" { return nil }
        if blockedOnThreadWait == true { return .waiting }
        switch status {
        case "running", "starting", "preparing", "working": return .working
        case "waiting", "blocked": return .waiting
        case "queued": return .queued
        case "completed": return .completed
        case "failed": return .failed
        case "cancelled", "interrupted": return .interrupted
        default: return nil
        }
    }

    // Only route the CLI's canonical conversation path. Never forward query actions.
    var environment: String? {
        guard let link, let url = URLComponents(string: link),
              url.scheme == "https", url.host == "app.t3.codes",
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        let path = url.percentEncodedPath.components(separatedBy: "/")
        guard path.count == 4, path[0].isEmpty, path[1] == "threads",
              path[3].removingPercentEncoding == threadId else { return nil }
        return path[2]
    }

    func session(in project: T3Index.Project) -> Session? {
        guard let phase else { return nil }
        if !phase.ongoing && (settled == true || snoozed == true) { return nil }
        let metadata = project.runs[threadId]
        let run = metadata?.id == latestRunId ? metadata : nil
        // The CLI may skip a cancelled follow-up that still has the highest ordinal.
        // Accept only IDs tied to this active turn. Finished rows still require an exact match.
        let active = metadata?.active.flatMap { turn -> T3Index.ActiveRun? in
            guard phase.ongoing, phase != .queued, let latestRunId,
                  run != nil || turn.id == latestRunId || turn.queuedID == latestRunId else { return nil }
            return turn
        }
        let start = active?.start ?? run?.start
        // Renaming or pinning a thread can update it days after the actual finish.
        guard let stamp = phase.ongoing ? T3Index.date(updatedAt) ?? start : run?.end else { return nil }
        return Session(.t3, threadId, run: active?.id ?? latestRunId, project: project.title,
                       name: title ?? "Untitled thread", phase: phase, started: start,
                       updated: stamp, t3Environment: environment)
    }
}

struct T3Index: Equatable {
    struct ActiveRun: Equatable {
        let id: String
        let start: Date
        let queuedID: String?
    }
    struct Run: Equatable {
        let id: String
        let status: String?
        let start: Date?
        let end: Date?
        let pending: Bool
        var active: ActiveRun?
    }
    struct Project: Equatable {
        var title: String
        var runs: [String: Run] = [:]
    }
    var projects: [String: Project] = [:]
    var nativeIDs: Set<String> = []

    static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        return (try? Date(value, strategy: .iso8601.time(includingFractionalSeconds: true)))
            ?? (try? Date(value, strategy: .iso8601))
    }

    // The installed CLI lists one project at a time. Use the local projection for
    // project discovery, invalidation, native-session identity, run clocks and early starts.
    static func read(_ file: URL) throws -> T3Index {
        try Database.read(file) { db in
            var index = T3Index()
            try db.rows("""
                SELECT project_id,title FROM projection_projects
                WHERE deleted_at IS NULL AND archived_at IS NULL
                """) { row in
                if let id = row[0] { index.projects[id] = Project(title: row[1] ?? "T3 Code") }
            }
            try db.rows("""
                SELECT t.project_id,t.thread_id,r.run_id,r.status,
                       json_extract(r.payload_json,'$.startedAt'),r.completed_at,
                       EXISTS(SELECT 1 FROM orchestration_v2_projection_runtime_requests q
                              WHERE q.thread_id=t.thread_id AND q.status='pending'),
                       a.run_id, json_extract(a.payload_json,'$.startedAt'),
                       CASE WHEN r.status = 'cancelled' AND a.run_id IS NOT NULL THEN (
                           SELECT q.run_id FROM orchestration_v2_projection_runs q
                           WHERE q.thread_id=t.thread_id AND q.ordinal > a.ordinal
                             AND q.status='queued' AND q.completed_at IS NULL
                           ORDER BY q.ordinal DESC LIMIT 1
                       ) END
                FROM orchestration_v2_projection_threads t
                JOIN orchestration_v2_projection_runs r ON r.rowid=(
                    SELECT rowid FROM orchestration_v2_projection_runs
                    WHERE thread_id=t.thread_id ORDER BY ordinal DESC LIMIT 1)
                LEFT JOIN orchestration_v2_projection_runs a ON a.rowid=(
                    SELECT prior.rowid FROM orchestration_v2_projection_runs prior
                    WHERE r.status IN ('queued','cancelled') AND prior.thread_id=t.thread_id
                      AND prior.completed_at IS NULL AND prior.ordinal < r.ordinal
                      AND prior.status IN ('running','waiting','starting','preparing')
                    ORDER BY prior.ordinal DESC LIMIT 1)
                WHERE t.deleted_at IS NULL AND t.archived_at IS NULL
                """) { row in
                guard let project = row[0], let thread = row[1], let id = row[2] else { return }
                var run = Run(id: id, status: row[3], start: date(row[4]),
                              end: date(row[5]), pending: row[6] == "1")
                if let activeID = row[7], let start = date(row[8]) {
                    run.active = ActiveRun(id: activeID, start: start, queuedID: row[9])
                }
                index.projects[project]?.runs[thread] = run
            }
            try db.rows("""
                SELECT json_extract(payload_json,'$.nativeThreadRef.nativeId')
                FROM orchestration_v2_projection_provider_threads
                """) { if let id = $0[0] { index.nativeIDs.insert(id) } }
            return index
        }
    }
}

struct T3Reader {
    private struct Cache {
        let at: Date
        let runs: [String: T3Index.Run]
        let threads: [T3Thread]
    }
    private var cache: [String: Cache] = [:]
    private let root = Local.home.appendingPathComponent(".t3")
    fileprivate struct Runtime: Decodable { let pid: Int32 }

    mutating func poll(now: Date, force: Bool, nativeIDs: inout Set<String>,
                       projects: inout Int, issues: inout [Source: String]) -> [Session] {
        let dir = root.appendingPathComponent("userdata")
        guard let index = try? T3Index.read(dir.appendingPathComponent("statev2.sqlite")) else {
            issues[.t3] = "Local index unavailable"
            cache.removeAll()
            return []
        }
        nativeIDs = index.nativeIDs
        projects = index.projects.count
        guard let file = try? Data(contentsOf: dir.appendingPathComponent("server-runtime.json")),
              let runtime = try? JSONDecoder().decode(Runtime.self, from: file),
              runtime.pid > 1, kill(runtime.pid, 0) == 0 else {
            issues[.t3] = "Server offline"
            cache.removeAll()
            return []
        }
        cache = cache.filter { index.projects[$0.key] != nil }
        var result: [Session] = []
        var failures = 0
        for (id, project) in index.projects.sorted(by: { $0.key < $1.key }) {
            let last = cache[id]
            let active = last?.threads.contains { $0.phase?.ongoing == true } == true
            if force || last?.runs != project.runs || now.timeIntervalSince(last?.at ?? .distantPast) >= (active ? 20 : 180) {
                do {
                    let data = try Local.command(root.appendingPathComponent("bin/t3"),
                                                 ["thread", "list", "--project", id, "--json"])
                    let threads = try JSONDecoder().decode([T3Thread].self, from: data)
                    cache[id] = Cache(at: now, runs: project.runs, threads: threads)
                } catch {
                    cache[id] = nil
                    failures += 1
                    continue
                }
            }
            result += cache[id]?.threads.compactMap { $0.session(in: project) } ?? []
        }
        if failures > 0 { issues[.t3] = "\(failures) of \(projects) projects unavailable" }
        return result
    }
}

/// Read only fresh, unambiguous starts while the CLI resolves full thread
/// status and links. Never infer completions, approvals or elapsed times.
public actor T3Starts {
    private let directory: URL
    private var previous: T3Index?
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        directory = home.appendingPathComponent(".t3/userdata")
    }

    /// nil means an unrelated write. An empty batch still warrants a regular status check.
    public func changes(now: Date = Date()) -> [Session]? {
        let file = directory.appendingPathComponent("statev2.sqlite")
        guard let index = try? T3Index.read(file) else { previous = nil; return [] }
        let prior = previous
        previous = index
        guard index != prior else { return nil }
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("server-runtime.json")),
              let runtime = try? JSONDecoder().decode(T3Reader.Runtime.self, from: data),
              runtime.pid > 1, kill(runtime.pid, 0) == 0 else { return [] }

        var starts: [String: (T3Index.Run, String)] = [:]
        for (projectID, project) in index.projects {
            for (key, run) in project.runs {
                guard run.status == "running", !run.pending, run.end == nil, let start = run.start,
                      (-1...15).contains(now.timeIntervalSince(start)),
                      prior?.projects[projectID]?.runs[key] != run else { continue }
                starts[key] = (run, project.title)
            }
        }
        guard !starts.isEmpty else { return [] }
        // Reconfirm the same run inside the title query. Older schemas without
        // lineage fall back to the ordinary CLI path instead of exposing children.
        return (try? Database.read(file) { db in
            var result: [Session] = []
            try db.rows("""
                SELECT t.thread_id, t.title, r.run_id
                FROM orchestration_v2_projection_threads t
                JOIN orchestration_v2_projection_runs r ON r.rowid=(
                    SELECT rowid FROM orchestration_v2_projection_runs
                    WHERE thread_id=t.thread_id ORDER BY ordinal DESC LIMIT 1)
                WHERE t.archived_at IS NULL AND t.deleted_at IS NULL
                  AND r.status='running' AND r.completed_at IS NULL
                  AND json_type(t.payload_json,'$.lineage')='object'
                  AND coalesce(json_extract(t.payload_json,'$.lineage.relationshipToParent'),'') IN ('','fork')
                """) { row in
                guard let key = row[0], let (run, project) = starts[key], run.id == row[2],
                      let start = run.start else { return }
                result.append(Session(.t3, key, run: run.id, project: project, name: row[1] ?? "Untitled thread",
                                      phase: .working, started: start, updated: start))
            }
            return result
        }) ?? []
    }
}
