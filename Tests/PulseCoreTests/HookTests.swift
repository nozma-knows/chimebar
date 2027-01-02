import XCTest
@testable import PulseCore

final class HookTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testOnlyValidRecentRecordsBecomeSessions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func write(_ source: Source, _ key: String, _ phase: Phase, age: Double = 0, project: String = "Example") throws {
            let event: [String: Any] = ["version": 1, "key": key, "source": source.rawValue,
                "started": now.timeIntervalSince1970 - age - 2, "updated": now.timeIntervalSince1970 - age,
                "phase": phase.rawValue, "project": project, "name": "ignored", "link": "https://example.org"]
            try JSONSerialization.data(withJSONObject: event).write(to: dir.appendingPathComponent(HookEvent.file(source, key)))
        }
        for source in Source.integrations { try write(source, "s_12345678", .working) }
        try write(.cursor, "old", .completed, age: 901)
        try write(.gemini, "tooOld", .working, age: 21601)
        try write(.copilot, "future", .working, age: -90)
        try write(.t3, "spoof", .working)
        try write(.opencode, "bad key", .working)
        try write(.gemini, "absolute", .input, project: "/some/path")
        let valid = HookEvent.read(dir, now: now)
        XCTAssertEqual(valid.count, 4)
        XCTAssertEqual(Set(valid.map(\.source)), Set(Source.integrations))
        XCTAssertTrue(valid.allSatisfy { $0.name == $0.source.rawValue + " · 12345678" && $0.link == nil && $0.duration(now: now) == "0:02" })
        var activity = Activity()
        XCTAssertTrue(activity.merge(valid, nativeIDs: [], issues: [:], now: now).1.isEmpty)
        try write(.gemini, "s_12345678", .input)
        try write(.opencode, "s_12345678", .completed)
        let changed = HookEvent.read(dir, now: now)
        let (snapshot, alerts) = activity.merge(changed, nativeIDs: [], issues: [:], now: now)
        XCTAssertEqual(snapshot.input, 1)
        XCTAssertEqual(snapshot.running, 2)
        XCTAssertEqual(snapshot.completed, 1)
        XCTAssertEqual(alerts.count, 2)
        XCTAssertTrue(activity.merge(changed, nativeIDs: [], issues: [:], now: now).1.isEmpty)
        XCTAssertTrue(activity.merge(changed, nativeIDs: ["s_12345678"], issues: [:], now: now).0.rows.isEmpty)
    }

    func testResumeCommandUsesOnlyVerifiedSessionSyntax() {
        func command(_ source: Source, _ key: String, _ phase: Phase = .completed) -> String? {
            ConnectionTarget.resumeCommand(for: Session(source, key, project: "untrusted", name: "ignored",
                                                       phase: phase, updated: now))
        }
        let id = UUID().uuidString.lowercased()
        XCTAssertEqual(command(.gemini, id), "gemini --resume " + id)
        XCTAssertEqual(command(.copilot, id), "copilot --resume=" + id)
        XCTAssertEqual(command(.opencode, "ses_abc123"), "opencode --session ses_abc123")
        XCTAssertNil(command(.opencode, "ses_abc123; echo"))
        XCTAssertNil(command(.cursor, id))
        XCTAssertNil(command(.gemini, id, .input))
        XCTAssertNil(command(.copilot, id, .working))
        XCTAssertNil(command(.copilot, "--help"))
    }

    func testMixedVersionSnapshot() throws {
        let key = Data(repeating: 5, count: 32)
        let rows = Source.integrations.map { WireRow(Session($0, "session", project: "test", name: "agent", phase: .working, updated: now)) }
        let packet = DeviceUpdate(version: 1, device: UUID(), name: "VM", time: now,
                                  rows: Snapshot.examples(now: now).rows.map(WireRow.init), extraRows: rows)
        let decoded = try DeviceUpdate.open(packet.seal(key), key: key)
        XCTAssertTrue(decoded.rows.allSatisfy { Source.builtIn.contains($0.source) })
        var peers = Peers()
        XCTAssertTrue(peers.accept(decoded, local: UUID(), now: now))
        XCTAssertEqual(peers.merge(Snapshot(), now: now).rows.count, 8)
        var tooLarge = packet
        tooLarge.extraRows = Array(repeating: rows[0], count: 97)
        var empty = Peers()
        XCTAssertFalse(empty.accept(tooLarge, local: UUID(), now: now))
    }

    @MainActor func testWatcherWakesOnAtomicEvent() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = home.appendingPathComponent(HookEvent.folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let signal = expectation(description: "integration events")
        signal.assertForOverFulfill = false
        let watcher = SessionWatcher(directory: { home.appendingPathComponent(StoreSources.folder($0)) }) { sources in
            if !sources.isDisjoint(with: Source.integrations) { signal.fulfill() }
        }
        try Data("{}".utf8).write(to: dir.appendingPathComponent("test.json"), options: .atomic)
        await fulfillment(of: [signal], timeout: 2)
        withExtendedLifetime(watcher) {}
    }
}
