import Foundation
import UserNotifications

/// One rule for whether expiry notices can reach the user, shared by the
/// scheduler and the Home card so the two cannot drift apart.
enum ReminderPermission {
    /// True when notices cannot warn: denied, or granted but silenced on
    /// every surface (the notice would arrive without ever being seen).
    /// Never-asked counts as on, since the scheduler and the test button
    /// still get the system prompt.
    static func isOff(_ settings: UNNotificationSettings) -> Bool {
        guard settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .notDetermined
        else { return true }
        return settings.authorizationStatus == .authorized
            && settings.alertSetting == .disabled
            && settings.notificationCenterSetting == .disabled
            && settings.lockScreenSetting == .disabled
    }

    /// The permission as it stands now, for the Home card. Never prompts.
    static func isOff() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return isOff(settings)
    }

    /// Requests permission only when it has never been asked, with the same
    /// options everywhere it is used.
    static func requestIfNeeded(center: UNUserNotificationCenter = .current()) async -> Bool {
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .authorized { return true }
        guard settings.authorizationStatus == .notDetermined else { return false }
        return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }
}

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
    /// The Home card still owns the day count and the SideStore button.
    func refresh(now: Date = Date()) async {
        let ids = SignatureReminder.identifiers
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)

        guard SideloadStatusLoader.isSideloadBuild(in: .main) else { return }
        guard let expiresAt = ProvisioningProfile.embeddedExpiration(in: .main) else { return }
        let reminders = SignatureReminder.reminders(expiresAt: expiresAt, now: now)
        guard !reminders.isEmpty else { return }
        guard await ReminderPermission.requestIfNeeded(center: center) else { return }

        for reminder in reminders {
            let interval = reminder.fireDate.timeIntervalSince(now)
            guard interval > 1 else { continue }
            await schedule(
                id: reminder.id,
                title: reminder.title,
                body: reminder.body,
                interval: interval,
                thread: "SideStore signature"
            )
        }
    }

    /// Adds one one-shot notice. The real reminders and the test share this,
    /// so the content and trigger setup cannot drift apart. Returns false when
    /// the system cannot add the request.
    @discardableResult
    private func schedule(
        id: String,
        title: String,
        body: String,
        interval: TimeInterval,
        thread: String = ""
    ) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = thread
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        do {
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }

    /// Sends one notice a few seconds out, so delivery can be checked from the
    /// Home card without waiting for a warning day. The identifier is separate
    /// from the scheduled reminders, so `refresh` never clears it. Returns
    /// false when permission is off or the request fails.
    @discardableResult
    func sendTestReminder() async -> Bool {
        guard await ReminderPermission.requestIfNeeded(center: center) else { return false }
        return await schedule(
            id: "com.oliverdoesshid.audiototab.sideload.signature.test",
            title: "Test reminder",
            body: "If you see this, the expiry reminders can reach you.",
            interval: 5
        )
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
