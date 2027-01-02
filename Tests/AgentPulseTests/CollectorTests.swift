import AppKit
import SwiftUI
import CryptoKit
import PulseCore
import XCTest
@testable import AgentPulse

final class CollectorTests: XCTestCase {
    @MainActor
    func testVMSetupScreens() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = Data("fixture".utf8)
        let digest = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        try archive.write(to: dir.appendingPathComponent("Collector.gz"))
        try Data("{\"version\":\"0.4.0\",\"hash\":\"\(digest)\"}".utf8).write(to: dir.appendingPathComponent("Collector.json"))
        try Data().write(to: dir.appendingPathComponent("CollectorManager.mjs"))
        let model = CollectorSetupModel(resources: dir)
        let controller = Controller()
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: CollectorSetup(controller: controller, model: model))
        window.contentView = view
        window.setContentSize(view.fittingSize)
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(160))
        model.aliases = ["development.coder", "staging"]
        model.host = "development.coder"
        for page in ["connect", "status", "code", "approve"] {
            if page == "status" {
                let line = #"AP7 report {"node":"22.23.3","newest":"0.4.0","active":"0.4.0","device":"c81ab59a-1d25-4927-8587-111111111111","managed":true,"startup":true,"via":"coder","running":true,"foreground":false,"connected":true,"summary":"T3 Code: 2 projects · Total sessions: 3","hooks":{"cursor":"available","gemini":"connected","opencode":"missing","copilot":"conflict"}}"#
                model.receive(try XCTUnwrap(CollectorEvent.parse(line)))
                XCTAssertEqual(model.report?.hooks?["gemini"], "connected")
                XCTAssertEqual(model.report?.startupLabel, "On · Coder startup")
            } else if page == "code" {
                model.busy = .pair
                model.receive(.challenge(String(repeating: "a", count: 43)))
                XCTAssertNotNil(model.loginURL)
            } else if page == "approve" {
                model.loginURL = nil
                model.receive(.approval(String(repeating: "b", count: 43), "0123 ABCD"))
            }
            try await Task.sleep(for: .milliseconds(100))
            view.layoutSubtreeIfNeeded()
            XCTAssertEqual(view.bounds.size, NSSize(width: 552, height: 474))
            if let path = ProcessInfo.processInfo.environment["AGENTPULSE_SETUP_SNAPSHOTS"] {
                for dark in [false, true] {
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    try await Task.sleep(for: .milliseconds(100))
                    view.layoutSubtreeIfNeeded()
                    let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                    view.cacheDisplay(in: view.bounds, to: image)
                    let name = "VM-" + page + (dark ? "-dark" : "") + ".png"
                    try image.representation(using: .png, properties: [:])?.write(to:
                        URL(fileURLWithPath: path).appendingPathComponent(name))
                }
            }
        }
        model.reset()
        XCTAssertNil(model.approval)
        XCTAssertNil(model.report)
        XCTAssertNil(model.busy)
    }

    func testTargetsAndRecords() throws {
        for host in ["devbox.coder", "me@build-host", "dev_1", "host.example"] {
            XCTAssertTrue(CollectorBundle.validTarget(host))
        }
        for host in ["", "-oProxyCommand=x", "me@-A", "@x", "user@host@more", "host\n", "x;echo", "a b", "x/../../y", "a$(cmd)"] {
            XCTAssertFalse(CollectorBundle.validTarget(host))
        }
        let machines = ["build-vm", "My Mac", "-bad", "host;bad", "nested.domain"]
        XCTAssertEqual(SSHAliases.coderAliases("Host *.coder", machines: machines), ["build-vm.coder"])
        XCTAssertEqual(SSHAliases.coderAliases("Host coder.*", machines: machines), ["coder.build-vm"])
        XCTAssertTrue(SSHAliases.coderAliases("Host *", machines: machines).isEmpty)
        XCTAssertNil(CollectorEvent.parse("AP7 challenge https://example.com"))
        XCTAssertNil(CollectorEvent.parse("AP7 approve bad"))
        XCTAssertNil(CollectorEvent.parse("shell banner"))
        guard case .failure("invalid") = CollectorEvent.parse("AP7 report {}") else { return XCTFail() }
    }

    @MainActor
    func testPasteSSHAndManageOptionalAgents() {
        XCTAssertEqual(CollectorSetupModel.destination(" ssh  dev.coder\n"), "dev.coder")
        XCTAssertEqual(CollectorSetupModel.destination(" user@host "), "user@host")
        XCTAssertNil(CollectorSetupModel.destination("ssh -L 2222 user@host"))
        XCTAssertNil(CollectorSetupModel.destination("ssh host\npwd"))
        XCTAssertEqual(Set(WorkspaceAgent.allCases.map(\.source)), Set(Source.integrations))
        XCTAssertFalse(CollectorAction.check.sendsArchive)
        XCTAssertTrue(CollectorAction.agents.sendsArchive)
        for tool in WorkspaceAgent.allCases {
            let connect = CollectorAction.hook(tool, connect: true)
            let disconnect = CollectorAction.hook(tool, connect: false)
            XCTAssertTrue(connect.sendsArchive && disconnect.sendsArchive)
            XCTAssertEqual(connect.command, "connect-" + tool.rawValue)
            XCTAssertEqual(disconnect.command, "disconnect-" + tool.rawValue)
        }
    }

    @MainActor
    func testStreamingLoginAndPrivateInput() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = Data("fixture".utf8)
        let digest = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        try archive.write(to: dir.appendingPathComponent("Collector.gz"))
        try Data("{\"version\":\"0.4.0\",\"hash\":\"\(digest)\"}".utf8).write(to: dir.appendingPathComponent("Collector.json"))
        try Data("console.log('test')".utf8).write(to: dir.appendingPathComponent("CollectorManager.mjs"))
        let bundle = try CollectorBundle(at: dir)
        let args = try XCTUnwrap(bundle.arguments(target: "dev.coder", action: .pair, expectedDevice: nil))
        XCTAssertFalse(args.contains(where: { $0.contains("StrictHostKeyChecking") }))
        let generic = try XCTUnwrap(bundle.arguments(target: "user@dev.local", action: .check, expectedDevice: nil))
        XCTAssertTrue(generic.contains("-oStrictHostKeyChecking=yes"))
        XCTAssertTrue(args.contains("-oBatchMode=yes"))
        XCTAssertNil(bundle.arguments(target: "a@host -p 123", action: .install, expectedDevice: nil))
        let stub = dir.appendingPathComponent("fixture")
        let value = String(repeating: "b", count: 43)
        let script = """
        #!/bin/bash
        echo 'login banner'
        echo 'AP7 challenge \(value)'
        IFS= read -r data
        [[ "$data" == "private-stdin" ]] || exit 1
        echo 'AP7 approve \(value) 0123 ABCD'
        echo 'AP7 report {"node":"24.0.0","managed":true,"startup":false,"running":true,"foreground":false,"connected":true}'
        """
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        let ssh = CollectorSSH(executable: stub)
        let done = expectation(description: "SSH streamed challenge, accepted code and reported status")
        var events: [String] = []
        ssh.onEvent = { event in
            switch event {
            case .challenge(let code):
                events.append(code)
                ssh.send(Data("private-stdin\n".utf8))
            case .approval(let id, let fingerprint):
                XCTAssertEqual(id, value)
                events.append(fingerprint)
            case .report(let report):
                XCTAssertTrue(report.connected)
                done.fulfill()
            default: XCTFail("Unexpected SSH event"); done.fulfill()
            }
        }
        defer { ssh.cancel() }
        try ssh.launch(bundle, target: "dev.coder", action: .pair, expectedDevice: nil)
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(events, [value, "0123 ABCD"])
        try Data().write(to: dir.appendingPathComponent("Collector.gz"))
        XCTAssertThrowsError(try CollectorBundle(at: dir))
    }
}
