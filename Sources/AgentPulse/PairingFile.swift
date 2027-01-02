import Foundation
import PulseCore

enum PairingFile {
    // Retain the original application support paths across the Chimebar rename.
    #if CHIMEBAR_DEV
    private static let directory = DevProfile.storage
    #elseif BILLING_SANDBOX
    private static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/AgentPulse Billing Sandbox")
    #else
    private static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/AgentPulse")
    #endif
    private static let file = directory.appendingPathComponent("sync.json")

    static func read() throws -> Pairing {
        try Pairing.load(Data(contentsOf: file), allowAccount: true)
    }

    static func importKey(at url: URL) throws -> Pairing {
        guard url.isFileURL, url.pathExtension.lowercased() == "agentpulse-key",
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw CocoaError(.fileReadCorruptFile) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        // A provisioned key is a few hundred bytes. Bound reads on accidental drops.
        let data = try handle.read(upToCount: 8193) ?? Data()
        guard data.count <= 8192 else { throw CocoaError(.fileReadTooLarge) }
        return try Pairing.load(data)
    }

    static func save(_ data: Data) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try data.write(to: file, options: [.atomic])
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func switchToAccount(_ config: Pairing) throws {
        if let previous = try? read(), previous.accountAccess == nil {
            let rollback = directory.appendingPathComponent("Previous.agentpulse-key")
            try JSONEncoder().encode(previous).write(to: rollback, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: rollback.path)
        }
        try save(JSONEncoder().encode(config))
    }

    static func remove() throws { try FileManager.default.removeItem(at: file) }
}
