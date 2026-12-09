import Foundation
import UserNotifications

/// Schedules local reminders before the embedded SideStore profile expires.
/// The Home card remains the visible warning; these notices warn while the app
/// is closed, so the signature can be refreshed before the app stops opening.
final class SignatureReminderScheduler: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SignatureReminderScheduler()

    private let center = UNUserNotificationCenter.current()

    private override init() {
        super.init()
        center.delegate = self
    }

    /// Replaces the pending and delivered reminders with the current profile.
    /// The Home card still owns the day count and the Open SideStore button.
    func refresh(now: Date = Date()) async {
        let ids = SignatureReminder.identifiers
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)

        guard let expiresAt = ProvisioningProfile.embeddedExpiration(in: .main) else { return }
        let reminders = SignatureReminder.reminders(expiresAt: expiresAt, now: now)
        guard !reminders.isEmpty else { return }

        let settings = await center.notificationSettings()
        var allowed = settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional
            || settings.authorizationStatus == .ephemeral
        if settings.authorizationStatus == .notDetermined {
            allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        }
        guard allowed else { return }

        for reminder in reminders {
            let interval = reminder.fireDate.timeIntervalSince(now)
            guard interval > 1 else { continue }
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.sound = .default
            content.threadIdentifier = "SideStore signature"
            let trigger = UNTimeIntervalNotificationTrigger(
                timeInterval: interval,
                repeats: false
            )
            let request = UNNotificationRequest(
                identifier: reminder.id,
                content: content,
                trigger: trigger
            )
            try? await center.add(request)
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
