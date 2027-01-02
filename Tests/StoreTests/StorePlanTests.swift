import AppKit
import SwiftUI
import PulseCore
import XCTest
@testable import AgentPulse

final class StorePlanTests: XCTestCase {
    func testRestoreReportsVerifiedOutcomesOnly() {
        typealias Result = StorePurchases.Verification
        XCTAssertEqual(Result.restoreMessage([]), Result.restoreMessage([.ignored]))
        XCTAssertTrue(Result.restoreMessage([.wrongAccount]).contains("original Chimebar account"))
        XCTAssertTrue(Result.restoreMessage([.unavailable]).contains("retry"))
        XCTAssertTrue(Result.restoreMessage([.inactive]).contains("no longer active"))
        XCTAssertTrue(Result.restoreMessage([.unverified]).contains("couldn’t verify"))
        XCTAssertEqual(Result.restoreMessage([.wrongAccount, .active, .inactive]), "Purchases restored. Pro is active.")
    }

    @MainActor func testSignOutDiscardsPurchaseState() {
        let controller = Controller()
        let store = controller.storePurchases
        store.busy = true
        store.message = "Checking"
        store.start(controller)
        XCTAssertNil(store.message)
        XCTAssertFalse(store.busy)
        XCTAssertTrue(SetupStatus.missing.hint.contains("folder"))
    }

    @MainActor
    func testStorePlanAndSettings() async throws {
        _ = NSApplication.shared
        let model = Controller()
        let store = model.storePurchases
        XCTAssertEqual(StorePurchases.products, ["com.chimebar.mac.pro.year", "com.chimebar.mac.pro.month"])
        // Presentation fixtures only. A purchase requires a signed-in device and a StoreKit product.
        store.offers = [.init(id: StorePurchases.products[0], displayPrice: "$39.99"),
                        .init(id: StorePurchases.products[1], displayPrice: "$4.99")]
        XCTAssertTrue(store.offers[0].annual)
        XCTAssertFalse(store.offers[1].annual)
        let settings = PreferencesWindow(controller: model, page: .settings(.plan))
        defer { settings.window.close() }
        settings.window.appearance = NSAppearance(named: .aqua)
        let content = try XCTUnwrap(settings.window.contentView)
        func capture(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(180))
            content.layoutSubtreeIfNeeded()
            XCTAssertEqual(content.bounds.size, NSSize(width: 728, height: 556))
            guard let directory = ProcessInfo.processInfo.environment["CHIMEBAR_STORE_SNAPSHOTS"] else { return }
            let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: rep)
            let file = URL(fileURLWithPath: directory).appendingPathComponent(name + ".png")
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)
        }
        for state in ["free", "owner", "expired", "pro", "beta"] {
            let data = Data("{\"state\":\"\(state)\",\"sandbox\":false,\"portal\":false}".utf8)
            model.plan = try JSONDecoder().decode(AccountPlan.self, from: data)
            XCTAssertEqual(model.plan?.showsStoreOffers, state == "free" || state == "expired")
            try await capture(state)
        }
        store.start(model)
        XCTAssertTrue(store.offers.isEmpty)
        model.loading = false
        for source in Source.builtIn { model.snapshot.issues[source] = "Choose ~/" + StoreSources.folder(source) }
        model.snapshot.unconfiguredSources = Set(Source.builtIn)
        XCTAssertTrue(model.snapshot.actionableIssues.isEmpty)
        XCTAssertEqual(SetupStatus(snapshot: model.snapshot, loading: false), .missing)
        model.snapshot.eventFolderConnected = true
        XCTAssertEqual(SetupStatus(snapshot: model.snapshot, loading: false), .ready(1))
        model.snapshot.eventFolderConnected = false
        for tab in [SettingsTab.alerts, .sources, .general, .machines] {
            settings.select(.settings(tab))
            try await capture(tab.rawValue)
        }
        settings.select(.guide(.sources))
        try await capture("Connect")
    }
}
