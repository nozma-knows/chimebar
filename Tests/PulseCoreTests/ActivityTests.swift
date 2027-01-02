import XCTest
import SQLite3
@testable import PulseCore

final class ActivityTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func testStoreAccessIsSpecificToTheChosenSource() {
        let home = URL(fileURLWithPath: "/Users/example")
        for source in Source.allCases {
            let dir = home.appendingPathComponent(StoreSources.folder(source))
            XCTAssertTrue(StoreSources.accepts(dir, for: source))
            XCTAssertFalse(StoreSources.accepts(home, for: source))
            XCTAssertFalse(StoreSources.accepts(dir.appendingPathComponent(".."), for: source))
            XCTAssertFalse(StoreSources.accepts(dir.appendingPathComponent("history"), for: source))
            for other in Source.allCases where other != source {
                XCTAssertEqual(StoreSources.accepts(dir, for: other), source.isIntegration && other.isIntegration)
            }
        }
    }

    func row(_ phase: Phase, source: Source = .t3, key: String = "session",
             age: TimeInterval = 0, run: String = "r") -> Session {
        Session(source, key, run: run, project: "Example", name: "Test",
                phase: phase, started: now - 101, updated: now - age)
    }

    func testProjectLabelOmitsPlaceholdersAndPreservesSessionIdentity() {
        for project in [" No project ", "NO PROJECT", "", "T3 Code", " Atlas "] {
            let session = Session(.t3, "test", project: project, name: "Update onboarding",
                                  phase: .working, updated: now)
            XCTAssertEqual(session.displayProject, project == " Atlas " ? "Atlas" : nil)
            XCTAssertEqual(session.project, project)
            XCTAssertEqual(session.id, "T3 Code/test")
        }
    }

    func testTransitionsWithoutStartupOrRepeatAlerts() {
        var activity = Activity()
        var alerts: [Phase] = []
        for phase in [Phase.completed, .working, .input, .input, .working, .completed, .completed] {
            let (state, events) = activity.merge([row(phase)], nativeIDs: [], issues: [:], now: now)
            XCTAssertEqual(state.input, phase == .input ? 1 : 0)
            XCTAssertEqual(state.running, phase == .working ? 1 : 0)
            alerts += events.map(\.phase)
        }
        XCTAssertEqual(alerts, [.input, .completed])
    }

    func testOfflineIsNotCompletionAndReturnDoesNotAlert() {
        var activity = Activity()
        _ = activity.merge([row(.working)], nativeIDs: [], issues: [:], now: now)
        let (offline, changes) = activity.merge([], nativeIDs: [], issues: [.t3:"Offline"], now: now)
        XCTAssertTrue(offline.rows.isEmpty)
        XCTAssertTrue(changes.isEmpty)
        XCTAssertTrue(activity.merge([row(.input)], nativeIDs: [], issues: [:], now: now).1.isEmpty)
    }

    func testMissingAndStaleData() {
        var activity = Activity()
        let rows = [row(.working, age: 21601), row(.input, key:"a", age: -240),
                    row(.failed, key: "b", age: 901), row(.completed, key:"c", age: 899)]
        let s = activity.merge(rows, nativeIDs: [], issues: [:], now: now).0
        XCTAssertEqual(s.rows.map(\.key), ["c"])
        XCTAssertFalse(s.hasActivity)
        XCTAssertEqual(activity.merge(rows, nativeIDs: [], issues: [:], now: now + 400).0.rows.map(\.key), ["a"])
        XCTAssertNil(Session(.claude, "x", project: "", name: "", phase: .working, updated: now).duration(now: now))
    }

    func testNativeDedupAndGroupOrdering() {
        var activity = Activity()
        let rows = [row(.working, key:"a"), row(.input, source:.codex, key:"native"),
                    row(.completed, key:"c"), row(.working, source:.claude, key:"b"),
                    row(.failed, key:"e"), row(.working, key:"a", age: 8), row(.input, key:"d")]
        let s = activity.merge(rows, nativeIDs: ["native"], issues: [:], now: now).0
        XCTAssertEqual(s.rows.map(\.phase), [.input, .failed, .working, .working, .completed])
        XCTAssertEqual(s.rows.first(where: { $0.key == "a" })?.updated, now)
        XCTAssertEqual(s.running, 2)
        XCTAssertEqual(s.input, 1)
    }

    func testCLIStatusAndNativeLinks() throws {
        let uuid = UUID().uuidString
        let json = """
        [{"threadId":"test:1","status":"running","waitingForInput":true,"updatedAt":"2026-12-31T02:48:21Z",
          "link":"https://app.t3.codes/threads/\(uuid)/test%3A1?prompt=discard"},
         {"threadId":"b","status":"running","relationshipToParent":"subagent"},
         {"threadId":"c","status":"running","blockedOnThreadWait":true},
         {"threadId":"d","status":"idle","link":"https://untrusted.invalid/threads/\(uuid)/d"},
         {"threadId":"e","status":"queued"},{"threadId":"f","status":"new_unknown"}]
        """
        let items = try JSONDecoder().decode([T3Thread].self, from: Data(json.utf8))
        XCTAssertEqual(items.map(\.phase), [.input, nil, .waiting, nil, .queued, nil])
        let session = items[0].session(in: .init(title: "Atlas"))
        XCTAssertEqual(session?.link?.absoluteString, "t3code://threads/\(uuid)/test%3A1")
        XCTAssertEqual(session?.webLink?.absoluteString, "https://app.t3.codes/threads/\(uuid)/test%3A1")
        XCTAssertNil(items[3].environment)
        XCTAssertNotNil(T3Index.date("2026-12-31T02:48:21.419Z"))
        XCTAssertNotNil(T3Index.date("2026-12-31T02:48:21Z"))
        XCTAssertNil(T3Index.date("invalid"))
    }

    func testClaudeLifecycleAndIdleShells() throws {
        var claude = ClaudeReader()
        func poll(_ status: String, _ age: Double) throws -> [Session] {
            let data = Data(#"[{"cwd":"/tmp/Orbit","sessionId":"a","kind":"interactive","status":"\#(status)"}]"#.utf8)
            return claude.sessions(try JSONDecoder().decode([ClaudeEntry].self, from: data), now: now+age)
        }
        XCTAssertTrue(try poll("idle", 0).isEmpty)
        XCTAssertEqual(try poll("busy", 1).first?.project, "Orbit")
        XCTAssertEqual(try poll("waiting", 2).first?.phase, .input)
        XCTAssertEqual(try poll("idle", 3).first?.phase, .completed)
        XCTAssertEqual(try poll("idle", 30).first?.updated, now+3)
        XCTAssertTrue(try poll("idle", 920).isEmpty)
        _ = try poll("busy", 940)
        XCTAssertTrue(claude.sessions([], now: now+941).isEmpty)
    }

    func testT3RunClockAndIndexRace() throws {
        let data = Data("""
            {"threadId":"a","status":"completed","latestRunId":"r","updatedAt":"2027-01-15T08:00:00Z"}
            """.utf8)
        let thread = try JSONDecoder().decode(T3Thread.self, from: data)
        var project = T3Index.Project(title: "Orbit")
        XCTAssertNil(thread.session(in: project))
        project.runs["a"] = .init(id: "other", status: "completed", start: now-30, end: now, pending: false)
        XCTAssertNil(thread.session(in: project))
        project.runs["a"] = .init(id: "r", status: "completed", start: now-3300, end: now-3200, pending: false)
        let finished = try XCTUnwrap(thread.session(in: project))
        XCTAssertEqual(finished.updated, now-3200)
        XCTAssertEqual(finished.duration(now: now), "1:40")
        var activity = Activity()
        XCTAssertTrue(activity.merge([finished], nativeIDs: [], issues: [:], now: now).0.rows.isEmpty)
    }

    func testT3QueuedFollowupsKeepTheActiveTimer() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
            CREATE TABLE projection_projects(project_id,title,deleted_at,archived_at);
            INSERT INTO projection_projects VALUES ('p','Test',null,null);
            CREATE TABLE orchestration_v2_projection_threads(project_id,thread_id,deleted_at,archived_at);
            INSERT INTO orchestration_v2_projection_threads VALUES ('p','t',null,null);
            CREATE TABLE orchestration_v2_projection_runtime_requests(thread_id,status);
            CREATE TABLE orchestration_v2_projection_provider_threads(payload_json);
            CREATE TABLE orchestration_v2_projection_runs(thread_id,run_id,ordinal,status,payload_json,completed_at);
            INSERT INTO orchestration_v2_projection_runs VALUES
              ('t','one',1,'running','{"startedAt":"2026-12-31T03:01:34.669Z"}',null),
              ('t','two',2,'queued','{}',null),
              ('t','three',3,'queued','{}',null);
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        func read(_ latest: String = "three", status: String = "running") throws -> Session {
            let thread = try JSONDecoder().decode(T3Thread.self, from: Data("""
                {"threadId":"t","status":"\(status)","latestRunId":"\(latest)","updatedAt":"2026-12-31T03:04:12Z"}
                """.utf8))
            let project = try XCTUnwrap(T3Index.read(file).projects["p"])
            return try XCTUnwrap(thread.session(in: project))
        }
        let first = try read()
        XCTAssertEqual(first.run, "one")
        XCTAssertEqual(first.duration(now: try XCTUnwrap(T3Index.date("2026-12-31T03:04:12Z"))), "2:37")
        // Canceling the newest follow-up can move the CLI pointer back while the index keeps its row.
        XCTAssertEqual(sqlite3_exec(db, """
            UPDATE orchestration_v2_projection_runs SET status='cancelled' WHERE run_id='three';
            """, nil, nil, nil), SQLITE_OK)
        let remaining = try read("two")
        XCTAssertEqual(remaining.run, "one")
        XCTAssertEqual(remaining.started, first.started)
        XCTAssertEqual(try read("one").started, first.started)
        XCTAssertNil(try read("unrelated").started)
        XCTAssertNil(try read("two", status: "queued").started)
        XCTAssertEqual(sqlite3_exec(db, """
            UPDATE orchestration_v2_projection_runs SET status='completed',completed_at='2026-12-31T03:05:39Z'
                WHERE run_id='one';
            """, nil, nil, nil), SQLITE_OK)
        XCTAssertNil(try read().started)
        XCTAssertEqual(sqlite3_exec(db, """
            UPDATE orchestration_v2_projection_runs SET status='running',payload_json='{"startedAt":"2026-12-31T03:05:40Z"}'
                WHERE run_id='two';
            """, nil, nil, nil), SQLITE_OK)
        let second = try read()
        XCTAssertEqual(second.run, "two")
        XCTAssertEqual(second.duration(now: try XCTUnwrap(T3Index.date("2026-12-31T03:05:45Z"))), "0:05")
    }

    func testNewRunWithSameStatusCanNotify() {
        var activity = Activity()
        _ = activity.merge([row(.completed)], nativeIDs: [], issues: [:], now: now)
        let changes = activity.merge([row(.completed, run: "next")], nativeIDs: [], issues: [:], now: now).1
        XCTAssertEqual(changes.map(\.run), ["next"])
    }

    func testDurationUsesFinishTime() {
        XCTAssertEqual(row(.completed, age: 40).duration(now: now + 999), "1:01")
        XCTAssertEqual(row(.working).duration(now: now + 3600), "1h 01m")
        XCTAssertNil(row(.completed, age: 150).duration(now: now))
    }

    func testCodexMetadataOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func fixture(_ file: String, _ sql: String) throws {
            var db: OpaquePointer?
            XCTAssertEqual(sqlite3_open(dir.appendingPathComponent(file).path, &db), SQLITE_OK)
            defer { sqlite3_close(db) }
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        }
        let native = UUID().uuidString, t3 = UUID().uuidString
        try fixture("state_5.sqlite", """
            CREATE TABLE threads(id,cwd,name,archived,agent_role,attached_thread_parent_id,source,originator);
            INSERT INTO threads VALUES ('\(native)','/tmp/Atlas',null,0,null,null,'cli','codex_cli_rs'),
                                       ('\(t3)','/tmp/Atlas',null,0,null,null,'vscode','T3 Code');
            """)
        try fixture("thread_history_1.sqlite", """
            CREATE TABLE thread_turns(thread_id,turn_id,status,started_at,completed_at,rollout_ordinal);
            INSERT INTO thread_turns VALUES ('\(native)','r1','completed',1799999900,1799999990,1),
                                            ('\(native)','r2','inProgress',1799999999,null,2),
                                            ('\(t3)','r3','inProgress',1799999999,null,1);
            """)
        let result = try CodexReader.rows(dir: dir, now: now)
        XCTAssertEqual(result.map(\.key), [native])
        XCTAssertEqual(result.first?.phase, .working)
        XCTAssertEqual(result.first?.run, "r2")
        XCTAssertTrue(try CodexReader.rows(dir: dir, now: now+22000).isEmpty)
    }
}

