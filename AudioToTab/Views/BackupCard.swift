import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Home's backup card. One file holds every saved tab and its audio, so a
/// reinstall or a switch between installers does not lose the library.
struct BackupCard: View {
    @Environment(AppModel.self) private var model
    @State private var isImporting = false
    @State private var share: BackupShareItem?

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
                Button {
                    Task {
                        if let url = await model.exportBackup() {
                            share = BackupShareItem(url: url)
                        }
                    }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)

                Button {
                    isImporting = true
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
            }
            .font(.subheadline.weight(.semibold))
            .disabled(model.isWorking || model.recorder.isRecording || model.isBackingUp)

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
        .sheet(item: $share) { share in
            BackupShareSheet(url: share.url)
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

/// Shared with the sideload notice, so the refresh flow can offer the same
/// export before opening SideStore.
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
