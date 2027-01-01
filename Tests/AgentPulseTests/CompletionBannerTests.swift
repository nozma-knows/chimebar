import XCTest
import PulseCore
@testable import AgentPulse

final class CompletionBannerTests: XCTestCase {
    @MainActor
    func testNotificationPermissionRouting() async {
        let allowed = NotificationAccess.allowed(banners: true, sounds: true)
        var state = NotificationAccess.unrequested
        var prompts = 0, redirects = 0
        func enable(_ decision: NotificationAccess) async -> NotificationAccess {
            await NotificationAccess.enable(read: { state }, request: {
                prompts += 1
                state = decision
            }, openSettings: { redirects += 1 })
        }
        let denied = await enable(.blocked)
        XCTAssertEqual(denied, .blocked)
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(redirects, 0)
        let retry = await enable(allowed)
        XCTAssertEqual(retry, .blocked)
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(redirects, 1)
        state = allowed
        let afterSettings = await enable(.blocked)
        XCTAssertEqual(afterSettings, allowed)
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(redirects, 1)
        state = .unrequested
        let approved = await enable(allowed)
        XCTAssertEqual(approved, allowed)
        XCTAssertEqual(prompts, 2)
        XCTAssertEqual(redirects, 1)
        let error = await NotificationAccess.enable(read: { .unrequested }, request: {
            throw CocoaError(.userCancelled)
        }, openSettings: { XCTFail() })
        XCTAssertEqual(error, .unavailable)
    }

    func testNotificationSettingsDestinationAndWarnings() {
        let urls = NotificationAccess.settingsURLs(bundleID: "local.agentpulse.monitor")
        XCTAssertEqual(urls.map(\.absoluteString), [
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=local.agentpulse.monitor",
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        ])
        XCTAssertEqual(NotificationAccess.settingsURLs(bundleID: nil), [urls.last!])
        XCTAssertNil(NotificationAccess.allowed(banners: true, sounds: true).warning)
        XCTAssertNotNil(NotificationAccess.allowed(banners: false, sounds: true).warning)
        XCTAssertNotNil(NotificationAccess.allowed(banners: true, sounds: false).warning)
        XCTAssertNotNil(NotificationAccess.blocked.warning)
    }

    func testDisclosureAndOpaqueNotificationTargets() throws {
        var list = Completions()
        let now = Date()
        let row = Session(.t3, "private-key", project: "Private project", name: "Private title",
                          phase: .completed, updated: now, t3Environment: UUID().uuidString)
        let item = try XCTUnwrap(list.record(row, now: now))
        XCTAssertNil(CompletionBanners.off.request(for: item))
        let request = try XCTUnwrap(CompletionBanners.discreet.request(for: item))
        XCTAssertNotNil(request.content.sound)
        XCTAssertNil(CompletionBanners.detailed.request(for: item, sound: false)?.content.sound)
        XCTAssertEqual(request.identifier, item.id)
        XCTAssertNotNil(UUID(uuidString: request.identifier))
        XCTAssertFalse(request.content.body.contains("Private"))
        XCTAssertTrue(request.content.subtitle.isEmpty)
        XCTAssertTrue(request.content.userInfo.isEmpty)
        let details = try XCTUnwrap(CompletionBanners.detailed.request(for: item))
        XCTAssertEqual(details.content.subtitle, row.name)
        XCTAssertEqual(details.content.body, "Private project · This Mac")
        XCTAssertTrue(details.content.userInfo.isEmpty)
    }
}
