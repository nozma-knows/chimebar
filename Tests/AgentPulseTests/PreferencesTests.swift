import AppKit
import SwiftUI
import ServiceManagement
import XCTest
import PulseCore
@testable import AgentPulse

final class PreferencesTests: XCTestCase {
    @MainActor
    func testMenuMarkKeepsBothChimesDistinctAtMenuSize() throws {
        let image = AgentMark.menuImage()
        XCTAssertTrue(image.isTemplate)
        XCTAssertEqual(image.size, NSSize(width: 18, height: 16))
        let path = AgentMark().path(in: NSRect(origin: .zero, size: image.size))
        for x in [3, 9, 15] {
            XCTAssertTrue(path.contains(.init(x: CGFloat(x), y: 8)))
        }
        for x in [6, 12] {
            XCTAssertFalse(path.contains(.init(x: CGFloat(x), y: 8)))
        }
        XCTAssertTrue(path.contains(.init(x: 9, y: 2)))
        XCTAssertFalse(path.contains(.init(x: 9, y: 4.5)))
        XCTAssertTrue(path.contains(.init(x: 15, y: 4.5)))
        XCTAssertEqual(image.accessibilityDescription, "Chimebar")
        if let directory = ProcessInfo.processInfo.environment["AGENTPULSE_SETUP_SNAPSHOTS"] {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
            let file = URL(fileURLWithPath: directory).appendingPathComponent("menu-mark.png")
            try bitmap.representation(using: .png, properties: [:])?.write(to: file)
        }
    }

    func testDashboardDistinguishesDirectOpenFromSetupAndExternalActions() throws {
        let url = try XCTUnwrap(URL(string: "codex://threads/example"))
        XCTAssertTrue(SessionAction.thread.isDirect)
        XCTAssertTrue(SessionAction.codexDesktop(url).isDirect)
        for action in [SessionAction.browser, .linkClaude, .claudePicker, .configureSSH, .terminal, .options] {
            XCTAssertFalse(action.isDirect)
        }
    }

    func testPriceAndCheckoutAgree() {
        XCTAssertEqual(ProInterval.annual.action, .year)
        XCTAssertEqual(ProInterval.annual.equivalent, "$3.33")
        XCTAssertEqual(ProInterval.annual.disclosure, "$39.99 USD billed yearly")
        XCTAssertEqual(ProInterval.annual.subscribe, "Subscribe for $39.99 a year")
        XCTAssertEqual(ProInterval.monthly.action, .month)
        XCTAssertEqual(ProInterval.monthly.equivalent, "$4.99")
        XCTAssertEqual(ProInterval.monthly.disclosure, "$4.99 USD billed monthly")
        XCTAssertEqual(ProInterval.monthly.subscribe, "Subscribe for $4.99 a month")
    }

    func testFirstRunAndUpgrade() throws {
        let suite = "AgentPulse.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(FirstRun.shouldShow(in: defaults, paired: false))
        XCTAssertFalse(FirstRun.shouldShow(in: defaults, paired: true))
        defaults.set(false, forKey: "menuOnly")
        XCTAssertFalse(FirstRun.shouldShow(in: defaults, paired: false))
        defaults.removeObject(forKey: "menuOnly")
        FirstRun.dismiss(in: defaults)
        XCTAssertFalse(FirstRun.shouldShow(in: defaults, paired: false))
    }

    func testSourceHealthDistinguishesUnavailableFromIdle() {
        var snapshot = Snapshot()
        snapshot.issues[.t3] = "Server offline"
        XCTAssertEqual(SourceHealth(.t3, snapshot: snapshot, loading: true).label, "Checking…")
        XCTAssertEqual(SourceHealth(.codex, snapshot: snapshot, loading: false).label, "Ready")
        let t3 = SourceHealth(.t3, snapshot: snapshot, loading: false)
        XCTAssertEqual(t3.label, "Unavailable")
        XCTAssertTrue(t3.message.contains("Open T3 Code"))
    }

    @MainActor
    func testSystemLoginStatusAndApproval() async {
        var status = SMAppService.Status.notRegistered
        var changes: [Bool] = []
        let login = LoginItem(read: { status }, change: { requested in
            changes.append(requested)
            status = requested ? .requiresApproval : .notRegistered
        })
        XCTAssertTrue(changes.isEmpty)
        login.set(true)
        XCTAssertEqual(login.status, .requiresApproval)
        XCTAssertTrue(login.registered)
        status = .enabled
        login.refresh()
        XCTAssertEqual(login.status, .enabled)
        login.set(true)
        login.set(false)
        XCTAssertFalse(login.registered)
        XCTAssertEqual(changes, [true, false])
        let failed = LoginItem(read: { .notRegistered }, change: { _ in throw CocoaError(.fileReadUnknown) })
        failed.set(true)
        XCTAssertNotNil(failed.error)
        XCTAssertFalse(failed.registered)
    }

