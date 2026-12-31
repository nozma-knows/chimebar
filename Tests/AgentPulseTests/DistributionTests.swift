import XCTest
import PulseCore
@testable import AgentPulse

final class DistributionTests: XCTestCase {
    func testOnlyConfiguredSignedFeedStarts() {
        let valid: [String: Any] = [
            "SUFeedURL": "https://updates.example.org/mac/appcast.xml",
            "SUPublicEDKey": Data(repeating: 1, count: 32).base64EncodedString(),
            "SURequireSignedFeed": true
        ]
        XCTAssertTrue(Distribution.hasSignedFeed(valid))
        for key in valid.keys {
            var missing = valid
            missing.removeValue(forKey: key)
            XCTAssertFalse(Distribution.hasSignedFeed(missing))
        }
        for invalid in ["http://example.org/appcast.xml", "file:///appcast.xml", "https://example.org/download",
                        "https://user@example.org/appcast.xml", "https://example.org/appcast.xml?key=test"] {
            var changed = valid
            changed["SUFeedURL"] = invalid
            XCTAssertFalse(Distribution.hasSignedFeed(changed))
        }
        var changed = valid
        changed["SUPublicEDKey"] = "invalid"
        XCTAssertFalse(Distribution.hasSignedFeed(changed))
    }

    func testDiskImageAndTranslocatedAppsPromptForInstall() {
        XCTAssertTrue(Distribution.needsInstall(path: "/Volumes/AgentPulse/AgentPulse.app", readOnly: true))
        XCTAssertTrue(Distribution.needsInstall(path: "/tmp/AppTranslocation/id/d/AgentPulse.app", readOnly: false))
        XCTAssertFalse(Distribution.needsInstall(path: "/Applications/AgentPulse.app", readOnly: false))
        XCTAssertFalse(Distribution.needsInstall(path: "/Volumes/External/AgentPulse.app", readOnly: false))
    }

    func testSetupAdaptsToFirstSession() {
        var snapshot = Snapshot()
        XCTAssertEqual(SetupStatus(snapshot: snapshot, loading: true), .checking)
        for source in Source.allCases { snapshot.issues[source] = "Offline" }
        XCTAssertEqual(SetupStatus(snapshot: snapshot, loading: false), .missing)
        snapshot.issues.removeValue(forKey: .codex)
        XCTAssertEqual(SetupStatus(snapshot: snapshot, loading: false), .ready(1))
        XCTAssertEqual(SetupStatus(snapshot: .examples(), loading: false), .active)
    }
}
