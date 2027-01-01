import AppKit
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
            content.body = "A session finished. Click to continue."
        }
        content.sound = tone.sound
        return UNNotificationRequest(identifier: item.id, content: content, trigger: nil)
    }
}

extension Controller: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification, withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        completion(notification.request.content.sound == nil ? [.banner, .list] : [.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse, withCompletionHandler completion: @escaping () -> Void) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            let id = response.notification.request.identifier
            Task { @MainActor [weak self] in self?.openCompletion(id) }
        }
        completion()
    }
}
