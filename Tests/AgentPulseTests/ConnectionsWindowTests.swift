import AppKit
import PulseCore
import XCTest

@testable import AgentPulse

final class ConnectionsWindowTests: XCTestCase {
    func testLocalLinksArePrivateUntilShared() throws {
        let row = Session(.claude, "123", project: "", name: "Example", phase: .working, updated: Date())
        let link = try XCTUnwrap(Conversation(address: "https://claude.ai/code/session_example", title: "Test"))
        var saved = SavedConnections()
        saved.links = [link]
        saved.bindings[row.id] = link.id
        var snapshot = Snapshot()
        snapshot.rows = [row]
        XCTAssertEqual(saved.applying(to: snapshot).rows.first?.link, link.url)
        XCTAssertNil(saved.applying(to: snapshot, sharing: true).rows.first?.link)
        saved.shared.insert(link.id)
        XCTAssertEqual(saved.applying(to: snapshot, sharing: true).rows.first?.link, link.url)
        saved.remove(link)
        XCTAssertTrue(saved.bindings.isEmpty && saved.shared.isEmpty && saved.links.isEmpty)
    }

    @MainActor
    func testConnectionsWindowCanOpenWithoutConnecting() async throws {
        _ = NSApplication.shared
        let controller = Controller()
        let settings = PreferencesWindow(controller: controller, page: .settings(.general))
        settings.window.orderFrontRegardless()
        defer { settings.window.close() }
        let row = Session(.codex, UUID().uuidString, project: "", name: "Example", phase: .working, updated: Date())
        for selection in [nil, row] {
            settings.openConnections(ConnectionRoute(row: selection))
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(settings.page, .settings(.connections))
            XCTAssertEqual(settings.route.row, selection)
            XCTAssertEqual(settings.window.contentLayoutRect.width, 728, accuracy: 2)
            XCTAssertNil(settings.window.attachedSheet)
        }
        settings.editingMachine = true
        settings.select(.settings(.machines))
        XCTAssertEqual(settings.page, .settings(.connections))
        settings.editingMachine = false
        settings.select(.settings(.machines))
        XCTAssertNil(settings.route.row)
    }
}
