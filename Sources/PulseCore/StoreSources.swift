import Foundation

// Each grant covers one specific provider folder. Never ask for the user's
// home directory, execute a provider binary or scan transcript directories.
public enum StoreSources {
    public static func folder(_ source: Source) -> String {
        switch source {
        case .t3: ".t3/userdata"
        case .codex: ".codex"
        case .claude: ".claude/sessions"
        default: HookEvent.folder
        }
    }

    public static func accepts(_ url: URL, for source: Source) -> Bool {
        url.isFileURL && url.standardizedFileURL.path.hasSuffix("/" + folder(source))
    }

    #if APP_STORE
    private static func key(_ source: Source) -> String { "sourceBookmark." + source.rawValue }
    private static let lock = NSLock()
    private static var opened: [Source: URL] = [:]

    static func hasGrant(_ source: Source) -> Bool {
        UserDefaults.standard.data(forKey: key(source)) != nil
    }

    public static func directory(_ source: Source) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        if let url = opened[source] { return url }
        guard let data = UserDefaults.standard.data(forKey: key(source)) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                                 relativeTo: nil, bookmarkDataIsStale: &stale),
              accepts(url, for: source), url.startAccessingSecurityScopedResource() else { return nil }
        if stale { try? save(url, source) }
        opened[source] = url
        return url
    }

    private static func save(_ url: URL, _ source: Source) throws {
        let data = try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                        includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(data, forKey: key(source))
    }

    public static func authorize(_ url: URL, for source: Source) throws {
        guard accepts(url, for: source), try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        else { throw CocoaError(.fileReadNoPermission) }
        try save(url, source)
        lock.lock()
        opened.removeValue(forKey: source)?.stopAccessingSecurityScopedResource()
        lock.unlock()
        guard directory(source) != nil else { throw CocoaError(.fileReadNoPermission) }
    }

    public static func forget(_ source: Source) {
        lock.lock()
        defer { lock.unlock() }
        UserDefaults.standard.removeObject(forKey: key(source))
        opened.removeValue(forKey: source)?.stopAccessingSecurityScopedResource()
    }
    #endif
}

extension T3Index {
    // Read projected thread state only. The Store build cannot invoke ~/.t3/bin/t3.
    func storeSessions(file: URL, environment: String?, now: Date) throws -> [Session] {
        try Database.read(file) { db in
            var result: [Session] = []
            try db.rows("""
                SELECT t.project_id, t.thread_id, t.title,
                  json_extract(t.payload_json,'$.lineage.relationshipToParent'),
                  json_extract(t.payload_json,'$.settledAt'), json_extract(t.payload_json,'$.snoozedUntil'),
                  json_extract(t.payload_json,'$.updatedAt')
                FROM orchestration_v2_projection_threads t
                WHERE t.archived_at IS NULL AND t.deleted_at IS NULL
                """) { row in
                guard let id = row[1], let project = projects[row[0] ?? ""], let run = project.runs[id],
                      run.pending || row[3] != "subagent" else { return }
                let phase: Phase
                if run.pending { phase = .input }
                else {
                    switch run.active != nil ? "running" : run.status {
                    case "running", "starting", "working", "preparing": phase = .working
                    case "waiting", "blocked": phase = .waiting
                    case "queued": phase = .queued
                    case "completed": phase = .completed
                    case "interrupted", "cancelled": phase = .interrupted
                    case "failed": phase = .failed
                    default: return
                    }
                }
                let start = run.active?.start ?? run.start
                if !phase.ongoing, row[4] != nil || (Self.date(row[5]) ?? .distantPast) > now { return }
                guard let stamp = phase.ongoing ? Self.date(row[6]) ?? start : run.end,
                      phase.ongoing || now.timeIntervalSince(stamp) <= Activity.recent else { return }
                result.append(Session(.t3, id, run: run.active?.id ?? run.id, project: project.title,
                    name: row[2] ?? "Untitled thread", phase: phase, started: start, updated: stamp,
                    t3Environment: environment))
            }
            return result
        }
    }
}

extension ClaudeReader {
    mutating func registeredSessions(in directory: URL, now: Date) throws -> [Session] {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let entries: [ClaudeEntry] = files.compactMap { file in
            guard file.pathExtension == "json",
                  let pid = Int32(file.deletingPathExtension().lastPathComponent), pid > 1,
                  let attr = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
                  attr.isRegularFile == true, attr.isSymbolicLink == false, (attr.fileSize ?? .max) < 65536,
                  let modified = attr.contentModificationDate, now.timeIntervalSince(modified) < 21600,
                  let data = try? Data(contentsOf: file), let item = try? JSONDecoder().decode(ClaudeEntry.self, from: data),
                  item.pid == nil || item.pid == Int(pid), item.phase != nil else { return nil }
            return item
        }
        if entries.isEmpty && files.contains(where: { $0.pathExtension == "json" }) { throw ReadError.unavailable }
        return sessions(entries, now: now)
    }
}
