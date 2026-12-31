import XCTest
@testable import AgentPulse

final class PlacementTests: XCTestCase {
    let screen = CGRect(x: -1600, y: 50, width: 1600, height: 900)
    let full = CGSize(width: 392, height: 555)

    func testDefaultAndResetAreTopCenter() {
        let frames = Placement.frames(at: nil, visible: screen, pillWidth: 122, size: full)
        XCTAssertEqual(frames.pill.midX, screen.midX)
        XCTAssertEqual(frames.panel.midX, frames.pill.midX)
        XCTAssertEqual(frames.panel.maxY, screen.maxY - 5)
        XCTAssertEqual(frames.pill.maxY, frames.panel.maxY)
    }

    func testAllCornersKeepPillAndDashboardOnScreen() {
        for x in [-2500, 1500] {
            for y in [-500, 1800] {
                let saved = Placement.moved(frame: CGRect(x: x, y: y, width: 122, height: 34),
                                            pillWidth: 122, display: "External", visible: screen)
                let large = Placement.frames(at: saved, visible: screen, pillWidth: 122, size: full)
                let small = Placement.frames(at: saved, visible: screen, pillWidth: 122,
                                             size: CGSize(width: 122, height: 34))
                XCTAssertTrue(screen.insetBy(dx: 5, dy: 5).contains(large.panel))
                XCTAssertTrue(large.panel.contains(large.pill))
                XCTAssertEqual(large.pill, small.panel)
            }
        }
    }

    func testRestoresPositionAndAdaptsToResolution() throws {
        let desired = CGRect(x: -1340, y: 190, width: 392, height: 555)
        let moved = Placement.moved(frame: desired, pillWidth: 122, display: "External", visible: screen)
        let restored = Placement.restored(try JSONEncoder().encode(moved))
        XCTAssertEqual(restored, moved)
        XCTAssertEqual(Placement.frames(at: restored, visible: screen, pillWidth: 122, size: full).panel, desired)
        let smaller = CGRect(x: 0, y: -700, width: 1024, height: 640)
        let changed = Placement.frames(at: restored, visible: smaller, pillWidth: 176, size: full)
        XCTAssertTrue(smaller.contains(changed.panel))
        XCTAssertTrue(changed.panel.contains(changed.pill))
        XCTAssertNil(Placement.restored(Data("bad".utf8)))
        XCTAssertNil(Placement.restored(try JSONEncoder().encode(
            Placement(display: "test", horizontal: -1, vertical: 1))))
    }

    func testDragUsesFixedOriginAndIgnoresClickJitter() {
        var drag = PanelDrag(start: CGPoint(x: 50, y: 50), frame: screen, wasExpanded: false)
        XCTAssertNil(drag.proposedFrame(at: CGPoint(x: 51, y: 48)))
        XCTAssertFalse(drag.moved)
        XCTAssertEqual(drag.proposedFrame(at: CGPoint(x: 80, y: 90)), screen.offsetBy(dx: 30, dy: 40))
        XCTAssertEqual(drag.proposedFrame(at: CGPoint(x: 70, y: 80)), screen.offsetBy(dx: 20, dy: 30))
        XCTAssertEqual(drag.proposedFrame(at: drag.start), screen)
        XCTAssertTrue(drag.moved)
    }
}
