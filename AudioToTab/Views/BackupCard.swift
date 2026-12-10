import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Home's backup card and the export button shared with the sideload notice.
/// One file holds every saved tab and its audio, so a reinstall or a switch
/// between installers does not lose the library.
struct BackupCard: View {
    @Environment(AppModel.self) private var model
    @State private var isImporting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("BACKUP")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .kerning(0.8)

            Text("Keep saved tabs and their audio in one file. Use it after a reinstall or when you switch installers.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                BackupExportButton(title: "Export")
                    .buttonStyle(.bordered)

                Button {
                    isImporting = true
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
            }
            .font(.subheadline.weight(.semibold))
            .disabled(!model.canUseBackup)

            if model.isBackingUp {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(16)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 18)
        )
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task { await model.importBackup(from: url) }
            case .failure(let error):
                model.reportError(error.localizedDescription)
            }
        }
        .alert(
            "Backup",
            isPresented: Binding(
                get: { model.backupMessage != nil },
                set: { if !$0 { model.dismissBackupMessage() } }
            )
        ) {
            Button("OK") { model.dismissBackupMessage() }
        } message: {
            Text(model.backupMessage ?? "")
        }
    }
}

/// The export button and its share sheet, used by the backup card and by the
/// sideload notice before a refresh.
struct BackupExportButton: View {
    let title: String
    var hint: String = ""

    @Environment(AppModel.self) private var model
    @State private var share: BackupShareItem?

    var body: some View {
        Button {
            Task {
                if let url = await model.exportBackup() {
                    share = BackupShareItem(url: url)
                }
            }
        } label: {
            Label(title, systemImage: "square.and.arrow.up")
                .font(.subheadline.weight(.semibold))
        }
        .disabled(!model.canUseBackup)
        .accessibilityHint(hint)
        .sheet(item: $share) { share in
            BackupShareSheet(url: share.url)
        }
    }
}

struct BackupShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct BackupShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {
        controller.popoverPresentationController?.sourceView = controller.view
        controller.popoverPresentationController?.sourceRect = CGRect(
            x: controller.view.bounds.midX,
            y: controller.view.bounds.midY,
            width: 0,
            height: 0
        )
    }
}
