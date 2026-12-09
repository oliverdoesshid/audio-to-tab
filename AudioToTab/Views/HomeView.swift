import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var isImporting = false
    @State private var isImportingLink = false
    @State private var isTuning = false
    @State private var pendingDelete: SavedTabSummary?
    @State private var sideloadStatus: SideloadStatus?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if let status = sideloadStatus {
                    sideloadCard(status)
                }
                recordCard
                importCard
                tunerCard
                if model.isWorking {
                    workingCard
                } else if case .failed(let message) = model.phase {
                    errorCard(message)
                }
                recentCard
                communityCard
                footer
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 28)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        // Coming back from Settings after granting the microphone should not leave
        // "access is off" on the card.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.recorder.clearMessage()
                Task { await refreshSideloadStatus() }
            }
        }
        .task {
            await model.loadRecentTabs()
        }
        .task {
            await refreshSideloadStatus()
        }
        .confirmationDialog(
            "Delete this tab?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            presenting: pendingDelete
        ) { tab in
            Button("Delete", role: .destructive) {
                pendingDelete = nil
                Task { await model.deleteSavedTab(tab.id) }
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: { tab in
            Text("“\(tab.title)” and its source audio will be removed from this iPhone.")
        }
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                model.importPickedFile(url)
            case .failure(let error):
                model.reportError(error.localizedDescription)
            }
        }
        .sheet(isPresented: $isTuning) {
            TunerView()
        }
    }

    // MARK: - Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "waveform")
                .font(.title)
                .foregroundStyle(.tint)

            Text("Audio to Tab")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))

            Text("Play something into the microphone, import a recording, paste a link, or share one in — and get guitar tab back.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func refreshSideloadStatus() async {
        guard let pending = SideloadStatusLoader.pending() else {
            sideloadStatus = nil
            return
        }
        // Show the installed version and signature days at once; the source
        // only fills in the update line.
        sideloadStatus = pending
        sideloadStatus = await SideloadStatusLoader.load() ?? pending
    }

    /// Only the sideload build carries a source URL, so this card is absent
    /// from TestFlight and App Store builds.
    private func sideloadCard(_ status: SideloadStatus) -> some View {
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

            updateLine(status)
            signatureLine(status)

            if status.needsAttention {
                Button {
                    if let url = URL(string: "sidestore://") {
                        openURL(url)
                    }
                } label: {
                    Label("Open SideStore", systemImage: "arrow.triangle.2.circlepath")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityHint("Opens SideStore to refresh the app or install the update")
            }
        }
        .padding(16)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 18)
        )
    }

    @ViewBuilder
    private func updateLine(_ status: SideloadStatus) -> some View {
        switch status.update {
        case .checking:
            Text("Checking for a newer build…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .available(let latest):
            Text("Update available: \(latest.version) (\(latest.build)). Open SideStore to install it.")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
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
    private func signatureLine(_ status: SideloadStatus) -> some View {
        switch status.signature {
        case .daysLeft(let days) where days <= SideloadStatus.expiryWarningDays:
            Text("Signature ends in \(dayCount(days)). Open SideStore and refresh.")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        case .daysLeft(let days):
            Text("SideStore signature: \(dayCount(days)) left.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .expired:
            Text("The SideStore signature has ended. Open SideStore and refresh.")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        case .unknown:
            EmptyView()
        }
    }

    private func dayCount(_ days: Int) -> String {
        days == 1 ? "1 day" : "\(days) days"
    }

    private var recordCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("RECORD")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .kerning(0.8)

            if model.recorder.isRecording {
                recordingControls
            } else {
                recordingIdle
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private var recordingIdle: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("A solo instrument, close to the phone")
                .font(.headline)

            Text("This is what the note model transcribes best. Keep it under eight minutes.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let notice = recorderNotice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button {
                    model.startRecording()
                } label: {
                    Label("Record", systemImage: "mic.fill")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.isWorking)

                if model.recorder.state == .denied {
                    Button("Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
        }
    }

    /// Whatever the recorder wants to say about the last attempt, if anything.
    private var recorderNotice: String? {
        switch model.recorder.state {
        case .denied:
            return "Microphone access is off for this app."
        case .failed(let message):
            return message
        case .idle, .recording:
            return nil
        }
    }

    private var recordingControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(.red)
                    .frame(width: 10, height: 10)
                Text(TimeText.clock(model.recorder.elapsed))
                    .font(.title3.monospacedDigit().weight(.semibold))
                Spacer(minLength: 0)
                Text("Recording")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ProgressView(value: model.recorder.level)
                .progressViewStyle(.linear)
                .tint(.red)

            HStack(spacing: 8) {
                Button {
                    model.finishRecording()
                } label: {
                    Label("Stop and transcribe", systemImage: "stop.fill")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button("Cancel") { model.cancelRecording() }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
            }
        }
    }

    private var importCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("OR IMPORT AUDIO")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .kerning(0.8)

            Button {
                isImporting = true
            } label: {
                Label("Choose audio file", systemImage: "folder.badge.plus")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            Button {
                isImportingLink = true
            } label: {
                Label("Import from link", systemImage: "link")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            Button {
                model.trySample()
            } label: {
                Label("Try the sample", systemImage: "waveform")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            Text("MP3, M4A, MP4, WAV, AIFF or FLAC · up to 8 minutes · direct link or public audio page")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        .disabled(model.isWorking || model.recorder.isRecording)
        .sheet(isPresented: $isImportingLink) {
            ImportLinkView()
        }
    }

    private var tunerCard: some View {
        Button {
            isTuning = true
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "tuningfork")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 36)

                VStack(alignment: .leading, spacing: 3) {
                    Text("TUNER")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .kerning(0.8)
                    Text("Tune your guitar")
                        .font(.headline)
                    Text("Presets and custom tunings · live pitch")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .disabled(model.isWorking || model.recorder.isRecording)
        .accessibilityHint("Opens the live guitar tuner")
    }

    private var recentCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("RECENT")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .kerning(0.8)
                Spacer()
                if !model.recentTabs.isEmpty {
                    Text("\(model.recentTabs.count)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }

            if model.recentTabs.isEmpty {
                Text("Finished tabs appear here and survive relaunch. Each one keeps its source audio.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 0) {
                    ForEach(model.recentTabs) { tab in
                        recentRow(tab)
                        if let last = model.recentTabs.last, tab.id != last.id {
                            Divider().padding(.leading, 46)
                        }
                    }
                }

                Text("Keeps the newest \(TabLibraryLimits.maxTabs) tabs, up to \(TabLibraryLimits.maxMegabytes) MB; the oldest is removed first.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        .disabled(model.isWorking || model.recorder.isRecording)
    }

    private func recentRow(_ tab: SavedTabSummary) -> some View {
        HStack(spacing: 10) {
            Button {
                model.openSavedTab(tab.id)
            } label: {
                HStack(spacing: 10) {
                    SavedArtworkThumbnail(url: tab.artworkURL)
                        .frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tab.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if let artist = tab.artist, !artist.isEmpty {
                            Text(artist)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Text("\(tab.noteCount) notes · \(TimeText.clock(tab.duration)) · \(tab.voice.label)\(tab.settingsSuffix)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(tab.createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                pendingDelete = tab
            } label: {
                Image(systemName: "trash")
                    .font(.caption)
                    .frame(width: 32, height: 32)
                    .background(Color.primary.opacity(0.06), in: Circle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Delete \(tab.title)")
        }
        .padding(.vertical, 6)
    }

    private var communityCard: some View {
        NavigationLink {
            CommunityView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "person.2.fill")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 38, height: 38)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 4) {
                    Text("COMMUNITY")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .kerning(0.8)
                    Text("Browse tabs shared by other players")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("Read public sheets; upload your own from a finished tab.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var workingCard: some View {
        let stage = model.workStage
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ProgressView()
                Text(stage?.label ?? "Working…")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                Spacer(minLength: 8)
                Button {
                    model.cancelWork()
                } label: {
                    Label("Cancel", systemImage: "xmark.circle.fill")
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityHint("Stops the download or transcription")
            }
            if let stage, stage.progressPhase != nil {
                if let progress = stage.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .tint(.accentColor)
                        .accessibilityLabel("Download progress")
                        .accessibilityValue("\(Int((progress * 100).rounded())) percent")
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(.accentColor)
                        .accessibilityLabel("Download progress")
                        .accessibilityValue("In progress")
                }
            }
            if let detail = stage?.detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if let stage = stage, let total = stage.total {
                // One capsule per step: the time inside the model run is unknown,
                // so a bar claiming a percentage would be guessing.
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        ForEach(1...total, id: \.self) { step in
                            Capsule()
                                .fill(step <= stage.number
                                      ? Color.accentColor
                                      : Color.secondary.opacity(0.2))
                                .frame(maxWidth: .infinity)
                                .frame(height: 4)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    Text("\(stage.number) of \(total)")
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Transcription progress")
                .accessibilityValue("Step \(stage.number) of \(total)")
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func errorCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text(message)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Dismiss") { model.dismissError() }
                    .font(.caption.weight(.semibold))
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
    }

    private var communityBackendName: String {
        #if SIDELOAD
        "Supabase"
        #else
        "iCloud"
        #endif
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(model.hasModel
                     ? "Transcription runs on this iPhone. Link import fetches only the URL you paste; audio is never uploaded. Naming a song sends a Shazam signature, then the matched title to MusicBrainz for its release and cover; community sheets use \(communityBackendName) only when you publish or browse."
                     : "Model missing: add Resources/nmp.mlpackage to the app target.")
            } icon: {
                Image(systemName: model.hasModel ? "lock" : "exclamationmark.triangle")
            }
            .font(.caption)
            .foregroundStyle(model.hasModel ? Color.secondary : Color.orange)

            Text("Only transcribe music you have the rights to use.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
