import Foundation
import CryptoKit

// This directory may be supplied via a security-scoped folder grant. Treat
// every record as untrusted and derive the display name locally.
struct HookEvent: Decodable {
    static let folder = ".local/share/chimebar/events"
    let version: Int
    let source: Source
    let key, project: String
    let started, updated: Double
    let phase: Phase

    static func file(_ source: Source, _ key: String) -> String {
        SHA256.hash(data: Data((source.rawValue + "/" + key).utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    static func read(_ directory: URL, now: Date) -> [Session] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { return [] }
        let decoder = JSONDecoder()
        return files.lazy.filter { $0.pathExtension == "json" && $0.lastPathComponent.utf8.count == 69 }
            .prefix(1024).compactMap { url -> Session? in
                guard let info = try? url.resourceValues(forKeys: keys), info.isRegularFile == true,
                      info.isSymbolicLink == false, let size = info.fileSize, size <= 2048,
                      let data = try? Data(contentsOf: url), data.count <= 2048,
                      let r = try? decoder.decode(Self.self, from: data), r.version == 1, r.source.isIntegration,
                      r.key.wholeMatch(of: #/[a-zA-Z0-9._:-]{1,160}/#) != nil,
                      r.project.count <= 68, !r.project.contains("/"), !r.project.contains(where: \.isNewline),
                      url.lastPathComponent == file(r.source, r.key), r.started >= 0, r.started <= r.updated,
                      [.working, .input, .completed, .failed, .interrupted].contains(r.phase) else { return nil }
                let age = now.timeIntervalSince1970 - r.updated
                guard age >= -60, age <= (r.phase.ongoing ? 21600 : Activity.recent) else { return nil }
                return Session(r.source, r.key, run: String(r.started), project: r.project,
                               name: r.source.rawValue + " · " + r.key.suffix(8), phase: r.phase,
                               started: Date(timeIntervalSince1970: r.started), updated: Date(timeIntervalSince1970: r.updated))
            }
    }
}

#if !APP_STORE
public enum IntegrationSetup {
    private static let keys: [Source: String] = [.cursor: "cursor", .gemini: "gemini", .opencode: "opencode", .copilot: "copilot"]
    static var installed: Set<Source> {
        let root = Local.home.appendingPathComponent(HookEvent.folder).deletingLastPathComponent()
        return Set(keys.compactMap { source, key in
            FileManager.default.fileExists(atPath: root.appendingPathComponent(key + ".enabled").path) ? source : nil
        })
    }
    public enum State: String, Sendable { case connected, available, conflict, missing }
    public enum SetupError: Error { case node, resource, configuration }

    private static func invoke(_ arguments: [String]) throws -> Data {
        guard let script = Bundle.main.url(forResource: "hooks", withExtension: "mjs") else { throw SetupError.resource }
        guard let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node", Local.home.path + "/.local/bin/node"]
            .first(where: FileManager.default.isExecutableFile(atPath:)) else { throw SetupError.node }
        return try Local.command(URL(fileURLWithPath: node), [script.path] + arguments)
    }

    public static func inspect() throws -> [Source: State] {
        let result = try JSONDecoder().decode([String: String].self, from: invoke(["status"]))
        return keys.mapValues { State(rawValue: result[$0] ?? "") ?? .conflict }
    }

    public static func set(_ source: Source, connected: Bool) throws {
        guard let key = keys[source] else { throw SetupError.configuration }
        _ = try invoke([connected ? "install" : "remove", key])
    }
}
#endif
