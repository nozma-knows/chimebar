import XCTest
@testable import PulseCore

final class CompletionTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1800000000)

    func testCountIncludesExistingPeerResultsAndIgnoresAlertDismissal() throws {
        var local = Snapshot()
        let done = Session(.t3, "one", project: "Test", name: "Task", phase: .completed, updated: now)
        local.rows = [done, Session(.t3, "two", project: "Test", name: "Stop", phase: .interrupted, updated: now),
                      Session(.codex, "three", project: "Test", name: "Error", phase: .failed, updated: now)]
        var peer = done
        peer.updated = now - 899
        let remote = DeviceUpdate(version: 1, device: UUID(), name: "Laptop", time: now, rows: [WireRow(peer)])
        var peers = Peers()
        XCTAssertTrue(peers.accept(remote, local: UUID(), now: now))
        let combined = peers.merge(local, now: now)
        var inbox = Completions()
        inbox.record(done, now: now)
        XCTAssertEqual(inbox.items.count, 1)
        XCTAssertEqual(combined.completed, 2)
        XCTAssertEqual(combined.completedRows.map(\.machine), [nil, "Laptop"])
        inbox.dismissAll()
        XCTAssertEqual(combined.completed, 2)
        XCTAssertEqual(peers.merge(local, now: now + 2).completed, 1)
        local.rows[0].phase = .working
        XCTAssertEqual(peers.merge(local, now: now + 3).completed, 0)
    }

    func testOnlyCompletedAndOnlyOncePerFinish() throws {
        var list = Completions()
        var row = Session(.t3, "one", project: "Test", name: "Task", phase: .working, updated: now)
        for phase in [Phase.working, .waiting, .queued, .input, .interrupted, .failed] {
            row.phase = phase
            XCTAssertNil(list.record(row, now: now))
        }
        row.phase = .completed
        list.reconcile([row], now: now)
        XCTAssertTrue(list.items.isEmpty, "Existing finished rows on launch are silent")
        let first = try XCTUnwrap(list.record(row, now: now))
        XCTAssertNil(list.record(row, now: now + 1))
        list.dismiss(first.id)
        XCTAssertNil(list.record(row, now: now + 2))
        row.updated = now + 30
        let next = try XCTUnwrap(list.record(row, now: now + 30))
        XCTAssertNotEqual(first.id, next.id)
        list.dismiss(first.id)
        XCTAssertEqual(list.items, [next])
        row.phase = .working
        list.reconcile([row], now: now + 31)
        XCTAssertTrue(list.items.isEmpty)
    }

    func testMachineIdentityExpiryAndOffline() throws {
        let row = Session(.t3, "one", project: "Test", name: "Task", phase: .completed, updated: now)
        var other = row
        other.deviceID = UUID()
        other.machine = "Laptop"
        var list = Completions()
        let first = try XCTUnwrap(list.record(row, now: now))
        let second = try XCTUnwrap(list.record(other, now: now))
        XCTAssertEqual(list.items, [second, first])
        list.reconcile([row], now: now + 10)
        XCTAssertEqual(list.items, [first])
        XCTAssertNil(list.record(other, now: now + 12))
        list.reconcile([row], now: now + Activity.recent + 1)
        XCTAssertTrue(list.items.isEmpty)
        XCTAssertNil(list.record(row, now: now + Activity.recent + 2))
    }

    func testLinkRefreshKeepsNotificationTargetAndDoesNotReplay() throws {
        var list = Completions()
        let row = Session(.claude, "one", project: "Test", name: "Task", phase: .completed, updated: now)
        let first = try XCTUnwrap(list.record(row, now: now))
        var linked = row
        linked.claudeRemote = "session_example"
        list.reconcile([linked], now: now + 2)
        XCTAssertEqual(list.items.first?.session.link, linked.link)
        XCTAssertEqual(list.items.first?.id, first.id)
        list.dismissAll()
        list.reconcile([linked], now: now + 3)
        XCTAssertTrue(list.items.isEmpty)
    }
}
