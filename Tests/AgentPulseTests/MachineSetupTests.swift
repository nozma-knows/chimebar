import AppKit
import SwiftUI
import XCTest

@testable import AgentPulse
@testable import PulseCore

final class MachineSetupTests: XCTestCase {
    private let host = UUID()

    private func session(_ source: Source, key: String = UUID().uuidString, linked: Bool = false)
        -> Session
    {
        var row = Session(
            source, key, project: "Example", name: "Review changes", phase: .working,
            updated: Date(), t3Environment: linked ? UUID().uuidString : nil)
        row.deviceID = host
        row.machine = "Linux VM"
        return row
    }

    func testActionsReflectLinksAndHostConfiguration() throws {
        var saved = SavedConnections()
        let thread = session(.t3, linked: true)
        XCTAssertEqual(saved.action(for: thread), .thread)
        XCTAssertEqual(saved.action(for: thread, t3Installed: false), .browser)
        XCTAssertEqual(saved.action(for: session(.t3)), .options)
        XCTAssertEqual(saved.action(for: session(.claude)), .linkClaude)
        XCTAssertEqual(saved.action(for: session(.claude, key: "pid-12")), .claudePicker)
        XCTAssertEqual(saved.action(for: session(.claude, key: "session_example")), .browser)
        var code = session(.codex)
        XCTAssertEqual(saved.action(for: code), .configureSSH)
        try saved.configure(host, ssh: " dev@lab ", screen: "office.local")
        XCTAssertEqual(saved.ssh[host.uuidString], "dev@lab")
        XCTAssertEqual(saved.action(for: code), .terminal)
        XCTAssertEqual(saved.action(for: session(.codex, key: "invalid")), .options)
        code.deviceID = UUID()
        XCTAssertEqual(saved.action(for: code), .configureSSH)
        code.deviceID = nil
        XCTAssertEqual(saved.action(for: code), .terminal)
    }

    func testCodexCompletionOpensOnlyOnItsOwnMachine() throws {
        let now = Date()
        let key = UUID().uuidString
        let local = Session(.codex, key, project: "", name: "Done", phase: .completed, updated: now)
        var remote = local
        remote.deviceID = host
        remote.machine = "Other Mac"
        var inbox = Completions()
        let localItem = try XCTUnwrap(inbox.record(local, now: now))
        let remoteItem = try XCTUnwrap(inbox.record(remote, now: now))
        var saved = SavedConnections()
        let link = try XCTUnwrap(URL(string: "codex://threads/" + key.lowercased()))
        XCTAssertEqual(saved.action(for: localItem.session, codexInstalled: true), .codexDesktop(link))
        XCTAssertEqual(saved.action(for: local, codexInstalled: false), .terminal)
        XCTAssertEqual(saved.action(for: remoteItem.session, codexInstalled: true), .configureSSH)
        try saved.configure(host, ssh: "lab", screen: "")
        XCTAssertEqual(saved.action(for: remoteItem.session, codexInstalled: true), .terminal)
        let invalid = Session(.codex, key + "?prompt=abc", project: "", name: "", phase: .working, updated: now)
        XCTAssertEqual(saved.action(for: invalid, codexInstalled: true), .options)
    }

    @MainActor
    func testLocalCodexMenuMatchesRegisteredHandler() throws {
        _ = NSApplication.shared
        let controller = Controller()
        let key = UUID().uuidString
        let row = Session(.codex, key, project: "", name: "Example", phase: .completed, updated: Date())
        let url = try XCTUnwrap(URL(string: "codex://threads/" + key.lowercased()))
        let names = controller.threadMenu(row).items.map(\.title)
        XCTAssertFalse(names.contains("Open in Browser"))
        if let handler = NSWorkspace.shared.urlForApplication(toOpen: url),
           Bundle(url: handler)?.bundleIdentifier == "com.openai.codex" {
            XCTAssertEqual(controller.action(for: row), .codexDesktop(url))
            XCTAssertTrue(names.contains("Open in Codex"))
            XCTAssertTrue(names.contains("Copy Thread Link"))
            XCTAssertTrue(names.contains("Continue in Terminal…"))
        } else {
            XCTAssertEqual(controller.action(for: row), .terminal)
            XCTAssertFalse(names.contains("Open in Codex"))
        }
        let other = controller.threadMenu(session(.codex, key: key)).items.map(\.title)
        XCTAssertFalse(other.contains("Open in Codex"))
        XCTAssertFalse(other.contains("Copy Thread Link"))
    }

