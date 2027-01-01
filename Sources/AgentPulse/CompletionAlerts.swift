import AppKit
import PulseCore
import UserNotifications

enum CompletionBanners: Int {
    case off, discreet, detailed

    static var current: Self {
        let defaults = UserDefaults.standard
        if let number = defaults.object(forKey: "completionBanners") as? Int {
            return Self(rawValue: number) ?? .off
        }
        return defaults.bool(forKey: "alerts") ? .discreet : .off
    }

    func request(for item: Completions.Item, sound: Bool = true) -> UNNotificationRequest? {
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
        content.sound = sound ? .default : nil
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
