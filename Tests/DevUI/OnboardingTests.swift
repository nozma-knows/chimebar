import AppKit
import XCTest

@MainActor
final class OnboardingTests: XCTestCase {
    private var qaURL: URL {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent(".build/dev-ui/Chimebar QA.app")
        XCTAssertEqual(Bundle(url: url)?.bundleIdentifier, "local.chimebar.dev.qa")
        return url
    }

    func testDockedPreview() throws {
        continueAfterFailure = false
        guard let screen = NSScreen.screens.first, screen.safeAreaInsets.top == 0, screen.frame.width >= 1136
        else { throw XCTSkip("Requires a flat main display with room for Docked") }
        let app = XCUIApplication(url: qaURL)
        app.launchArguments = ["--dev-reset", "--preview-docked"]
        app.launch()
        defer { app.terminate() }
        let activity = app.buttons["docked.activity"]
        XCTAssertTrue(activity.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["notch.activity"].exists)
        XCTAssertLessThan(activity.frame.width, 200)
        XCTAssertEqual(activity.frame.minY, 0, accuracy: 1)
        XCTAssertEqual(activity.frame.midX, screen.frame.midX, accuracy: 1)
        let outside = activity.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 320, dy: 150))
        outside.hover()
        XCUIElement.perform(withKeyModifiers: .option) {
            activity.hover()
        }
        XCTAssertTrue(activity.waitForNonExistence(timeout: 3))
        XCTAssertTrue(activity.waitForExistence(timeout: 13))
        outside.hover()
        XCTAssertEqual(activity.frame.minY, 0, accuracy: 1)
        activity.hover()
        XCTAssertTrue(app.buttons["Pin open"].waitForExistence(timeout: 4))
        activity.click()
        XCTAssertTrue(app.buttons["Unpin"].waitForExistence(timeout: 4))
        app.buttons["Settings"].click()
        let window = app.windows["Chimebar Settings"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        XCTAssertTrue(window.buttons["overlay.docked"].isSelected)
        XCTAssertFalse(window.buttons["overlay.automatic"].exists)
        window.buttons["overlay.menu"].click()
        XCTAssertTrue(window.buttons["overlay.menu"].isSelected)
        window.buttons["Done"].click()
        XCTAssertTrue(app.buttons["Collapse"].waitForExistence(timeout: 4))
        app.buttons["Collapse"].click()
        XCTAssertTrue(app.buttons["Collapse"].waitForNonExistence(timeout: 4))
        XCTAssertFalse(activity.exists)
    }

    func testNotchPreview() throws {
        continueAfterFailure = false
        let url = qaURL
        let app = XCUIApplication(url: url)
        app.launchArguments = ["--dev-reset", "--preview-notch"]
        app.launch()
        defer { app.terminate() }
        let activity = app.buttons["notch.activity"]
        XCTAssertTrue(activity.waitForExistence(timeout: 6))
        let wing = activity.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.5))
        wing.hover()
        XCTAssertTrue(app.buttons["Pin open"].waitForExistence(timeout: 4))
        wing.click()
        XCTAssertTrue(app.buttons["Unpin"].waitForExistence(timeout: 4))
        app.buttons["Settings"].click()
        let window = app.windows["Chimebar Settings"]
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        XCTAssertTrue(window.buttons["overlay.docked"].isSelected)
        XCTAssertFalse(window.buttons["overlay.automatic"].exists)
        window.buttons["overlay.pill"].click()
        XCTAssertTrue(window.buttons["overlay.pill"].isSelected)
        window.buttons["Done"].click()
        XCTAssertTrue(app.buttons["Collapse"].waitForExistence(timeout: 5))
        XCTAssertFalse(activity.exists)
    }

    func testFirstLaunchAndProfiles() throws {
        continueAfterFailure = false
        let url = qaURL
        let app = XCUIApplication(url: url)
        app.launchArguments = ["--dev-reset"]
        app.launch()
        defer { app.terminate() }
        let window = app.windows["Welcome to Chimebar"]
        XCTAssertTrue(window.waitForExistence(timeout: 8))
        func click(_ name: String) {
            let button = window.buttons[name]
            XCTAssertTrue(button.waitForExistence(timeout: 5), name)
            button.click()
        }
        click("Simulate an input request")
        click("Finish the example task")
        click("Mark the example as seen")
        click("dev.examples")
        XCTAssertTrue(window.staticTexts["Run integration tests"].waitForExistence(timeout: 4))
        click("dev.empty")
        click("Check My Apps")
        // On an empty Mac this test can run without a single agent installed.
        // Opt in to real local detection only on a machine with T3 configured.
        if FileManager.default.fileExists(atPath: url.deletingLastPathComponent().appendingPathComponent("test-t3").path) {
            click("dev.live")
            let t3 = window.staticTexts.matching(NSPredicate(format: "value BEGINSWITH 'Watching ' AND value CONTAINS 'local project'")).firstMatch
            XCTAssertTrue(t3.waitForExistence(timeout: 15))
            click("dev.empty")
            XCTAssertTrue(t3.waitForNonExistence(timeout: 4))
        }
        click("Set Up Later")
        XCTAssertTrue(window.staticTexts["Make Chimebar yours"].waitForExistence(timeout: 4))
        click("Open Dashboard")
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertFalse(window.waitForExistence(timeout: 2))
        app.terminate()
        app.launchArguments = ["--dev-reset"]
        app.launch()
        XCTAssertTrue(window.waitForExistence(timeout: 8))
        click("dev.examples")
        let previous = try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "local.chimebar.dev.qa").first)
        click("dev.reset")
        let confirm = app.dialogs.buttons["Reset & Restart"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        let restarted = XCUIApplication(url: url)
        XCTAssertTrue(restarted.windows["Welcome to Chimebar"].buttons["Simulate an input request"].waitForExistence(timeout: 10))
        XCTAssertTrue(previous.isTerminated)
        restarted.terminate()
    }
}
