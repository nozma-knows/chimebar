import Foundation
import PulseCore

/// Describes the next click. A valid route doesn't prove provider sign-in or reachability.
enum SessionAction: Equatable {
    case codexDesktop(URL)
    case thread, browser, linkClaude, claudePicker, configureSSH, terminal, options, resume, details

    var isDirect: Bool {
        switch self {
        case .thread, .codexDesktop: true
        default: false
        }
    }

    var label: String {
        switch self {
        case .thread, .codexDesktop: "Open"
        case .browser: "Browser"
        case .linkClaude: "Link session"
        case .claudePicker: "Sessions"
        case .configureSSH: "Set up SSH"
        case .terminal: "Terminal"
        case .resume: "Resume…"
        case .details: "Details"
        case .options: "Options"
        }
    }

    var symbol: String {
        switch self {
        case .thread, .codexDesktop, .browser: "arrow.up.right"
        case .linkClaude: "link"
        case .claudePicker: "list.bullet"
        case .configureSSH: "slider.horizontal.3"
        case .terminal: "terminal"
        case .resume: "terminal"
        case .details: "info.circle"
        case .options: "ellipsis.circle"
        }
    }

    var hint: String {
        switch self {
        case .codexDesktop: "Open the conversation in the Codex desktop app. Right-click for Terminal options."
        case .thread: "Open the thread in T3 Code. Right-click for browser and connection options."
        case .browser: "Open the linked conversation in your browser"
        case .linkClaude: "Link this session using Claude Remote Control"
        case .claudePicker: "Choose a Claude Code session. Only a process ID is available."
        case .configureSSH: "Save an SSH destination for this machine to prepare a Codex resume command"
        case .terminal: "Review the Codex command before opening Terminal"
        case .resume: "Review a resume command for the original project"
        case .details: "Show session details and copy the session ID"
        case .options: "No direct thread link. View connection options."
        }
    }
}

extension SavedConnections {
    func action(for row: Session, t3Installed: Bool = true, codexInstalled: Bool = false) -> SessionAction {
        switch row.source {
        case .t3:
            guard row.link != nil else { return .options }
            return t3Installed ? .thread : .browser
        case .claude:
            if row.link != nil { return .browser }
            return row.key.hasPrefix("pid-") ? .claudePicker : .linkClaude
        case .codex:
            guard row.key.utf8.count == 36, let thread = UUID(uuidString: row.key) else { return .options }
            // Codex resolves thread URLs on the viewing Mac. A peer's UUID must never
            // be dispatched locally, even when its machine name matches this Mac.
            if let id = row.deviceID {
                guard let alias = ssh[id.uuidString],
                    ConnectionTarget.codexCommand(thread: row.key, ssh: alias, daemon: true) != nil
                else { return .configureSSH }
            } else if codexInstalled, let url = URL(string: "codex://threads/" + thread.uuidString.lowercased()) {
                return .codexDesktop(url)
            }
            return .terminal
        default: return ConnectionTarget.resumeCommand(for: row) == nil ? .details : .resume
        }
    }

    func reviewed(_ host: UUID) -> Bool {
        let key = host.uuidString
        return reviewedHosts?.contains(key) == true || ssh[key] != nil || screens[key] != nil
    }

    mutating func configure(_ host: UUID, ssh alias: String, screen: String) throws {
        let alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        let screen = screen.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = host.uuidString
        guard
            alias.isEmpty || ConnectionTarget.codexCommand(thread: key, ssh: alias, daemon: true) != nil
        else { throw AddressError.ssh }
        guard screen.isEmpty || ConnectionTarget.validHost(screen) else { throw AddressError.screen }
        ssh[key] = alias.isEmpty ? nil : alias
        screens[key] = screen.isEmpty ? nil : screen
        reviewedHosts = (reviewedHosts ?? []).union([key])
    }

    enum AddressError: LocalizedError {
        case ssh, screen
        var errorDescription: String? {
            switch self {
            case .ssh: "Enter an SSH alias or user@host without options, passwords or ports."
            case .screen: "Enter a hostname or IPv4 address without a scheme or port."
            }
        }
    }
}
