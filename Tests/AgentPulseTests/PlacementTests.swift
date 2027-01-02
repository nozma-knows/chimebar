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

final class NotchTests: XCTestCase {
    // A laptop placed above and to the left of an external display.
    let frame = CGRect(x: -1200, y: 900, width: 1512, height: 982)
    let left = CGRect(x: -1200, y: 1850, width: 668, height: 32)
    let right = CGRect(x: -356, y: 1850, width: 668, height: 32)

    func testUsesActualCameraGapOnOffsetDisplay() throws {
        let camera = try XCTUnwrap(TopAnchor.detect(frame: frame, inset: 32, left: left, right: right))
        XCTAssertEqual(camera.gap, 176)
        XCTAssertEqual(camera.center.x, frame.midX)
        XCTAssertFalse(camera.simulated)
        let expanded = camera.frame(size: CGSize(width: 416, height: 576))
        let width = camera.compactWidth(.dashboardDemo(), failure: false, waiting: false)
        let compact = camera.frame(size: CGSize(width: width, height: camera.height))
        XCTAssertTrue(expanded.contains(compact))
        XCTAssertEqual(compact.maxY, frame.maxY)
        XCTAssertEqual(compact.minY, left.minY)
        XCTAssertTrue(frame.contains(expanded))
        XCTAssertEqual(expanded.midX, compact.midX)
        XCTAssertGreaterThan(width, camera.gap)
    }

    func testDockedUsesPhysicalEdgeWithVisibleOrHiddenMenu() throws {
        // Offset screen, vertical Dock on the left and a 30-point menu bar.
        let usable = CGRect(x: frame.minX + 57, y: frame.minY, width: frame.width - 57, height: frame.height - 30)
        for visible in [usable, frame] {
            let monitor = OverlayDisplay(id: "monitor", name: "Monitor", frame: frame, visible: visible, housing: nil)
            let dock = try XCTUnwrap(monitor.dockAnchor())
            XCTAssertTrue(dock.isFlat)
            XCTAssertFalse(dock.simulated)
            let width = dock.compactWidth(.dashboardDemo(), failure: false, waiting: false)
            XCTAssertLessThan(width, 200)
            let compact = dock.frame(size: CGSize(width: width, height: dock.height))
            let open = dock.frame(size: CGSize(width: 416, height: 576))
            XCTAssertEqual(compact.maxY, frame.maxY)
            XCTAssertEqual(open.maxY, frame.maxY)
            XCTAssertEqual(compact.midX, frame.midX)
            XCTAssertTrue(open.contains(compact))
            XCTAssertTrue(frame.contains(open))
        }
    }

    func testCameraWinsEvenWithAutoHiddenMenu() throws {
        let camera = try XCTUnwrap(TopAnchor.detect(frame: frame, inset: 32, left: left, right: right))
        let laptop = OverlayDisplay(id: "mac", name: "Laptop", frame: frame, visible: frame, housing: camera, topInset: 32)
        XCTAssertEqual(laptop.dockAnchor(), camera)
        XCTAssertEqual(laptop.usable.maxY, frame.maxY - 32)
        let unknown = OverlayDisplay(id: "mac", name: "Laptop", frame: frame, visible: frame, housing: nil, topInset: 32)
        XCTAssertNil(unknown.dockAnchor())
    }

    func testValidNotchStaysDockedWhenStatusItemEntersDashboardMargin() throws {
        let camera = try XCTUnwrap(TopAnchor.detect(frame: frame, inset: 32, left: left, right: right))
        let laptop = OverlayDisplay(id: "mac", name: "Laptop", frame: frame, visible: frame,
                                    housing: camera, topInset: 32)
        let width = camera.compactWidth(.dashboardDemo(), failure: false, waiting: false)
        let compact = camera.frame(size: CGSize(width: width, height: camera.height))
        let nearby = CGRect(x: compact.maxX + 8, y: left.minY, width: 110, height: 32)
        XCTAssertFalse(nearby.intersects(compact))
        XCTAssertEqual(laptop.dockAnchor(statusItem: nearby), camera)
        let adjacent = CGRect(x: right.minX, y: right.minY, width: 110, height: 32)
        XCTAssertEqual(laptop.dockAnchor(statusItem: adjacent), camera)
    }

    func testScaledNotchWithSpaceForCountersKeepsDockedStyle() throws {
        let small = CGRect(x: 0, y: 0, width: 1024, height: 665)
        let camera = try XCTUnwrap(TopAnchor.detect(frame: small, inset: 24,
            left: CGRect(x: 0, y: 641, width: 450, height: 24),
            right: CGRect(x: 574, y: 641, width: 450, height: 24)))
        let laptop = OverlayDisplay(id: "mac", name: "Laptop", frame: small, visible: small,
                                    housing: camera, topInset: 24)
        XCTAssertEqual(laptop.dockAnchor(), camera)
        XCTAssertTrue(small.contains(camera.frame(size: CGSize(width: 416, height: 500))))
    }

    func testCrowdedMenuFallbackIsTemporaryAndDisplayLocal() throws {
        let small = CGRect(x: 0, y: 0, width: 1024, height: 768)
        XCTAssertNil(OverlayDisplay(id: "a", name: "Small", frame: small, visible: small, housing: nil).dockAnchor())
        let screen = OverlayDisplay(id: "b", name: "Office", frame: frame, visible: frame, housing: nil)
        let crowded = CGRect(x: frame.midX + 150, y: frame.maxY - 30, width: 110, height: 30)
        XCTAssertNil(screen.dockAnchor(statusItem: crowded))
        XCTAssertNotNil(screen.dockAnchor(statusItem: crowded.offsetBy(dx: 350, dy: 0)))
        XCTAssertNotNil(screen.dockAnchor(statusItem: crowded.offsetBy(dx: 0, dy: -982)))
        XCTAssertNotNil(screen.dockAnchor(statusItem: frame))
        XCTAssertNotNil(screen.dockAnchor())
    }

