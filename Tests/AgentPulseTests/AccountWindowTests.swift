import AppKit
import XCTest
@testable import AgentPulse

final class AccountWindowTests: XCTestCase {
    @MainActor
    func testSignInDoesNotStartUntilRequested() async {
        _ = NSApplication.shared
        for hasFile in [true, false] {
            let setup = AccountWindow(credentials: nil, replacingFile: hasFile)
            var closed = false
            setup.onClose = { closed = true }
            setup.onSwitch = { _ in XCTFail("Opening account setup must not switch sync") }
            setup.window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(100))
            if case .ready = setup.step {} else { XCTFail("Browser started without explicit choice") }
            XCTAssertNil(setup.error)
            XCTAssertEqual(setup.window.contentLayoutRect.width, 428, accuracy: 1)
            XCTAssertGreaterThan(setup.window.contentLayoutRect.height, 200)
            setup.window.close()
            XCTAssertTrue(closed)
        }
    }
}
