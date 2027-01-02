import AppKit
import CryptoKit
import PulseCore
import UserNotifications

/// App preferences express intent. macOS separately decides what can be delivered.
enum NotificationAccess: Equatable {
    case unrequested, blocked, unavailable
    case allowed(banners: Bool, sounds: Bool)

    init(_ settings: UNNotificationSettings) {
        switch settings.authorizationStatus {
        case .notDetermined: self = .unrequested
        case .denied: self = .blocked
        case .authorized, .provisional:
            self = .allowed(banners: settings.alertSetting == .enabled && settings.alertStyle != .none,
                            sounds: settings.soundSetting == .enabled)
        @unknown default: self = .unavailable
        }
    }

    /// Request only on an explicit opt-in. Never redirect after a fresh decline.
    @MainActor static func enable(read: () async -> Self, request: () async throws -> Void,
                                  openSettings: () -> Void) async -> Self {
        let access = await read()
        switch access {
        case .blocked:
            openSettings()
            return access
        case .unrequested:
            do { try await request() }
            catch { return .unavailable }
            let result = await read()
            return result == .unrequested ? .unavailable : result
        default: return access
        }
    }

    static func settingsURLs(bundleID: String?) -> [URL] {
        let pane = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!
        guard let bundleID, !bundleID.isEmpty else { return [pane] }
        return [pane.appending(queryItems: [URLQueryItem(name: "id", value: bundleID)]), pane]
    }

    var warning: (title: String, detail: String)? {
        switch self {
        case .blocked:
            ("Notifications are off in macOS", "Turn on Allow Notifications for Chimebar. Your choices here are saved.")
        case .allowed(false, false):
            ("Banners and sounds are off", "Enable desktop alerts and sounds for Chimebar in macOS.")
        case .allowed(false, true):
            ("Banners are off in macOS", "Enable desktop alerts for Chimebar to see banners.")
        case .allowed(true, false):
            ("Sounds are off in macOS", "Turn on Play sound for notification for Chimebar.")
        case .unavailable:
            ("Couldn’t request notifications", "Try again or check System Settings → Notifications → Chimebar.")
        default: nil
        }
    }
}

enum CompletionBanners: Int {
    case off, discreet, detailed

    static var current: Self {
        let defaults = UserDefaults.standard
        if let number = defaults.object(forKey: "completionBanners") as? Int {
            return Self(rawValue: number) ?? .off
        }
        return defaults.bool(forKey: "alerts") ? .discreet : .off
    }

    static func preferredStyle(in defaults: UserDefaults = .standard) -> Self {
        if let active = Self(rawValue: defaults.integer(forKey: "completionBanners")), active != .off { return active }
        return defaults.integer(forKey: "completionStyle") == detailed.rawValue ? .detailed : .discreet
    }

    func request(for item: Completions.Item, tone: AlertTone = .bloom) -> UNNotificationRequest? {
        guard self != .off else { return nil }
        let row = item.session
        let content = UNMutableNotificationContent()
        content.title = row.source.rawValue + " · Completed"
        if self == .detailed {
            content.subtitle = row.name
            content.body = [row.displayProject, row.machine ?? "This Mac"].compactMap { $0 }.joined(separator: " · ")
        } else {
            content.body = row.source.isIntegration ? "A session finished. Click for details." : "A session finished. Click to continue."
        }
        content.sound = tone.sound
        return UNNotificationRequest(identifier: item.id, content: content, trigger: nil)
    }
}

/// Acknowledgements belong to this viewer. Never remove a result from the
/// provider snapshot or from the activity sent to other machines.
struct ReviewedCompletions {
    private let defaults: UserDefaults?
    private let key = "reviewedCompletions.v1"
    private var finishes: [String: Date]

    init(defaults: UserDefaults? = nil, now: Date = Date()) {
        self.defaults = defaults
        finishes = defaults?.dictionary(forKey: key) as? [String: Date] ?? [:]
        expire(now: now)
    }

    // Run IDs survive metadata edits. Peers and some providers only supply
    // a finish time, so use that instead when no run ID is available.
    static func fingerprint(_ row: Session, scope: String) -> String {
        let group = row.deviceID == nil ? "local" : scope
        let turn = row.run.map { "run:" + $0 } ?? "end:" + String(row.updated.timeIntervalSince1970)
        let fields = [group, row.id, turn].map { "\($0.utf8.count):" + $0 }.joined()
        return Data(SHA256.hash(data: Data(fields.utf8))).base64EncodedString()
    }

