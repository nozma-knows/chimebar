import Foundation

// Bookmarks are separate from live activity. They have no phase and never add
// to the counters. Only a provider and an opaque ID can cross the relay.
public struct Conversation: Codable, Equatable, Identifiable, Sendable {
    public enum Provider: String, Codable, Sendable {
        case chatGPT = "ChatGPT"
        case claude = "Claude Code"
    }
    public let provider: Provider
    public let key: String
    public let title: String
    public var id: String { provider.rawValue + "/" + key }

    public init?(address: String, title: String) {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count < 2048, let c = URLComponents(string: value),
            c.scheme == "https", c.user == nil, c.password == nil, c.port == nil,
            c.query == nil, c.fragment == nil
        else { return nil }
        let parts = c.percentEncodedPath.components(separatedBy: "/")
        guard parts.count == 3, parts[0].isEmpty else { return nil }
        switch (c.host, parts[1]) {
        case ("chatgpt.com", "c"): provider = .chatGPT
        case ("claude.ai", "code"): provider = .claude
        default: return nil
        }
        key = parts[2]
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard url != nil else { return nil }
    }

    public static func validTitle(_ title: String) -> Bool {
        (1...96).contains(title.utf8.count)
            && !title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    // Revalidate after decoding. Never allow arbitrary URLs from a peer.
    public var url: URL? {
        guard Self.validTitle(title) else { return nil }
        switch provider {
        case .chatGPT:
            guard key.utf8.count == 36, UUID(uuidString: key) != nil else { return nil }
            return URL(string: "https://chatgpt.com/c/" + key)
        case .claude:
            return Self.claudeURL(key)
        }
    }

    public static func claudeURL(_ id: String?) -> URL? {
        guard let id, (8...128).contains(id.utf8.count),
            id.hasPrefix("session_") || id.hasPrefix("cse_"),
            id.utf8.allSatisfy({ $0.isLetterOrDigit || $0 == 95 || $0 == 45 })
        else { return nil }
        return URL(string: "https://claude.ai/code/" + id)
    }
}

extension UInt8 {
    fileprivate var isLetterOrDigit: Bool {
        (48...57).contains(self) || (65...90).contains(self) || (97...122).contains(self)
    }
}

// Commands use only destinations saved by this viewer. Synced device names are
// display labels and are never interpreted as destinations or command input.
public enum ConnectionTarget {
    public static func validHost(_ name: String) -> Bool {
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        return (1...253).contains(name.utf8.count)
            && labels.allSatisfy { label in
                (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                    && label.utf8.allSatisfy { $0.isLetterOrDigit || $0 == 45 || $0 == 95 }
            }
    }

    public static func screen(_ host: String) -> URL? {
        validHost(host) ? URL(string: "vnc://" + host) : nil
    }

    // Only offer a new CLI invocation after the originating turn has ended.
    // The user chooses the original working directory on the host.
    public static func resumeCommand(for row: Session) -> String? {
        guard !row.phase.ongoing else { return nil }
        switch row.source {
        case .gemini, .copilot:
            guard row.key.utf8.count == 36, UUID(uuidString: row.key) != nil else { return nil }
            return (row.source == .gemini ? "gemini --resume " : "copilot --resume=") + row.key
        case .opencode:
            guard row.key.wholeMatch(of: #/ses_[a-zA-Z0-9]{1,128}/#) != nil else { return nil }
            return "opencode --session " + row.key
        default: return nil
        }
    }

    public static func codexCommand(thread: String, ssh: String?, daemon: Bool) -> String? {
        guard thread.utf8.count == 36, let id = UUID(uuidString: thread) else { return nil }
        let command = "codex " + (daemon ? "--remote unix:// " : "") + "resume " + id.uuidString.lowercased()
        guard let ssh else { return command }
        let parts = ssh.components(separatedBy: "@")
        guard parts.count <= 2, parts.allSatisfy(validHost) else { return nil }
        return "/usr/bin/ssh -t " + ssh + " " + command
    }
}

/// An optional suggestion only. Never use a peer's address directly as a command.
public struct LocalAddress: Equatable, Codable, Sendable {
    public let user: String
    public let host: String
    public var ssh: String { user + "@" + host }

    public static func isLocalHost(_ host: String) -> Bool {
        ConnectionTarget.validHost(host) && host.lowercased().hasSuffix(".local")
            && host.split(separator: ".").count == 2
    }

    public init?(user: String, host: String) {
        guard ConnectionTarget.validHost(user), user.utf8.count <= 64, Self.isLocalHost(host) else { return nil }
        self.user = user
        self.host = host
    }
}
