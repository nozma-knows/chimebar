import XCTest
import CryptoKit
@testable import PulseCore

final class SyncTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let key = Data(repeating: 7, count: 32)
    let local = UUID(), remote = UUID()

    func update(time: Date, owner: UUID, rows: [Session]) -> DeviceUpdate {
        DeviceUpdate(version: 1, device: owner, name: "Other Mac", time: time, rows: rows.map(WireRow.init))
    }

    func testAuthenticatedEnvelope() throws {
        let packet = update(time: now, owner: remote, rows: Snapshot.examples(now: now).rows)
        let data = try packet.seal(key)
        XCTAssertNil(data.range(of: Data("Review permission changes".utf8)))
        XCTAssertEqual(try DeviceUpdate.open(data, key: key).rows, packet.rows)
        XCTAssertThrowsError(try DeviceUpdate.open(data, key: Data(repeating: 0, count: 32)))
        var damaged = data
        damaged[20] ^= 1
        XCTAssertThrowsError(try DeviceUpdate.open(damaged, key: key))
    }

    func testMergeAndExpiry() throws {
        let snapshot = Snapshot.examples(now: now)
        var peers = Peers()
        let packet = update(time: now, owner: remote, rows: snapshot.rows + snapshot.rows)
        XCTAssertFalse(peers.accept(packet, local: remote, now: now))
        XCTAssertFalse(peers.accept(packet, local: local, now: now + 120))
        XCTAssertTrue(peers.accept(packet, local: local, now: now))
        XCTAssertFalse(peers.accept(packet, local: local, now: now))
        let both = peers.merge(snapshot, now: now)
        XCTAssertEqual(both.running, 4)
        XCTAssertEqual(both.input, 2)
        XCTAssertEqual(Set(both.rows.map(\.id)).count, 8)
        XCTAssertTrue(both.rows.prefix(2).allSatisfy { $0.phase == .input })
        XCTAssertEqual(both.rows.filter { $0.machine == "Other Mac" }.count, 4)
        XCTAssertEqual(peers.merge(snapshot, now: now+151).rows, snapshot.rows)
    }

    func testEncryptedRemoteThreadKeepsItsEnvironmentAndNoActions() throws {
        let environment = UUID().uuidString.lowercased()
        let json = """
        {"threadId":"mcp:launch:a%3Ab","status":"running","updatedAt":"2026-12-31T01:02:03Z",
         "link":"https://app.t3.codes/threads/\(environment)/mcp%3Alaunch%3Aa%253Ab?prompt=discard#fragment"}
        """
        let thread = try JSONDecoder().decode(T3Thread.self, from: Data(json.utf8))
        let row = try XCTUnwrap(thread.session(in: .init(title: "Atlas")))
        let update = update(time: now, owner: remote, rows: [row])
        let encoded = String(decoding: try JSONEncoder().encode(update), as: UTF8.self)
        for unwanted in ["t3code:", "app.t3.codes", "discard", "fragment"] {
            XCTAssertFalse(encoded.contains(unwanted))
        }
        let packet = try DeviceUpdate.open(update.seal(key), key: key)
        var peers = Peers()
        XCTAssertTrue(peers.accept(packet, local: local, now: now))
        let received = try XCTUnwrap(peers.merge(Snapshot(), now: now).rows.first)
        let path = "\(environment)/mcp%3Alaunch%3Aa%253Ab"
        XCTAssertEqual(received.link?.absoluteString, "t3code://threads/\(path)")
        XCTAssertEqual(received.webLink?.absoluteString, "https://app.t3.codes/threads/\(path)")
        XCTAssertEqual(received.deviceID, remote)
        XCTAssertFalse(WireRow(row).matches(WireRow(Session(.t3, row.key, project: row.project,
            name: row.name, phase: row.phase, updated: row.updated))))
    }

    func testLegacyAndInvalidRoutesStayCopyOnly() throws {
        let json = """
        {"source":"T3 Code","key":"abc","name":"Check","project":"Test","phase":"Running","updated":0}
        """
        let legacy = try JSONDecoder().decode(WireRow.self, from: Data(json.utf8))
        XCTAssertNil(legacy.t3Environment)
        let environment = UUID().uuidString
        let badIDs = ["", ".", "..", "x/y", "x?prompt=y", "x#z", "%2f", "%252f", "a\\b", "a\nb"]
        for id in badIDs { XCTAssertNil(T3Route(environment: environment, thread: id)) }
        XCTAssertNil(T3Route(environment: environment + "/extra", thread: "x"))
        XCTAssertNil(T3Route(environment: "example.org", thread: "x"))
        for source in [Source.claude, .codex] {
            let row = Session(source, "id", project: "Atlas", name: "Test", phase: .working,
                              updated: now, t3Environment: environment)
            XCTAssertNil(row.link)
            XCTAssertNil(row.webLink)
        }
    }

    func testPairingValidation() throws {
        let config = Pairing(endpoint: URL(string: "wss://relay.example.workers.dev/v1/sync")!,
                             token: String(repeating: "x", count: 43), key: key)
        let data = try JSONEncoder().encode(config)
        XCTAssertEqual(try Pairing.load(data).endpoint, config.endpoint)
        for url in ["ws://relay.example.workers.dev/v1/sync", "wss://example.com/v1/sync",
                    "wss://foo.workers.dev/v1/sync?key=oops"] {
            let bad = Pairing(endpoint: URL(string: url)!, token: config.token, key: key)
            XCTAssertThrowsError(try Pairing.load(JSONEncoder().encode(bad)))
        }
    }
}
