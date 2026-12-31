import AppKit
import SwiftUI
import XCTest

@testable import AgentPulse
@testable import PulseCore

final class AddressFinderTests: XCTestCase {
    func testLiteralAliasesOnly() {
        let config = """
            # Host fake
            Host studio lab-vm *.internal !private # other
              HostName something.local
              User ignored
            Host=lab-VM
            Match exec "something"
            Include ~/.ssh/other
            Host "broken fragment"
            HOST = build-box
            Host -oProxyCommand=bad user@host a;b
            """
        XCTAssertEqual(SSHAliases.parse(config), ["build-box", "lab-VM", "studio"])
    }

    func testLocalAddressesAreOnlySuggestions() throws {
        let hint = try XCTUnwrap(LocalAddress(user: "dev", host: "test-mac.local"))
        XCTAssertEqual(AddressKind.ssh.suggestion(hint), "dev@test-mac.local")
        XCTAssertEqual(AddressKind.screen.suggestion(hint), "test-mac.local")
        for user in ["", "abc@other", "-o", "a b", "bad;echo"] {
            XCTAssertNil(LocalAddress(user: user, host: "lab.local"))
        }
        for host in ["bad.host.local", "example.com", "-flag.local", "a:b.local", "host.local/"] {
            XCTAssertNil(LocalAddress(user: "dev", host: host))
        }
        let legacy = Data(#"{"links":[],"shared":[],"bindings":{},"ssh":{},"screens":{}}"#.utf8)
        let settings = try JSONDecoder().decode(SavedConnections.self, from: legacy)
        XCTAssertNil(settings.shareAddress)
        XCTAssertTrue(settings.ssh.isEmpty && settings.screens.isEmpty)
    }

    func testBonjourHostAndPortFiltering() {
        XCTAssertEqual(AddressKind.ssh.nearbyHost("mac.local.", port: 22, excluding: nil), "mac.local")
        XCTAssertEqual(AddressKind.screen.nearbyHost("mac.local.", port: 5900, excluding: nil), "mac.local")
        XCTAssertNil(AddressKind.ssh.nearbyHost("mac.local.", port: 2222, excluding: nil))
        XCTAssertNil(AddressKind.screen.nearbyHost("mac.local.", port: 5900, excluding: "MAC.LOCAL"))
        XCTAssertNil(AddressKind.ssh.nearbyHost("bad.host.", port: 22, excluding: nil))
    }

    @MainActor
    func testFinderFitsWithoutStartingNearbySearch() throws {
        _ = NSApplication.shared
        let suggestion = try XCTUnwrap(LocalAddress(user: "dev", host: "test-mac.local"))
        for kind in [AddressKind.ssh, .screen] {
            let view = NSHostingView(
                rootView: AddressFinder(
                    kind: kind, machine: "Test Mac",
                    address: suggestion
                ) { _ in XCTFail("Selection should be explicit") })
            XCTAssertEqual(view.fittingSize.width, 360, accuracy: 1)
            XCTAssertGreaterThan(view.fittingSize.height, 130)
        }
    }
}
