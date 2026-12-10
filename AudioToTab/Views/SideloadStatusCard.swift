import SwiftUI
import UIKit

/// Home's sideload notice. It shows the installed build, a newer published
/// build and the days left on the SideStore signature. Only the sideload
/// bundle carries the source URL, so no other build shows this card.
struct SideloadStatusCard: View {
    let status: SideloadStatus

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var remindersOff = false
    @State private var testFailed = false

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

            if let action = status.sideStoreAction {
                HStack(spacing: 8) {
                    BackupExportButton(
                        title: "Back up library",
                        hint: "Exports every saved tab and its audio, so a refresh cannot lose the library"
                    )
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    cardButton(
                        action.title,
                        icon: "arrow.triangle.2.circlepath",
                        hint: action.hint
                    ) {
                        openURL(action.url)
                    }
                }
            }
        }
        .padding(16)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 18)
        )
        .task { remindersOff = await ReminderPermission.isOff() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { remindersOff = await ReminderPermission.isOff() }
            }
        }
    }

    @ViewBuilder
    private var updateLine: some View {
        switch status.update {
        case .checking:
            Text("Checking for a newer build…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .available:
            if let latest = status.latest {
                warningLine(
                    "Update available: \(latest.version) (\(latest.build)). Back up the library, then open SideStore to install it.",
                    icon: "arrow.down.circle.fill"
                )
            }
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
                "Signature ends in \(SideloadStatus.dayText(days)). Back up the library, then open SideStore and refresh.",
                icon: "exclamationmark.triangle.fill"
            )
        case .daysLeft(let days):
            Text("SideStore signature: \(SideloadStatus.dayText(days)) left.")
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
            cardButton(
                "Open Settings",
                icon: "gear",
                hint: "Opens Settings, so the expiry reminders can be turned on"
            ) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            }
        } else {
            if testFailed {
                warningLine(
                    "The test reminder could not be sent. Try again.",
                    icon: "bell.slash.fill"
                )
            }
            cardButton(
                "Send test reminder",
                icon: "bell.badge",
                hint: "Sends a test notice in a few seconds, so delivery can be checked"
            ) {
                Task {
                    let sent = await SignatureReminderScheduler.shared.sendTestReminder()
                    remindersOff = await ReminderPermission.isOff()
                    testFailed = !sent && !remindersOff
                }
            }
        }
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

    /// One shape for the card's buttons, so their labels and hints stay in step.
    private func cardButton(
        _ title: String,
        icon: String,
        hint: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityHint(hint)
    }
}