    func testOptionalSetupAndAtomicEditsPreserveLegacySettings() throws {
        let old = """
            {"links":[],"bindings":{},"shared":[],"ssh":{"\(host.uuidString)":"existing"},"screens":{}}
            """
        var saved = try JSONDecoder().decode(SavedConnections.self, from: Data(old.utf8))
        XCTAssertTrue(saved.reviewed(host))
        XCTAssertThrowsError(try saved.configure(host, ssh: "new", screen: "bad/name"))
        XCTAssertThrowsError(try saved.configure(host, ssh: "--options", screen: "lab"))
        XCTAssertEqual(saved.ssh[host.uuidString], "existing")
        XCTAssertTrue(saved.screens.isEmpty)
        try saved.configure(host, ssh: "", screen: "")
        XCTAssertTrue(saved.ssh.isEmpty)
        let restored = try JSONDecoder().decode(
            SavedConnections.self, from: JSONEncoder().encode(saved))
        XCTAssertTrue(restored.reviewed(host))
        XCTAssertFalse(restored.reviewed(UUID()))
    }

    @MainActor
    func testNewHostsAndLiveLinkSummary() throws {
        let model = Connections()
        let other = UUID()
        let rows = [session(.t3, linked: true), session(.t3), session(.claude, key: "session_example")]
        model.updateHosts([host: "Linux VM"], rows: rows)
        XCTAssertEqual(model.preferredHost, host)
        let counts = try XCTUnwrap(model.routes[host])
        XCTAssertEqual(counts.t3, 2)
        XCTAssertEqual(counts.t3Links, 1)
        XCTAssertEqual(counts.claudeLinks, 1)
        model.updateHosts([host: "Linux VM", other: "Linux VM"], rows: [])
        XCTAssertEqual(model.unreviewed.count, 2)
        XCTAssertTrue(model.routes.isEmpty)
        model.updateHosts([:], rows: [])
        XCTAssertNil(model.preferredHost)
    }

    @MainActor
    func testDashboardOffersSetupAndBrowserAlternatives() throws {
        _ = NSApplication.shared
        let controller = Controller()
        let thread = session(.t3, linked: true)
        let names = controller.threadMenu(thread).items.map(\.title)
        XCTAssertTrue(names.contains("Set Up Machine…"))
        XCTAssertTrue(names.contains("Open in Browser"))
        XCTAssertFalse(names.contains(where: { $0.contains("Screen Sharing") }))
        controller.snapshot.rows = [thread, session(.codex), session(.claude)]
        controller.loading = false
        let panel = NSWindow(
            contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let view = NSHostingView(rootView: Dashboard(model: controller).background(Color(white: 0.13)))
        panel.contentView = view
        panel.setContentSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.frame.width, 392)
        XCTAssertGreaterThan(view.frame.height, 200)
        if let path = ProcessInfo.processInfo.environment["AGENTPULSE_CAPTURE_DASHBOARD"],
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        {
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }

    @MainActor
    func testSetupWindowReceivesHostAfterOpening() async throws {
        _ = NSApplication.shared
        let controller = Controller()
        let model = controller.connections
        let settings = PreferencesWindow(controller: controller, page: .settings(.machines))
        settings.openConnections(ConnectionRoute(machines: true))
        settings.window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(150))
        let panel = settings.window
        XCTAssertTrue(settings.route.machines)
        defer { panel.close() }
        model.updateHosts([host: "Linux VM"], rows: [session(.t3, linked: true), session(.claude)])
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(panel.contentLayoutRect.width, 728, accuracy: 2)
        XCTAssertNil(panel.attachedSheet)
        XCTAssertEqual(model.unreviewed, [host])
        if let path = ProcessInfo.processInfo.environment["AGENTPULSE_CAPTURE_SETUP"],
            let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        {
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }
}
