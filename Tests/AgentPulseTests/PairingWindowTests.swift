import AppKit
import XCTest
import PulseCore
@testable import AgentPulse

final class PairingWindowTests: XCTestCase {
    private let fixture = Data("""
        {"endpoint":"wss://agentpulse-test.example.workers.dev/v1/sync","token":"\(String(repeating: "x", count: 43))","key":"\(Data(repeating: 42, count: 32).base64EncodedString())"}
        """.utf8)

    @MainActor
    func testReviewAndConfirmWithoutOpeningPicker() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("AgentPulse.agentpulse-key")
        let saved = dir.appendingPathComponent("sync.json")
        var result: Pairing?
        let setup = PairingWindow(save: { try $0.write(to: saved) }) { result = $0 }
        setup.window.orderFrontRegardless()
        defer { if setup.window.isVisible { setup.cancel() } }
        XCTAssertNil(setup.window.attachedSheet)
        XCTAssertTrue(setup.window.isVisible)
        XCTAssertEqual(setup.window.contentLayoutRect.width, 424, accuracy: 1)
        XCTAssertGreaterThan(setup.window.contentLayoutRect.height, 200)
        try Data(repeating: 65, count: 8193).write(to: url)
        setup.load(url)
        try await waitFor { setup.error != nil }
        try fixture.write(to: dir.appendingPathComponent("wrong.txt"))
        XCTAssertThrowsError(try PairingFile.importKey(at: dir.appendingPathComponent("wrong.txt")))
        try fixture.write(to: url)
        setup.load(url)
        try await waitFor { if case .review = setup.step { return true }; return false }
        XCTAssertNil(setup.error)
        XCTAssertNil(result)
        XCTAssertNil(setup.window.attachedSheet)
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.path))
        try await Task.sleep(for: .milliseconds(180))
        if let view = setup.window.contentView {
            XCTAssertGreaterThanOrEqual(view.bounds.height + 1, view.fittingSize.height)
            XCTAssertEqual(view.bounds.width, 424, accuracy: 1)
        }
        setup.confirm()
        try await waitFor { result != nil }
        XCTAssertEqual(try Pairing.load(Data(contentsOf: saved)).endpoint.host, "agentpulse-test.example.workers.dev")
        XCTAssertFalse(setup.window.isVisible)
    }

    @MainActor
    func testOptionalPicker() async throws {
        _ = NSApplication.shared
        let setup = PairingWindow(save: { _ in XCTFail() }) { _ in }
        setup.window.orderFrontRegardless()
        defer { setup.cancel() }
        setup.chooseFile()
        try await waitFor { setup.window.attachedSheet != nil }
        try await Task.sleep(for: .milliseconds(400))
        let picker = try XCTUnwrap(setup.window.attachedSheet as? NSOpenPanel)
        picker.cancel(nil)
        try await waitFor { setup.window.attachedSheet == nil }
        XCTAssertNil(setup.error)
    }

    @MainActor
    func testCancelDuringImport() async throws {
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".agentpulse-key")
        defer { try? FileManager.default.removeItem(at: url) }
        try fixture.write(to: url)
        var closed = false
        let setup = PairingWindow(save: { _ in XCTFail("Unexpected save") }) {
            XCTAssertNil($0)
            closed = true
        }
        setup.window.orderFrontRegardless()
        setup.load(url)
        setup.cancel()
        try await waitFor { closed }
        await Task.yield()
        if case .review = setup.step { XCTFail("Review shown after cancellation") }
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out waiting for pairing window")
    }
}
