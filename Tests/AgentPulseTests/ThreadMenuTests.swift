import AppKit
import PulseCore
import XCTest
@testable import AgentPulse

final class ThreadMenuTests: XCTestCase {
    @MainActor
    func testThreadActionsPointAtSelectedSession() async {
        _ = NSApplication.shared
        let controller = Controller()
        let row = Session(.t3, "mcp:example", project: "Test", name: "Test", phase: .working,
                          updated: Date(), t3Environment: UUID().uuidString)
        let menu = controller.threadMenu(row)
        let actions = menu.items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(actions.map(\.title), ["Open in T3 Code", "Open in Browser", "Copy Thread Link", "Copy Session ID"])
        for item in actions {
            XCTAssertEqual(item.representedObject as? Session, row)
            XCTAssertTrue(item.target === controller)
            XCTAssertNotNil(item.action)
        }
    }
}
