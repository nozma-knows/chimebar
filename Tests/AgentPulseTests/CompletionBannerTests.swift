import XCTest
import PulseCore
@testable import AgentPulse

final class CompletionBannerTests: XCTestCase {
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
