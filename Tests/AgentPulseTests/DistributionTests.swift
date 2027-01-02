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
        XCTAssertTrue(Distribution.needsInstall(path: "/Volumes/Chimebar/Chimebar.app", readOnly: true))
        XCTAssertTrue(Distribution.needsInstall(path: "/tmp/AppTranslocation/id/d/Chimebar.app", readOnly: false))
        XCTAssertFalse(Distribution.needsInstall(path: "/Applications/Chimebar.app", readOnly: false))
        XCTAssertFalse(Distribution.needsInstall(path: "/Volumes/External/Chimebar.app", readOnly: false))
    }

    func testInstallationCopiesBundleAndNeverReplacesAnExistingCopy() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("Disk/Chimebar.app")
        let target = root.appendingPathComponent("Chimebar.app")
        try files.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let original = source.appendingPathComponent("binary")
        let installed = target.appendingPathComponent("binary")
        try Data([1]).write(to: original)
        try files.createSymbolicLink(atPath: source.appendingPathComponent("link").path,
                                     withDestinationPath: "binary")

        try Distribution.install(source, at: target)
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: target.appendingPathComponent("link").path),
                       "binary")
        try Data([2]).write(to: original)
        XCTAssertThrowsError(try Distribution.install(source, at: target)) { error in
            XCTAssertEqual((error as? POSIXError)?.code, .EEXIST)
        }
        XCTAssertEqual(try Data(contentsOf: installed), Data([1]))
        XCTAssertEqual(try Data(contentsOf: original), Data([2]))
    }

    func testFailedCopyLeavesNoAppAndDoesNotFollowDestinationSymlink() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let source = root.appendingPathComponent("source.app")
        let target = root.appendingPathComponent("Chimebar.app")
        XCTAssertThrowsError(try Distribution.install(source, at: target))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: root.path), [])

        try files.createDirectory(at: source, withIntermediateDirectories: false)
        try files.createSymbolicLink(atPath: target.path, withDestinationPath: "missing")
        XCTAssertThrowsError(try Distribution.install(source, at: target))
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: target.path), "missing")
        XCTAssertFalse(files.fileExists(atPath: root.appendingPathComponent("missing").path))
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
