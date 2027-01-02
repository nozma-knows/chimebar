#if !APP_STORE
import Foundation
import CryptoKit
import PulseCore

enum WorkspaceAgent: String, CaseIterable {
    case cursor, gemini, opencode, copilot
    var source: Source {
        switch self {
        case .cursor: .cursor
        case .gemini: .gemini
        case .opencode: .opencode
        case .copilot: .copilot
        }
    }
}

enum CollectorAction: Equatable {
    case check, install, pair, background, stop, enable, disable, remove
    case agents, hook(WorkspaceAgent, connect: Bool)

    var command: String {
        switch self {
        case .check: "check"
        case .install: "install"
        case .pair: "pair"
        case .background: "background"
        case .stop: "stop"
        case .enable: "enable"
        case .disable: "disable"
        case .remove: "remove"
        case .agents: "agents"
        case .hook(let agent, let connect): (connect ? "connect-" : "disconnect-") + agent.rawValue
        }
    }

    var sendsArchive: Bool {
        switch self {
        case .install, .remove, .agents, .hook: true
        default: false
        }
    }
    var title: String {
        switch self {
        case .agents: return "Check Agents"
        case .hook(let agent, let connect): return (connect ? "Connect " : "Disconnect ") + agent.source.rawValue
        case .check: return "Check Connection"
        case .install: return "Install Collector"
        case .pair: return "Pair Workspace"
        case .background: return "Start"
        case .stop: return "Stop"
        case .enable: return "Enable Autostart"
        case .disable: return "Disable Autostart"
        case .remove: return "Remove Collector"
        }
    }
    var explanation: String {
        switch self {
        case .hook(let agent, let connect):
            let tool = agent.source.rawValue
            return connect
                ? "Add a hook to this Linux user’s \(tool) settings. It reports project names, session IDs, timing and status. Restart \(tool) to begin. You can disconnect here later."
                : "Remove Chimebar’s hook and local event records for \(tool) on this workspace. Restart the tool to apply."
        case .install:
            return "Copy the bundled collector to ~/.agentpulse/releases. If paired, start it and replace any older background process. Existing startup hooks will follow the new version."
        case .enable:
            return "Start monitoring and add reversible blocks to ~/personalize and ~/.bashrc. If Coder skips personalize, monitoring resumes when Bash reads its configuration."
        case .disable: return "Remove the startup hooks. Current monitoring will continue."
        case .remove: return "Stop monitoring, disable startup and delete this managed version. Keep the pairing, agent hooks and older manual installations. Disconnect optional agents first to remove their hooks. To revoke access, remove the device in Account & Devices."
        default: return ""
        }
    }
}

struct CollectorReport: Decodable {
    let node: String
    let managed, startup, running, foreground, connected: Bool
    let newest, active, via, summary, accountHash: String?
    let device: UUID?
    let hooks: [String: String]?
    var startupLabel: String {
        guard startup else { return "Off" }
        switch via {
        case "coder": return "On · Coder startup"
        case "bash": return "On · Bash fallback"
        case "paused": return "On · paused until restart"
        default: return "On · awaiting restart"
        }
    }
}

struct CollectorBundle {
    struct Manifest: Decodable { let version, hash: String }
    let manifest: Manifest
    let script: String
    let archive: Data

    init(at resources: URL) throws {
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: resources.appendingPathComponent("Collector.json")))
        let archive = try Data(contentsOf: resources.appendingPathComponent("Collector.gz"))
        guard manifest.version.wholeMatch(of: #/[0-9]+\.[0-9]+\.[0-9]+/#) != nil,
              SHA256.hash(data: archive).map({ String(format: "%02x", $0) }).joined() == manifest.hash
        else { throw CocoaError(.fileReadCorruptFile) }
        self.archive = archive
        self.manifest = manifest
        script = try String(contentsOf: resources.appendingPathComponent("CollectorManager.mjs"), encoding: .utf8)
    }

    static func validTarget(_ target: String) -> Bool {
        let parts = target.components(separatedBy: "@")
        return parts.count <= 2 && parts.allSatisfy(ConnectionTarget.validHost)
    }

    func arguments(target: String, action: CollectorAction, expectedDevice: UUID?) -> [String]? {
        guard Self.validTarget(target) else { return nil }
        func quote(_ value: String) -> String {
            "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let host = String(target.split(separator: "@").last!)
        let name = (host.hasSuffix(".coder") ? String(host.dropLast(6)) : host)
        let args = [action.command, manifest.version, manifest.hash, String(name.prefix(48)),
                    expectedDevice?.uuidString.lowercased() ?? "unpaired"]
        let start = "command -v node >/dev/null || { echo 'AP7 error node'; exit 1; }; "
            + "exec node --input-type=module -e " + quote(script) + " " + args.map(quote).joined(separator: " ")
        // Only SSH interprets the destination. The remote command uses quoted,
        // validated values. Neither credentials nor the one-time code go in argv.
        // Coder's managed proxy config has its own host identity policy. Inherit
        // that policy for Coder aliases without weakening SSH's defaults ourselves.
        let coder = host.hasSuffix(".coder") || host.hasPrefix("coder.")
        let trust = coder ? [] : ["-oStrictHostKeyChecking=yes"]
        return trust + ["-T", "-oBatchMode=yes", "-oForwardAgent=no",
                "-oClearAllForwardings=yes", "-oForwardX11=no", "-oConnectTimeout=12",
                "-oServerAliveInterval=10", "-oServerAliveCountMax=2", "--", target, "bash -ic " + quote(start)]
    }
}