extension ActivityTests {
    @MainActor
    func testNewT3RunFromFileEventBeforeCLIVerification() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = home.appendingPathComponent(".t3/userdata")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data("{\"pid\":\(getpid())}".utf8).write(to: dir.appendingPathComponent("server-runtime.json"))
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dir.appendingPathComponent("statev2.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        func execute(_ sql: String) {
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        }
        execute("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE projection_projects(project_id,title,deleted_at,archived_at);
            INSERT INTO projection_projects VALUES ('p','Playground',NULL,NULL);
            CREATE TABLE orchestration_v2_projection_threads(project_id,thread_id,deleted_at,archived_at,title,payload_json);
            CREATE TABLE orchestration_v2_projection_runtime_requests(thread_id,status);
            CREATE TABLE orchestration_v2_projection_provider_threads(payload_json);
            CREATE TABLE orchestration_v2_projection_runs(thread_id,run_id,ordinal,status,payload_json,completed_at);
            """)
        let detector = T3Starts(home: home)
        _ = await detector.changes(now: now)
        let ready = expectation(description: "Metadata write wakes dashboard")
        var snapshot = Snapshot()
        let watcher = SessionWatcher(directory: { home.appendingPathComponent(StoreSources.folder($0)) }) { sources in
            XCTAssertEqual(sources, [.t3])
            Task { @MainActor in
                if let batch = await detector.changes(now: self.now), !batch.isEmpty {
                    snapshot.includeStarts(batch)
                    ready.fulfill()
                }
            }
        }
        defer { withExtendedLifetime(watcher) {} }
        let start = ContinuousClock.now
        execute("""
            BEGIN;
            INSERT INTO orchestration_v2_projection_threads VALUES
              ('p','main',NULL,NULL,'New task','{"lineage":{}}'),
              ('p','child',NULL,NULL,'Child','{"lineage":{"relationshipToParent":"subagent"}}'),
              ('p','approval',NULL,NULL,'Pending','{"lineage":{}}'),
              ('p','old',NULL,NULL,'Old','{"lineage":{}}');
            INSERT INTO orchestration_v2_projection_runtime_requests VALUES ('approval','pending');
            INSERT INTO orchestration_v2_projection_runs
              SELECT thread_id,'run',1,'running',json_object('startedAt',
                CASE WHEN thread_id='old' THEN '\((now-60).ISO8601Format())' ELSE '\(now.ISO8601Format())' END),NULL
              FROM orchestration_v2_projection_threads;
            COMMIT;
            """)
        await fulfillment(of: [ready], timeout: 1.5)
        print("T3 WAL commit to snapshot", start.duration(to: .now))
        XCTAssertEqual(snapshot.rows.map(\.name), ["New task"])
        let file = dir.appendingPathComponent("statev2.sqlite")
        let sandbox = try T3Index.read(file).storeSessions(file: file, environment: nil, now: now)
        XCTAssertEqual(Set(sandbox.map(\.name)), Set(["New task", "Pending", "Old"]))
        XCTAssertEqual(sandbox.first { $0.name == "Pending" }?.phase, .input)
        XCTAssertEqual(sandbox.first { $0.name == "New task" }?.phase, .working)
        let unchanged = await detector.changes(now: now)
        XCTAssertNil(unchanged)
        let batch = snapshot.rows
        snapshot.includeStarts(batch)
        XCTAssertEqual(snapshot.rows.count, 1)
        snapshot.rows = [Session(.t3, "main", run: "run", project: "Playground", name: "New task",
                                 phase: .completed, started: now, updated: now+1)]
        snapshot.includeStarts(batch)
        XCTAssertEqual(snapshot.rows.first?.phase, .completed)
    }

    @MainActor
    func testWatcherHandlesNewAndRotatedLogs() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = folder.appendingPathComponent("state_5.sqlite-wal")
        var events = 0
        let watcher = SessionWatcher(directory: { home.appendingPathComponent(StoreSources.folder($0)) }) { sources in
            XCTAssertEqual(sources, [.codex])
            events += 1
        }
        defer { withExtendedLifetime(watcher) {} }
        for iteration in 1...3 {
            if iteration < 3 { try Data([0]).write(to: file, options: .atomic) }
            else { try Data([1,2,3]).write(to: file) }
            for _ in 0..<60 where events < iteration { try await Task.sleep(for: .milliseconds(25)) }
            XCTAssertEqual(events, iteration)
        }
    }
}