    @MainActor
    func testBillingSummaryFitsPlanPane() throws {
        _ = NSApplication.shared
        let invoice = #"{"created":1798668000,"cents":499,"paid":true,"url":"https://invoice.stripe.com/i/test"}"#
        for ending in [false, true] {
            let plan = try JSONDecoder().decode(AccountPlan.self, from: Data("""
                {"state":"pro","sandbox":true,"portal":true,"ending":\(ending),"until":1801418400000,"interval":"month"}
                """.utf8))
            let data = Data("""
                {"card":{"brand":"visa","last4":"1234","subscriptionDefault":true},
                 "invoices":[\(ending ? invoice + "," + invoice : invoice)]}
                """.utf8)
            let details = try JSONDecoder().decode(BillingDetails.self, from: data)
            let summary = BillingSummary(plan: plan, details: details, failed: false, busy: false,
                                         refresh: { XCTFail() }, perform: { _ in XCTFail() })
            let view = NSHostingView(rootView: summary.padding(22).frame(width: 584).background(.background))
            view.appearance = NSAppearance(named: ending ? .darkAqua : .aqua)
            let size = view.fittingSize
            XCTAssertEqual(size.width, 584)
            XCTAssertLessThanOrEqual(size.height, 370)
            view.setFrameSize(size)
            view.layoutSubtreeIfNeeded()
            try capture(view, name: ending ? "Billing-ending" : "Billing-active")
        }
    }

    @MainActor
    func testGuideAndSettingsRoutes() async throws {
        _ = NSApplication.shared
        let model = Controller()
        model.snapshot = Snapshot()
        model.snapshot.issues = [.t3: "Server offline", .claude: "Session list unavailable", .codex: "Turn metadata unavailable"]
        model.loading = false
        let login = LoginItem(read: { .requiresApproval }, change: { _ in XCTFail("Unexpected login change") })
        let setup = PreferencesWindow(controller: model, page: .guide(.welcome), login: login)
        var finished = false
        setup.onClose = { guide, open in finished = guide && open }
        setup.window.appearance = NSAppearance(named: .aqua)
        setup.window.orderFrontRegardless()
        for step in GuideStep.allCases {
            XCTAssertEqual(setup.page, .guide(step))
            try await check(setup, name: "step-\(step.rawValue)")
            if ProcessInfo.processInfo.environment["AGENTPULSE_SETUP_SNAPSHOTS"] != nil {
                setup.window.appearance = NSAppearance(named: .darkAqua)
                try await check(setup, name: "step-\(step.rawValue)-dark")
                setup.window.appearance = NSAppearance(named: .aqua)
            }
            if step == .sources {
                setup.move(-1)
                XCTAssertEqual(setup.page, .guide(.welcome))
                setup.move(1)
            }
            setup.move(1)
        }
        XCTAssertTrue(finished)
        XCTAssertNil(setup.window.contentView)

        // The guide exercises recovery. Check the healthy source list in Settings as well.
        model.snapshot.issues = [:]
        let settings = PreferencesWindow(controller: model, page: .settings(.general), login: login)
        var closed = false
        settings.onClose = { guide, open in closed = !guide && !open }
        settings.window.appearance = NSAppearance(named: .darkAqua)
        settings.window.orderFrontRegardless()
        for tab in SettingsTab.allCases {
            settings.select(.settings(tab))
            try await check(settings, name: tab.rawValue)
            if ProcessInfo.processInfo.environment["AGENTPULSE_SETUP_SNAPSHOTS"] != nil {
                settings.window.appearance = NSAppearance(named: .aqua)
                try await check(settings, name: tab.rawValue + "-light")
                settings.window.appearance = NSAppearance(named: .darkAqua)
            }
        }
        settings.window.appearance = NSAppearance(named: .aqua)
        for state in ["free", "trial", "expired", "payment", "pro", "owner", "beta"] {
            let data = Data("""
              {"state":"\(state)", "sandbox":\(state != "beta"), "portal":\(state == "pro" || state == "payment"),
               "until":1900000000000, "interval":"year"}
              """.utf8)
            model.plan = try JSONDecoder().decode(AccountPlan.self, from: data)
            XCTAssertEqual(model.plan?.syncPaused, ["free", "expired", "payment"].contains(state))
            try await check(settings, name: "Plan-" + state)
            if state == "free" || state == "pro" {
                settings.window.appearance = NSAppearance(named: .darkAqua)
                try await check(settings, name: "Plan-" + state + "-dark")
                settings.window.appearance = NSAppearance(named: .aqua)
            }
        }
        settings.window.close()
        XCTAssertTrue(closed)
    }

    @MainActor
    private func check(_ window: PreferencesWindow, name: String) async throws {
        try await Task.sleep(for: .milliseconds(100))
        let view = try XCTUnwrap(window.window.contentView)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.bounds.size, NSSize(width: 604, height: 490))
        try capture(view, name: name)
    }

    @MainActor
    private func capture(_ view: NSView, name: String) throws {
        if let directory = ProcessInfo.processInfo.environment["AGENTPULSE_SETUP_SNAPSHOTS"] {
            let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            let url = URL(fileURLWithPath: directory).appendingPathComponent(name + ".png")
            try image.representation(using: .png, properties: [:])?.write(to: url)
        }
    }
}
