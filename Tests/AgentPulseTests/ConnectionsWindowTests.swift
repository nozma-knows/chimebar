import AppKit
import PulseCore
import XCTest

@testable import AgentPulse

final class ConnectionsWindowTests: XCTestCase {
    func testChatDraftValidatesBothInputsAndTheSessionProvider() {
        let address = "https://chatgpt.com/c/" + UUID().uuidString
        func draft(_ url: String, _ title: String = " Design ", bind: Bool = false) -> ChatDraft {
            ChatDraft(address: url, title: title, claudeOnly: bind)
        }
        XCTAssertEqual(draft(address).conversation?.title, "Design")
        XCTAssertEqual(draft(address, "").provider, .chatGPT)
        XCTAssertNil(draft(address, "   ").conversation)
        XCTAssertNil(draft(address, String(repeating: "é", count: 49)).conversation)
        XCTAssertNil(draft(address, bind: true).provider)
        XCTAssertNil(draft("https://chatgpt.com/share/" + UUID().uuidString).provider)
        XCTAssertNil(draft(address + "?source=share").provider)
        let claude = draft("https://claude.ai/code/session_example", bind: true)
        XCTAssertEqual(claude.conversation?.provider, .claude)
    }

    @MainActor
    func testKeyboardEntryAndSaveInIsolatedConnections() async throws {
        _ = NSApplication.shared
        let controller = Controller()
        let scope = UUID().uuidString
        controller.connections.load(scope)
        let settings = PreferencesWindow(controller: controller, page: .settings(.connections))
        let window = settings.window
        defer {
            window.close()
            UserDefaults.standard.removeObject(forKey: "connections." + scope)
        }
        window.appearance = NSAppearance(named: .aqua)
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(200))
        func fields(_ view: NSView) -> [NSTextField] {
            if let field = view as? NSTextField, field.isEditable { return [field] }
            return view.subviews.flatMap(fields)
        }
        let view = try XCTUnwrap(window.contentView)
        let inputs = fields(view)
        XCTAssertEqual(inputs.count, 2)
        let url = try XCTUnwrap(inputs.first)
        let name = try XCTUnwrap(inputs.last)
        let address = "https://chatgpt.com/c/" + UUID().uuidString
        XCTAssertTrue(window.makeFirstResponder(url))
        let editor = try XCTUnwrap(url.currentEditor() as? NSTextView)
        editor.insertText(address, replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(100))
        editor.insertNewline(nil)
        try await Task.sleep(for: .milliseconds(150))
        let next = try XCTUnwrap(name.currentEditor() as? NSTextView)
        next.insertText("Dashboard redesign", replacementRange: next.selectedRange())
        try await Task.sleep(for: .milliseconds(100))
        if let path = ProcessInfo.processInfo.environment["AGENTPULSE_SETUP_SNAPSHOTS"],
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + "/Chat-entry.png"))
        }
        next.insertNewline(nil)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(controller.connections.saved.links.first?.title, "Dashboard redesign")
        XCTAssertEqual(controller.connections.saved.links.first?.url?.absoluteString, address)
        XCTAssertTrue(controller.connections.outgoing.isEmpty)
        XCTAssertEqual(url.stringValue, "")
        XCTAssertEqual(name.stringValue, "")
    }

    func testLocalLinksArePrivateUntilShared() throws {
        let row = Session(.claude, "123", project: "", name: "Example", phase: .working, updated: Date())
        let link = try XCTUnwrap(Conversation(address: "https://claude.ai/code/session_example", title: "Test"))
        var saved = SavedConnections()
        saved.links = [link]
        saved.bindings[row.id] = link.id
        var snapshot = Snapshot()
        snapshot.rows = [row]
        XCTAssertEqual(saved.applying(to: snapshot).rows.first?.link, link.url)
        XCTAssertNil(saved.applying(to: snapshot, sharing: true).rows.first?.link)
        saved.shared.insert(link.id)
        XCTAssertEqual(saved.applying(to: snapshot, sharing: true).rows.first?.link, link.url)
        saved.remove(link)
        XCTAssertTrue(saved.bindings.isEmpty && saved.shared.isEmpty && saved.links.isEmpty)
    }

    @MainActor
    func testConnectionsWindowCanOpenWithoutConnecting() async throws {
        _ = NSApplication.shared
        let controller = Controller()
        let settings = PreferencesWindow(controller: controller, page: .settings(.general))
        settings.window.orderFrontRegardless()
        defer { settings.window.close() }
        let row = Session(.codex, UUID().uuidString, project: "", name: "Example", phase: .working, updated: Date())
        for selection in [nil, row] {
            settings.openConnections(ConnectionRoute(row: selection))
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(settings.page, .settings(.connections))
            XCTAssertEqual(settings.route.row, selection)
            XCTAssertEqual(settings.window.contentLayoutRect.width, 728, accuracy: 2)
            XCTAssertNil(settings.window.attachedSheet)
        }
        settings.editingMachine = true
        settings.select(.settings(.machines))
        XCTAssertEqual(settings.page, .settings(.connections))
        settings.editingMachine = false
        settings.select(.settings(.machines))
        XCTAssertNil(settings.route.row)
    }
}