    private mutating func expire(now: Date) {
        let oldCount = finishes.count
        finishes = finishes.filter { $0.value >= now - Activity.recent && $0.value <= now + 90 }
        if finishes.count != oldCount { defaults?.set(finishes, forKey: key) }
    }

    mutating func mark(_ rows: [Session], scope: String) {
        for row in rows where row.phase == .completed {
            finishes[Self.fingerprint(row, scope: scope)] = row.updated
        }
        defaults?.set(finishes, forKey: key)
    }

    mutating func visible(_ source: Snapshot, scope: String, now: Date = Date()) -> Snapshot {
        guard !finishes.isEmpty else { return source }
        expire(now: now)
        var result = source
        result.rows.removeAll { row in
            row.phase == .completed && finishes[Self.fingerprint(row, scope: scope)] != nil
        }
        return result
    }
}

/// A notification carries only a random token. Persist a short-lived digest
/// so a cold launch can match the same device and thread against trusted rows.
/// No titles, raw session identifiers, links or commands go into this index.
struct NotificationTargets {
    private struct Entry: Codable {
        let token: String
        let fingerprint: Data
        let created: Date
        let finish: String?
    }

    private let defaults: UserDefaults
    private let key = "notificationTargets.v1"
    private var entries: [Entry]
    private static let lifetime: TimeInterval = 24 * 60 * 60

    init(defaults: UserDefaults = .standard, now: Date = Date()) {
        self.defaults = defaults
        let saved = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        entries = saved.filter { now.timeIntervalSince($0.created) < Self.lifetime }
        if saved.count != entries.count { save() }
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(entries), forKey: key)
    }

    private func fingerprint(_ row: Session, token: String, scope: String) -> Data {
        let group = row.deviceID == nil ? "local" : scope
        return Data(SHA256.hash(data: Data((token + "|" + group + "|" + row.id).utf8)))
    }

    mutating func register(_ request: UNNotificationRequest, for row: Session, scope: String, now: Date = Date()) {
        let token = request.identifier
        entries.removeAll { $0.token == token || now.timeIntervalSince($0.created) >= Self.lifetime }
        let finish = row.phase == .completed ? ReviewedCompletions.fingerprint(row, scope: scope) : nil
        entries.append(Entry(token: token, fingerprint: fingerprint(row, token: token, scope: scope),
                             created: now, finish: finish))
        entries = Array(entries.suffix(128))
        save()
    }

    func contains(_ token: String, now: Date = Date()) -> Bool {
        entries.contains { $0.token == token && now.timeIntervalSince($0.created) < Self.lifetime }
    }

    func resolve(_ token: String, rows: [Session], scope: String, now: Date = Date()) -> Session? {
        guard let entry = entries.first(where: { $0.token == token }),
              now.timeIntervalSince(entry.created) < Self.lifetime else { return nil }
        return rows.first { fingerprint($0, token: token, scope: scope) == entry.fingerprint }
    }

    mutating func removeReviewed(_ rows: [Session], scope: String) -> Set<String> {
        let finishes = Set(rows.map { ReviewedCompletions.fingerprint($0, scope: scope) })
        let tokens = Set(entries.compactMap { entry in
            entry.finish.map(finishes.contains) == true ? entry.token : nil
        })
        remove(tokens)
        return tokens
    }

    mutating func remove(_ tokens: Set<String>) {
        let count = entries.count
        entries.removeAll { tokens.contains($0.token) }
        if entries.count != count { save() }
    }

    static func attention(for row: Session, tone: AlertTone) -> UNNotificationRequest? {
        guard row.phase == .input || row.phase == .failed else { return nil }
        let content = UNMutableNotificationContent()
        content.title = row.source.rawValue
        content.body = row.phase == .input ? "An agent needs your input." : "An agent run failed."
        content.sound = tone.sound
        return UNNotificationRequest(identifier: "attention." + UUID().uuidString, content: content, trigger: nil)
    }
}

extension Controller: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification, withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        completion(notification.request.content.sound == nil ? [.banner, .list] : [.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse, withCompletionHandler completion: @escaping () -> Void) {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else {
            completion()
            return
        }
        let id = response.notification.request.identifier
        Task { @MainActor [weak self] in
            completion()
            self?.openNotification(id)
        }
    }
}
