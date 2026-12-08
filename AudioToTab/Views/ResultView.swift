import Foundation
import SwiftUI

extension TabVoice {
    var label: String {
        switch self {
        case .fullMix: return "Full mix"
        case .melody: return "Melody"
        }
    }

    var detail: String {
        switch self {
        case .fullMix: return "The whole transcription, as arranged."
        case .melody: return "Strongest top line per onset; accompaniment dropped."
        }
    }
}

struct ResultView: View {
    let document: TabDocument
    @Environment(AppModel.self) private var model
    @State private var isSharingToCommunity = false
    @State private var isEditingSong = false
    @State private var isTuning = false

    private let fretChoices = [12, 15, 17, 19]
    private let capoChoices = Array(0...TabArrangementLimits.maximumCapo)
    private let transposeChoices = Array(0...TabArrangementLimits.maximumTranspose)

    var body: some View {
        VStack(spacing: 0) {
            header
            if !document.chordDiagrams.isEmpty {
                chordStrip
            }
            Divider()
            tabScroll
            Divider()
            transport
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("New") { model.reset() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ShareLink(
                        item: document.ascii,
                        subject: Text(document.title),
                        message: Text("Guitar tab")
                    ) {
                        Label("Share tab text", systemImage: "square.and.arrow.up")
                    }

                    ShareLink(
                        item: midiExport,
                        subject: Text(document.title),
                        message: Text("Raw guitar tab MIDI"),
                        preview: SharePreview(document.title)
                    ) {
                        Label("Share MIDI", systemImage: "music.note")
                    }

                    Button {
                        isSharingToCommunity = true
                    } label: {
                        Label("Share to community", systemImage: "person.2")
                    }

                    Menu("Max fret") {
                        ForEach(fretChoices, id: \.self) { fret in
                            Button {
                                model.rearrange(maxFret: fret)
                            } label: {
                                if fret == document.fretboard.maxFret {
                                    Label("\(fret) frets", systemImage: "checkmark")
                                } else {
                                    Text("\(fret) frets")
                                }
                            }
                        }
                    }

                    Menu("Capo") {
                        ForEach(capoChoices, id: \.self) { fret in
                            Button {
                                model.setCapo(fret)
                            } label: {
                                if fret == document.capo {
                                    Label(fret == 0 ? "No capo" : "Capo \(fret)", systemImage: "checkmark")
                                } else {
                                    Text(fret == 0 ? "No capo" : "Capo \(fret)")
                                }
                            }
                        }
                    }

                    Menu("Transpose") {
                        ForEach(transposeChoices, id: \.self) { semitones in
                            Button {
                                model.setTranspose(semitones)
                            } label: {
                                if semitones == document.transpose {
                                    Label(semitones == 0 ? "No transpose" : "+\(semitones) semitones", systemImage: "checkmark")
                                } else {
                                    Text(semitones == 0 ? "No transpose" : "+\(semitones) semitones")
                                }
                            }
                        }
                    }

                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .task(id: document.id) {
            await model.prepareTab()
        }
        .onChange(of: document.id) { _, _ in
            // A voice, capo or fret rebuild owns a new document and stops the
            // tab at zero. Do not carry a stale drag target into it.
            model.cancelScrub()
        }
        .sheet(isPresented: $isSharingToCommunity) {
            CommunityUploadView(document: document)
        }
        .sheet(isPresented: $isEditingSong) {
            if let song = model.songMetadata {
                SongDetailsEditor(song: song, artworkData: model.artworkData)
            }
        }
        .sheet(isPresented: $isTuning) {
            TunerView(context: .tab(capo: document.capo))
        }
    }

    private var midiExport: MidiExportFile {
        MidiExportFile(
            data: MidiExporter.data(notes: document.notes),
            fileName: MidiExporter.fileName(for: document.title)
        )
    }

    private var activeSystem: Int? {
        document.systemIndex(at: model.playbackTime)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The song is the identity of the result, so it sits above the tab
            // quality chips instead of below the chord diagrams.
            if let song = model.songMetadata {
                SongDetailsCard(
                    song: song,
                    artworkData: model.artworkData,
                    recognitionMessage: model.recognitionMessage,
                    canEdit: model.canEditSongDetails,
                    isIdentifying: model.isIdentifyingSong,
                    onEdit: { isEditingSong = true },
                    onIdentify: model.canIdentifySavedSong
                        ? { model.identifySavedSong() }
                        : nil
                )
                .padding(.bottom, 2)
            } else {
                Text(document.title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip("\(document.noteCount) notes", icon: "music.note")
                    chip(document.fretRangeLabel, icon: "guitars")
                    chip(document.tuningLine, icon: "tuningfork")
                    if document.transpose > 0 {
                        chip("+\(document.transpose)", icon: "arrow.up")
                    }
                }
            }

            Text(document.arrangementSummary)
                .font(.caption2)
                .foregroundStyle(document.droppedCount > 0 ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let droppedSummary = document.droppedSummary {
                Text(droppedSummary)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !document.droppedDetails.isEmpty {
                DisclosureGroup("Dropped notes") {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(document.droppedDetails.indices), id: \.self) { index in
                            Text(document.droppedDetails[index])
                        }
                    }
                    .padding(.top, 3)
                }
                .font(.caption2)
                .tint(.orange)
            }

            Text("\(document.engine.name) · \(document.engine.detail)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            voicePicker
                .padding(.top, 2)

            tuningAction
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    /// Switching this rebuilds the tab from the stored note events; the model is
    /// not run again. The caption says what the choice does to the line.
    private var voicePicker: some View {
        VStack(alignment: .leading, spacing: 5) {
            Picker("Voice", selection: Binding(
                get: { document.voice },
                set: { voice in model.setVoice(voice) }
            )) {
                ForEach(TabVoice.allCases) { voice in
                    Text(voice.label).tag(voice)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Tab voice")

            Text(document.voice.detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var chordStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(document.chordDiagrams) { diagram in
                    ChordDiagramView(diagram: diagram)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    /// Opens the tuner with this tab's capo in the target set. The tab itself is
    /// not rebuilt; removing the capo is an explicit action in the tuner.
    private var tuningAction: some View {
        Button {
            isTuning = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "tuningfork")
                    .font(.headline)
                    .foregroundStyle(.tint)
                    .frame(width: 26)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Tune this tab")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(document.capo > 0
                         ? "Standard tuning at capo \(document.capo) · sounding pitch"
                         : "Standard tuning · open strings")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Tune this tab")
        .accessibilityHint("Opens the tuner at this tab's capo, using standard tuning")
    }

    private func chip(_ text: String, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2)
            Text(text)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }

    private var tabScroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(document.systems) { system in
                        TabSystemView(system: system, isActive: system.id == activeSystem)
                            .id(system.id)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .onChange(of: activeSystem) { _, newValue in
                guard let newValue else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(newValue, anchor: .center)
                }
            }
        }
    }

    private var sourcePicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Audio source", selection: Binding(
                get: { model.playbackMode },
                set: { mode in model.setPlaybackMode(mode) }
            )) {
                ForEach(PlaybackMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Audio source")
            .disabled(!model.canSwitchPlaybackMode || model.isScrubbing)

            if let error = model.originalPlaybackError {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var transport: some View {
        VStack(spacing: 10) {
            if model.hasOriginalAudio {
                sourcePicker
            }

            seekBar

            if model.playbackMode == .tab, model.isPlaybackPreparing, model.canSwitchPlaybackMode {
                Text("Switch to Original to seek while the tab renders.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 14) {
                Button {
                    model.togglePlayback()
                } label: {
                    Image(systemName: model.isPlaybackPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 50, height: 50)
                        .background(Color.accentColor, in: Circle())
                }
                .disabled(!model.canPlayPlayback || model.isScrubbing)
                .opacity(!model.canPlayPlayback || model.isScrubbing ? 0.5 : 1)

                VStack(alignment: .leading, spacing: 3) {
                    Text(statusLine)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Button {
                    model.stopPlayback()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.footnote)
                        .frame(width: 34, height: 34)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial)
    }

    /// The slider reads the active transport's clock, so pressing play, playing
    /// to the end, switching sources and scrubbing all move the same highlight.
    /// A scrub pauses first; the play intent is restored only on release.
    private var seekBar: some View {
        VStack(spacing: 2) {
            Slider(
                value: Binding(
                    get: { model.playbackTime },
                    set: { model.seek(to: $0) }
                ),
                in: 0...max(model.playbackDuration, 0.01),
                onEditingChanged: { editing in
                    if editing {
                        model.beginScrub()
                    } else {
                        model.endScrub()
                    }
                }
            )
            .tint(.accentColor)
            .disabled(!model.canSeekPlayback)
            .accessibilityLabel("Playback position, \(model.playbackMode.label)")
            .accessibilityValue(
                "\(TimeText.clock(model.playbackTime)) of \(TimeText.clock(model.playbackDuration))"
            )

            HStack {
                Text("0:00")
                Spacer()
                Text(TimeText.clock(model.playbackTime))
                Spacer()
                Text(TimeText.clock(model.playbackDuration))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
    }

    private var statusLine: String {
        if document.noteCount == 0, model.playbackMode == .tab {
            return "No notes fit this capo and transpose"
        }
        if model.isPlaybackPreparing { return "Rendering guitar audio…" }
        if !model.isPlaybackPlaying,
           model.playbackDuration > 0,
           model.playbackTime >= model.playbackDuration - 0.05 {
            return "End — press play to replay"
        }
        if model.playbackMode == .original { return "Original audio" }
        if let chord = document.chord(at: model.playbackTime) { return chord }
        return document.tuningLine
    }
}

/// One printed block of tab. Monospaced so the columns line up like real tab paper.
struct TabSystemView: View {
    let system: TabSystem
    let isActive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(system.chordLine)
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
            ForEach(system.lines.indices, id: \.self) { index in
                Text(system.lines[index])
                    .foregroundStyle(isActive ? Color.primary : Color.secondary)
            }
        }
        .font(.system(size: 13, weight: .medium, design: .monospaced))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isActive ? Color.accentColor.opacity(0.12) : Color.clear)
        )
    }
}
