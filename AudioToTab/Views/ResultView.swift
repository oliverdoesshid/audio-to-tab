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

    private let fretChoices = [12, 15, 17, 19]

    var body: some View {
        VStack(spacing: 0) {
            header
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

                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .task(id: document.id) {
            await model.prepareTab()
        }
    }

    private var activeSystem: Int? {
        guard model.playbackTime > 0 else { return nil }
        return document.systemIndex(at: model.playbackTime)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(document.title)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.tail)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip("\(document.noteCount) notes", icon: "music.note")
                    chip(document.fretRangeLabel, icon: "guitars")
                    chip(document.tuningLine, icon: "tuningfork")
                }
            }

            Text("\(document.engine.name) · \(document.engine.detail)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            voicePicker
                .padding(.top, 2)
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
            .disabled(!model.canSwitchPlaybackMode)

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
                .disabled(model.isPlaybackPreparing)
                .opacity(model.isPlaybackPreparing ? 0.5 : 1)

                VStack(alignment: .leading, spacing: 3) {
                    Text(statusLine)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text("\(TimeText.clock(model.playbackTime)) / \(TimeText.clock(model.playbackDuration))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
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

    private var statusLine: String {
        if model.isPlaybackPreparing { return "Rendering guitar audio…" }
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
