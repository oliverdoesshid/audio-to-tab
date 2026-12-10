import SwiftUI
import UIKit
import UserNotifications

/// Home's sideload notice. It shows the installed build, a newer published
/// build and the days left on the SideStore signature. Only the sideload
/// bundle carries the source URL, so no other build shows this card.
struct SideloadStatusCard: View {
    let status: SideloadStatus
    let remindersOff: Bool

    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var backupShare: BackupShareItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("SIDELOAD BUILD")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .kerning(0.8)
                Spacer(minLength: 0)
                Text(status.installedLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            updateLine
            signatureLine
            remindersBlock

            if status.needsAttention {
                HStack(spacing: 8) {
                    Button {
                        Task {
                            if let url = await model.exportBackup() {
                                backupShare = BackupShareItem(url: url)
                            }
                        }
                    } label: {
                        Label("Back up library", systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isWorking || model.recorder.isRecording || model.isBackingUp)
                    .accessibilityHint("Exports every saved tab and its audio, so a refresh cannot lose the library")

                    if let refresh = status.refreshURL {
                        Button {
                            openURL(refresh)
                        } label: {
                            Label(sideStoreActionTitle, systemImage: "arrow.triangle.2.circlepath")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityHint("Opens SideStore and starts the install in one tap")
                    } else if let url = URL(string: "sidestore://") {
                        Button {
                            openURL(url)
                        } label: {
                            Label("Open SideStore", systemImage: "arrow.triangle.2.circlepath")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityHint("Opens SideStore to refresh the app or install the update")
                    }
                }
            }
        }
        .padding(16)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 18)
        )
        .sheet(item: $backupShare) { share in
            BackupShareSheet(url: share.url)
        }
    }

    @ViewBuilder
    private var updateLine: some View {
        switch status.update {
        case .checking:
            Text("Checking for a newer build…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .available(let latest):
            warningLine(
                "Update available: \(latest.version) (\(latest.build)). Back up the library, then open SideStore to install it.",
                icon: "arrow.down.circle.fill"
            )
        case .current:
            Text("This is the newest published build.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .unknown:
            Text("Could not check for a newer build.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var signatureLine: some View {
        switch status.signature {
        case .daysLeft(let days) where days <= SideloadStatus.expiryWarningDays:
            warningLine(
                "Signature ends in \(dayCount(days)). Back up the library, then open SideStore and refresh.",
                icon: "exclamationmark.triangle.fill"
            )
        case .daysLeft(let days):
            Text("SideStore signature: \(dayCount(days)) left.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .expired:
            warningLine(
                "The SideStore signature has ended. Back up the library, then open SideStore and refresh.",
                icon: "exclamationmark.triangle.fill"
            )
        case .unknown:
            Text("Signature days unavailable.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var remindersBlock: some View {
        if remindersOff {
            warningLine(
                "Expiry reminders are off. The app cannot warn you before the signature ends.",
                icon: "bell.slash.fill"
            )
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            } label: {
                Label("Open Settings", systemImage: "gear")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityHint("Opens Settings, so the expiry reminders can be turned on")
        } else {
            Button {
                Task { await sendTestReminder() }
            } label: {
                Label("Send test reminder", systemImage: "bell.badge")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityHint("Sends a test notice in a few seconds, so delivery can be checked")
        }
    }

    /// Asks for permission when it has never been asked, then sends one test
    /// notice a few seconds out, so delivery can be checked on this phone.
    private func sendTestReminder() async {
        let center = UNUserNotificationCenter.current()
        guard await ReminderPermission.requestIfNeeded(center: center) else { return }
        let content = UNMutableNotificationContent()
        content.title = "Test reminder"
        content.body = "If you see this, the expiry reminders can reach you."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        let request = UNNotificationRequest(
            identifier: "com.oliverdoesshid.audiototab.sideload.signature.test",
            content: content,
            trigger: trigger
        )
        try? await center.add(request)
    }

    /// The icon carries the warning colour; the text stays primary so it keeps
    /// its contrast on the light card.
    private func warningLine(_ text: String, icon: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon)
                .font(.footnote)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(text)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// "Update" when a newer build waits, "Refresh" when the installed build
    /// is current but the signature needs renewing.
    private var sideStoreActionTitle: String {
        if case .available = status.update {
            return "Update in SideStore"
        }
        return "Refresh in SideStore"
    }

    private func dayCount(_ days: Int) -> String {
        days == 1 ? "1 day" : "\(days) days"
    }
}