    func testPriorAutomaticPreferenceDecodesAsDocked() throws {
        let old = #"{"styles":{"a":"automatic","b":"pill","c":"menu"},"previous":{"c":"automatic"},"positions":{},"legacyMenuOnly":false}"#
        var saved = try JSONDecoder().decode(OverlaySettings.self, from: Data(old.utf8))
        XCTAssertEqual(saved.style(on: "a"), .docked)
        XCTAssertEqual(saved.style(on: "b"), .pill)
        XCTAssertEqual(saved.style(on: "c"), .menu)
        saved.toggleMenu(on: "c")
        XCTAssertEqual(saved.style(on: "c"), .docked)
    }

    func testDockedFollowsMainScreenUntilPinned() throws {
        let laptop = OverlayDisplay(id: "mac", name: "Laptop", frame: frame, visible: frame,
            housing: .detect(frame: frame, inset: 32, left: left, right: right))
        let monitor = OverlayDisplay(id: "other", name: "Office", frame: frame, visible: frame, housing: nil)
        var settings = OverlaySettings()
        func anchor(_ screens: [OverlayDisplay]) -> TopAnchor? {
            guard let screen = settings.target(in: screens) else { return nil }
            return settings.style(on: screen.id) == .docked ? screen.dockAnchor() : nil
        }
        XCTAssertEqual(anchor([laptop, monitor]), laptop.housing)
        XCTAssertTrue(try XCTUnwrap(anchor([monitor, laptop])).isFlat)
        settings.preferred = laptop.id
        XCTAssertEqual(anchor([monitor, laptop]), laptop.housing)
        XCTAssertTrue(try XCTUnwrap(anchor([monitor])).isFlat)
        settings.set(.docked, on: laptop.id)
        settings.toggleMenu(on: laptop.id)
        XCTAssertNil(anchor([monitor, laptop]))
        settings.toggleMenu(on: laptop.id)
        XCTAssertEqual(anchor([monitor, laptop]), laptop.housing)
        settings.preferred = nil
        settings.set(.pill, on: monitor.id)
        XCTAssertNil(anchor([monitor, laptop]))
        XCTAssertEqual(anchor([laptop]), laptop.housing)
    }

    func testNoFalseCameraOnExternalOrInvalidScreens() {
        XCTAssertNil(TopAnchor.detect(frame: frame, inset: 0, left: left, right: right))
        XCTAssertNil(TopAnchor.detect(frame: frame, inset: 32, left: nil, right: right))
        XCTAssertNil(TopAnchor.detect(frame: frame, inset: 32, left: left, right: .zero))
        XCTAssertNil(TopAnchor.detect(frame: frame, inset: 32, left: right, right: left))
        XCTAssertNil(TopAnchor.detect(frame: frame, inset: 32, left: left.offsetBy(dx: 0, dy: -1), right: right))
    }

    func testShapeKeepsTopAnchorDuringReveal() {
        let rect = CGRect(x: 0, y: 0, width: 416, height: 486)
        var last = CGRect.zero
        for step in 0...20 {
            let path = NotchOutline(progress: CGFloat(step) / 20, compactWidth: 336, barHeight: 34).path(in: rect)
            let bounds = path.boundingRect
            XCTAssertEqual(bounds.midX, rect.midX, accuracy: 0.001)
            XCTAssertEqual(bounds.minY, rect.minY)
            XCTAssertGreaterThanOrEqual(bounds.width, last.width)
            XCTAssertGreaterThanOrEqual(bounds.height, last.height)
            XCTAssertTrue(path.contains(CGPoint(x: rect.midX, y: 30)))
            last = bounds
        }
        XCTAssertEqual(last, rect)
    }

    func testPerDisplayOverrideSurvivesUnplugAndRestart() throws {
        let id = "NotchTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let laptop = OverlayDisplay(id: "mac", name: "Laptop", frame: frame, visible: frame,
            housing: .detect(frame: frame, inset: 32, left: left, right: right))
        let monitor = OverlayDisplay(id: "other", name: "Office", frame: frame, visible: frame, housing: nil)
        let old = Placement(display: laptop.id, horizontal: 0.25, vertical: 0.5)
        defaults.set(try JSONEncoder().encode(old), forKey: "placement")
        defaults.set(true, forKey: "menuOnly")
        var state = OverlaySettings.restored(from: defaults)
        XCTAssertEqual(state.style(on: laptop.id), .menu)
        state.toggleMenu(on: laptop.id)
        XCTAssertEqual(state.style(on: laptop.id), .pill)
        state.set(.docked, on: laptop.id)
        state.toggleMenu(on: laptop.id)
        state.toggleMenu(on: laptop.id)
        defaults.set(try JSONEncoder().encode(state), forKey: "overlaySettings")
        let restored = OverlaySettings.restored(from: defaults)
        XCTAssertEqual(restored.target(in: [monitor])?.id, monitor.id)
        XCTAssertEqual(restored.style(on: monitor.id), .menu)
        XCTAssertEqual(restored.target(in: [monitor, laptop])?.id, laptop.id)
        XCTAssertEqual(restored.style(on: laptop.id), .docked)
        XCTAssertEqual(restored.positions[laptop.id], old)
        XCTAssertNil(restored.target(in: []))
    }
}
