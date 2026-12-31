import XCTest

@testable import PulseCore

final class ConnectionsTests: XCTestCase {
    func testOnlyPrivateConversationRoutesAndIDs() throws {
        let uuid = UUID().uuidString.lowercased()
        let chat = "https://chatgpt.com/c/" + uuid
        let claude = "https://claude.ai/code/session_123test"
        for address in [chat, claude, "https://claude.ai/code/cse_123456"] {
            XCTAssertEqual(Conversation(address: address, title: "Test")?.url?.absoluteString, address)
        }
        for address in [
            "https://chatgpt.com/share/" + uuid, "https://evil.example/c/" + uuid,
            "https://other@chatgpt.com/c/" + uuid, chat + "?action=example",
            chat + "#invalid", claude + "%2F", "https://claude.ai/code/abcdef",
            "https://claude.ai/code/session_/other",
        ] {
            XCTAssertNil(Conversation(address: address, title: "Example"))
        }
        XCTAssertNil(Conversation(address: chat, title: " "))
        XCTAssertNil(Conversation(address: chat, title: "A\nB"))
        let data = Data(#"{"title":"Test","provider":"Claude Code","key":"session_foo/other"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(Conversation.self, from: data).url)
    }

    func testCommandsUseOnlyCanonicalThreadIDsAndTrustedAliases() {
        let id = UUID().uuidString
        XCTAssertEqual(
            ConnectionTarget.codexCommand(thread: id, ssh: "dev@my-vm.local", daemon: true),
            "/usr/bin/ssh -t dev@my-vm.local codex --remote unix:// resume " + id.lowercased())
        XCTAssertEqual(
            ConnectionTarget.codexCommand(thread: id, ssh: nil, daemon: false),
            "codex resume " + id.lowercased())
        XCTAssertNil(ConnectionTarget.codexCommand(thread: "fake", ssh: nil, daemon: true))
        for host in [
            "--option", "-i", "my host", "machine:2222", "x;y", "a@b@c", "bad/name", "a\nb", "a\\b", "a%20b", "",
        ] {
            XCTAssertNil(ConnectionTarget.codexCommand(thread: id, ssh: host, daemon: true))
            XCTAssertNil(ConnectionTarget.screen(host))
        }
        XCTAssertEqual(ConnectionTarget.screen("office.local")?.absoluteString, "vnc://office.local")
        XCTAssertNil(ConnectionTarget.screen("dev@office.local"))
    }

    func testEncryptedShortcutsAndClaudeRouteAreIndependentOfCounts() throws {
        let now = Date()
        let link = try XCTUnwrap(Conversation(address: "https://claude.ai/code/session_fixture", title: "Example"))
        let row = Session(
            .claude, "uuid", project: "Example", name: "Task", phase: .input, updated: now,
            claudeRemote: link.key)
        let record = DeviceUpdate(
            version: 1, device: UUID(), name: "Server", time: now, rows: [WireRow(row)], bookmarks: [link])
        let key = Data(repeating: 1, count: 32)
        let sealed = try record.seal(key)
        let packet = try DeviceUpdate.open(sealed, key: key)
        XCTAssertEqual(packet.bookmarks, [link])
        var peers = Peers()
        XCTAssertTrue(peers.accept(packet, local: UUID(), now: now))
        let snapshot = peers.merge(Snapshot(), now: now)
        XCTAssertEqual(snapshot.rows.count, 1)
        XCTAssertEqual(snapshot.input, 1)
        XCTAssertEqual(snapshot.running, 0)
        XCTAssertEqual(snapshot.rows.first?.link, link.url)
        XCTAssertNil(
            Session(.codex, "id", project: "", name: "", phase: .working, updated: now, claudeRemote: link.key).link)
    }
}