enum CollectorEvent {
    case challenge(String), approval(String, String), report(CollectorReport), warning, failure(String)

    static func parse(_ line: String) -> Self? {
        let fields = line.split(separator: " ", maxSplits: 2).map(String.init)
        guard fields.count == 3, fields[0] == "AP7" else { return nil }
        let data = fields[2]
        switch fields[1] {
        case "error": return .failure(data)
        case "challenge" where data.wholeMatch(of: #/[a-zA-Z0-9_-]{43}/#) != nil: return .challenge(data)
        case "approve" where data.wholeMatch(of: #/[a-zA-Z0-9_-]{43} [A-F0-9]{4} [A-F0-9]{4}/#) != nil:
            return .approval(String(data.prefix(43)), String(data.suffix(9)))
        case "warning": return .warning
        case "report":
            guard let report = try? JSONDecoder().decode(CollectorReport.self, from: Data(data.utf8)) else { return .failure("invalid") }
            return .report(report)
        default: return nil
        }
    }
}

// Keep both the archive write and the streaming SSH read off AppKit's main thread.
// Shell banners and stderr are discarded, never logged or presented as UI text.
@MainActor
final class CollectorSSH {
    private let process = Process()
    private let executable: URL

    init(executable: URL = URL(fileURLWithPath: "/usr/bin/ssh")) {
        self.executable = executable
    }
    private let input = Pipe()
    private var timeout: Task<Void, Never>?
    var onEvent: ((CollectorEvent) -> Void)?

    func launch(_ bundle: CollectorBundle, target: String, action: CollectorAction, expectedDevice: UUID?) throws {
        guard let args = bundle.arguments(target: target, action: action, expectedDevice: expectedDevice) else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        let output = Pipe()
        process.executableURL = executable
        process.arguments = args
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
        process.environment = environment
        try process.run()
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        if action != .pair { send(action.sendsArchive ? bundle.archive : Data()) }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(action == .pair ? 780 : 60)) } catch { return }
            self?.finish(.failure("timeout"))
        }
        let stream = output.fileHandleForReading
        Task { [weak self, process] in
            var result: CollectorEvent?
            do {
                var count = 0
                for try await line in stream.bytes.lines {
                    count += line.utf8.count + 1
                    guard count <= 65536 else { self?.finish(.failure("invalid")); return }
                    guard let event = CollectorEvent.parse(line) else { continue }
                    switch event {
                    case .failure, .report: result = event
                    case .challenge, .approval:
                        if action == .pair { self?.onEvent?(event) }
                    case .warning: self?.onEvent?(event)
                    }
                }
            } catch { self?.finish(.failure("ssh")); return }
            let code = await Task.detached { process.waitUntilExit(); return process.terminationStatus }.value
            if case .failure(let code) = result { self?.finish(.failure(code)) }
            else if code == 0, let result { self?.finish(result) }
            else { self?.finish(.failure(code == 255 ? "ssh" : "invalid")) }
        }
    }

    func send(_ data: Data) {
        let writer = input.fileHandleForWriting
        DispatchQueue.global(qos: .utility).async {
            if !data.isEmpty { try? writer.write(contentsOf: data) }
            try? writer.close()
        }
    }

    private func finish(_ event: CollectorEvent) {
        let handler = onEvent
        cancel()
        handler?(event)
    }

    func cancel() {
        timeout?.cancel()
        onEvent = nil
        if process.isRunning { process.terminate() }
        try? input.fileHandleForWriting.close()
    }
}

#endif
