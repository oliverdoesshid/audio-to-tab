import SwiftUI
import UIKit

@MainActor
struct TunerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppModel.self) private var model
    @State private var tuner: GuitarTuner
    @State private var referenceTone = ReferenceTonePlayer()
    @State private var referenceSession = 0
    @State private var referenceError: String?
    @State private var editingCustomTuning: CustomTuning?

    init(context: TunerContext = .free) {
        _tuner = State(initialValue: GuitarTuner(context: context))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    header
                    if tuner.isStandardOnly {
                        capoNotice
                    }
                    readout
                    gauge
                    signalMeter
                    statusNotice
                    stringPicker
                    referenceControl
                    privacyNote
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 24)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Tuner")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                // The tuner owns the microphone while it is open. If a result's
                // transport was still running behind the sheet, stop it first.
                model.stopPlayback()
                await tuner.start()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    if !referenceTone.isPlaying {
                        referenceSession &+= 1
                        restartTuner(after: referenceSession)
                    }
                } else {
                    stopReference(restartTuner: false)
                    tuner.stop()
                }
            }
            .onDisappear {
                stopReference(restartTuner: false)
                tuner.stop()
            }
            .sheet(item: $editingCustomTuning) { tuning in
                CustomTuningEditor(
                    tuning: tuning,
                    canDelete: tuner.customTunings.contains { $0.id == tuning.id },
                    nameIsAvailable: { name in
                        tuner.isNameAvailable(name, excluding: tuning.id)
                    },
                    onSave: { saved in
                        guard tuner.saveCustomTuning(saved) else { return false }
                        editingCustomTuning = nil
                        return true
                    },
                    onDelete: {
                        tuner.deleteCustomTuning(tuning)
                        editingCustomTuning = nil
                    }
                )
            }
        }
    }

    // MARK: - Sections

    private var header: some View {
        VStack(spacing: 6) {
            if tuner.isStandardOnly {
                standardTuningLabel
            } else {
                Menu {
                ForEach(GuitarTuningPreset.allCases) { preset in
                    Button {
                        tuner.selectTuning(preset)
                    } label: {
                        if tuner.isSelected(.preset(preset)) {
                            Label(preset.title, systemImage: "checkmark")
                        } else {
                            Text(preset.title)
                        }
                    }
                }
                if !tuner.customTunings.isEmpty {
                    Divider()
                    ForEach(tuner.customTunings) { custom in
                        Button {
                            tuner.selectTuning(.custom(custom))
                        } label: {
                            if tuner.isSelected(.custom(custom)) {
                                Label(custom.name, systemImage: "checkmark")
                            } else {
                                Text(custom.name)
                            }
                        }
                    }
                }
                Divider()
                Button {
                    editingCustomTuning = CustomTuning.newDraft()
                } label: {
                    Label("New custom tuning…", systemImage: "plus")
                }
                if let custom = tuner.currentCustomTuning {
                    Button {
                        editingCustomTuning = custom
                    } label: {
                        Label("Edit \(custom.name)…", systemImage: "pencil")
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(tuner.tuning.title)
                        .font(.headline)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    Color(uiColor: .secondarySystemGroupedBackground),
                    in: Capsule()
                )
            }
            .accessibilityLabel("Tuning")
            .accessibilityValue(tuner.title)
            .accessibilityHint("Choose a preset or a custom tuning")
            .disabled(referenceTone.isPlaying)
            }

            Text("\(tuner.notesLine) · A4 = 440 Hz")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var standardTuningLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: "tuningfork")
                .font(.caption.weight(.semibold))
            Text(tuner.title)
                .font(.headline)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: Capsule()
        )
        .accessibilityLabel("Tuning")
        .accessibilityValue(tuner.title)
        .accessibilityHint("Standard tuning from this tab")
    }

    /// The tab context is fixed to standard tuning. The card makes the capo
    /// explicit and gives two ways out: retarget the tuner to open strings, or
    /// remove the capo from the tab itself.
    private var capoNotice: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "guitars")
                    .font(.caption.weight(.semibold))
                Text(tuner.capo > 0
                     ? "Capo \(tuner.capo) · sounding pitch"
                     : (tuner.tabCapo > 0
                        ? "Open strings · tab capo \(tuner.tabCapo)"
                        : "Open strings · standard tuning"))
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                if tuner.capo > 0 {
                    Button("Tune open strings") {
                        tuner.setCapo(0)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(referenceTone.isPlaying)
                } else if tuner.tabCapo > 0 {
                    Button("Tune at capo \(tuner.tabCapo)") {
                        tuner.setCapo(tuner.tabCapo)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(referenceTone.isPlaying)
                }
            }

            Text(capoHint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if tuner.tabCapo > 0 {
                Button("Remove capo from this tab") {
                    tuner.removeTabCapo()
                    model.setCapo(0)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(referenceTone.isPlaying)
                .accessibilityHint("Rebuilds this tab at no capo and retargets the tuner to open strings")
            }
        }
        .padding(14)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 16)
        )
    }

    private var capoHint: String {
        if tuner.capo > 0 {
            return "Standard tuning only. Targets are the tab's sounding pitches at the capo. Tune open strings without changing the tab, or remove the capo if the tab should match open strings."
        }
        if tuner.tabCapo > 0 {
            return "Standard tuning only. Open strings are shown, but the tab is still at capo \(tuner.tabCapo). Tune at the capo to match it, or remove the capo from the tab."
        }
        return "Standard tuning only. This tab has no capo, so the open strings are the tab's targets."
    }

    private var readout: some View {
        VStack(spacing: 5) {
            if let target = tuner.targetString {
                Text(target.note)
                    .font(.system(size: 92, weight: .bold, design: .rounded))
                    .foregroundStyle(tuner.isInTune ? Color.green : Color.primary)
                    .contentTransition(.numericText())
                Text("String \(target.number) · \(target.displayName)")
                    .font(.headline)
            } else {
                Text("—")
                    .font(.system(size: 92, weight: .bold, design: .rounded))
                    .foregroundStyle(.tertiary)
                Text("Play a string")
                    .font(.headline)
            }

            if let note = tuner.detectedNote, let reading = tuner.reading {
                Text("Detected \(note.label) · \(reading.frequency, specifier: "%.1f") Hz")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else if tuner.state == .running {
                Text("Listening…")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(minHeight: 150)
        .animation(.easeOut(duration: 0.16), value: tuner.targetString)
    }

    private var gauge: some View {
        VStack(spacing: 8) {
            GeometryReader { proxy in
                let width = proxy.size.width
                let clamped = max(-50, min(50, tuner.cents ?? 0))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.15))
                        .frame(height: 12)

                    Rectangle()
                        .fill(Color.green.opacity(0.18))
                        .frame(width: width * 0.10, height: 12)
                        .offset(x: width * 0.45)

                    Rectangle()
                        .fill(Color.secondary.opacity(0.5))
                        .frame(width: 1, height: 22)
                        .offset(x: width / 2 - 0.5)

                    if tuner.cents != nil {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(tuner.isInTune ? Color.green : Color.orange)
                            .frame(width: 4, height: 28)
                            .offset(x: width * ((clamped + 50) / 100) - 2)
                    }
                }
                .frame(height: 28)
                .animation(.easeOut(duration: 0.12), value: tuner.cents)
            }
            .frame(height: 28)

            HStack {
                Text("♭")
                Spacer()
                Text("In tune")
                    .foregroundStyle(tuner.isInTune ? Color.green : Color.secondary)
                Spacer()
                Text("♯")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                if let cents = tuner.cents {
                    Image(systemName: tuner.isInTune
                          ? "checkmark.circle.fill"
                          : (cents < 0 ? "arrow.up.circle.fill" : "arrow.down.circle.fill"))
                    Text(tuner.isInTune ? "In tune" : (cents < 0 ? "Tune up" : "Tune down"))
                    Text("\(cents, specifier: "%+.0f") cents")
                        .foregroundStyle(.secondary)
                } else if let target = tuner.targetString {
                    Text("Play the \(target.note) string")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(tuner.isInTune ? Color.green : Color.orange)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private var signalMeter: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("SIGNAL")
                Spacer()
                Text(signalLabel)
                    .foregroundStyle(.secondary)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .kerning(0.6)

            ProgressView(value: tuner.level)
                .progressViewStyle(.linear)
                .tint(tuner.level > 0.02 ? Color.accentColor : Color.secondary)
                .accessibilityLabel("Input signal")
                .accessibilityValue(signalLabel)
        }
        .padding(.horizontal, 4)
    }

    private var signalLabel: String {
        guard tuner.isRunning else { return "Idle" }
        return tuner.level > 0.02 ? "Live" : "No signal"
    }

    @ViewBuilder
    private var statusNotice: some View {
        switch tuner.state {
        case .starting:
            HStack(spacing: 10) {
                ProgressView()
                Text("Opening the microphone…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        case .denied:
            noticeCard(
                icon: "mic.slash",
                message: "Microphone access is off for this app."
            ) {
                Button("Open Settings") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    openURL(url)
                }
                .buttonStyle(.bordered)
            }

        case .failed(let message):
            noticeCard(icon: "exclamationmark.triangle", message: message) {
                Button("Try again") {
                    retryTuner()
                }
                .buttonStyle(.bordered)
                .disabled(referenceTone.isPlaying)
            }

        case .idle, .running:
            EmptyView()
        }
    }

    private func noticeCard<Actions: View>(
        icon: String,
        message: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(message, systemImage: icon)
                .font(.footnote)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            actions()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
    }

    private var stringPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("STRINGS")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .kerning(0.8)
                Spacer()
                Button {
                    tuner.select(nil)
                } label: {
                    Text("Auto")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            tuner.selectedString == nil ? Color.accentColor.opacity(0.16) : Color.clear,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .foregroundStyle(tuner.selectedString == nil ? Color.accentColor : Color.secondary)
                .accessibilityLabel("Automatic string detection")
                .disabled(referenceTone.isPlaying)
            }

            HStack(spacing: 6) {
                ForEach(tuner.strings) { string in
                    Button {
                        tuner.select(string)
                    } label: {
                        VStack(spacing: 2) {
                            Text("\(string.number)")
                                .font(.caption2.weight(.semibold))
                            Text(string.note)
                                .font(.headline.weight(.bold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            tuner.isTarget(string)
                                ? Color.accentColor
                                : Color(uiColor: .tertiarySystemFill),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                        .foregroundStyle(tuner.isTarget(string) ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("String \(string.number), \(string.displayName)")
                    .disabled(referenceTone.isPlaying)
                }
            }
        }
    }

    private var referenceControl: some View {
        VStack(alignment: .leading, spacing: 8) {
            referenceAction

            if let referenceError {
                Text(referenceError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(referenceHint)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var referenceAction: some View {
        if referenceTone.isPlaying {
            Button {
                stopReference(restartTuner: true)
            } label: {
                referenceButtonLabel(
                    title: referenceButtonTitle,
                    subtitle: "Reference playing",
                    trailing: referenceTone.playingString?.label
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop reference tone")
            .accessibilityHint(referenceHint)
        } else if let string = referenceString {
            Button {
                playReference(string)
            } label: {
                referenceButtonLabel(
                    title: "Play \(string.label) reference",
                    subtitle: referenceRestartSubtitle,
                    trailing: string.label
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play \(string.label) reference tone")
            .accessibilityHint(referenceHint)
        } else {
            // Auto has not heard a string yet. Offer the reference notes
            // without changing the automatic selection mode.
            Menu {
                ForEach(tuner.strings) { string in
                    Button {
                        playReference(string)
                    } label: {
                        Text("Play \(string.label) reference")
                    }
                }
            } label: {
                referenceButtonLabel(
                    title: "Choose reference string",
                    subtitle: "Auto stays on",
                    trailing: nil
                )
            }
            .accessibilityLabel("Choose reference string")
            .accessibilityHint("Play a reference without changing the automatic string selection.")
        }
    }

    private func referenceButtonLabel(
        title: String,
        subtitle: String,
        trailing: String?
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: referenceTone.isPlaying
                  ? "stop.fill"
                  : "speaker.wave.2.fill")
                .font(.headline)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            if let trailing {
                Text(trailing)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .contentShape(RoundedRectangle(cornerRadius: 12))
    }

    /// The reference tone follows the gauge's resolved target: a manual pick or
    /// Auto's locked string. It never switches the player into manual mode;
    /// with no target, the menu offers every string without changing that mode.
    private var referenceString: GuitarString? {
        tuner.referenceString
    }

    private var referenceButtonTitle: String {
        if let playing = referenceTone.playingString, referenceTone.isPlaying {
            return "Stop \(playing.label) reference"
        }
        return "Play reference tone"
    }

    private var referenceRestartSubtitle: String {
        switch tuner.state {
        case .denied:
            return "Microphone access is off"
        case .failed:
            return "Microphone is stopped"
        case .starting, .idle, .running:
            return "Microphone resumes after"
        }
    }

    private var referenceHint: String {
        if referenceTone.isPlaying {
            return "The microphone is off while the reference plays."
        }
        if let string = referenceString {
            if tuner.selectedString == nil {
                return "Auto is using \(string.label). Pick a string for a different reference."
            }
            switch tuner.state {
            case .denied:
                return "The reference plays without the microphone; access is off."
            case .failed:
                return "The reference plays without the microphone; use Try again afterward."
            case .starting, .idle, .running:
                return "The microphone restarts after the tone."
            }
        }
        if case .denied = tuner.state {
            return "Choose any string for a reference; Auto stays on and no microphone is used."
        }
        return "Choose any string for a reference; Auto stays on."
    }

    private func playReference(_ string: GuitarString) {
        referenceSession &+= 1
        let session = referenceSession
        referenceError = nil
        // Stop the input engine before the speaker starts. Otherwise the
        // detector can hear the reference and report it back as a string.
        tuner.stop()

        do {
            try referenceTone.play(string) {
                restartTuner(after: session)
            }
        } catch {
            referenceError = "The reference tone couldn't start. Try again."
            restartTuner(after: session)
        }
    }

    private func stopReference(restartTuner: Bool) {
        referenceSession &+= 1
        let session = referenceSession
        referenceTone.stop()
        if restartTuner, scenePhase == .active {
            self.restartTuner(after: session)
        }
    }

    /// Every microphone restart goes through this check. A queued start from
    /// Stop, a tone completion or a scene change must not reopen the input
    /// after a newer tone, another stop, or the sheet's dismissal.
    private func restartTuner(after session: Int) {
        Task { @MainActor in
            guard session == referenceSession else { return }
            await tuner.start()
        }
    }

    private func retryTuner() {
        guard !referenceTone.isPlaying else { return }
        referenceSession &+= 1
        restartTuner(after: referenceSession)
    }

    private var privacyNote: some View {
        Text("The tuner listens to the microphone only while this screen is open. The microphone pauses while a reference tone plays. It does not record, save or upload audio.")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Six note pickers and a name. Saving goes through `GuitarTuner`, which trims
/// the name, validates the six supported pitches and persists the result. The
/// tab arranger is intentionally not involved: custom tunings are tuner-only.
private struct CustomTuningEditor: View {
    let tuning: CustomTuning
    let canDelete: Bool
    let nameIsAvailable: (String) -> Bool
    let onSave: (CustomTuning) -> Bool
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var pitches: [TuningPitch]
    @State private var showsDeleteConfirmation = false
    @State private var saveFailed = false

    init(
        tuning: CustomTuning,
        canDelete: Bool,
        nameIsAvailable: @escaping (String) -> Bool,
        onSave: @escaping (CustomTuning) -> Bool,
        onDelete: @escaping () -> Void
    ) {
        self.tuning = tuning
        self.canDelete = canDelete
        self.nameIsAvailable = nameIsAvailable
        self.onSave = onSave
        self.onDelete = onDelete
        _name = State(initialValue: tuning.name)
        _pitches = State(initialValue: tuning.pitches)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Tuning name", text: $name)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                }

                Section {
                    ForEach(0..<6, id: \.self) { index in
                        Picker("String \(6 - index)", selection: $pitches[index]) {
                            ForEach(TuningPitch.supportedPitches, id: \.self) { pitch in
                                Text(pitch.label).tag(pitch)
                            }
                        }
                    }
                } header: {
                    Text("Strings")
                } footer: {
                    Text("Low string first. This affects the tuner only; tabs keep standard tuning.")
                }

                Section {
                    Text(draft.notesLine.isEmpty ? "—" : draft.notesLine)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                    if let validationMessage {
                        Text(validationMessage)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    if saveFailed {
                        Text("The tuning could not be saved.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                if canDelete {
                    Section {
                        Button("Delete tuning", role: .destructive) {
                            showsDeleteConfirmation = true
                        }
                    }
                }
            }
            .navigationTitle(tuning.name.isEmpty ? "New tuning" : "Edit tuning")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saveFailed = false
                        if onSave(draft) {
                            dismiss()
                        } else {
                            saveFailed = true
                        }
                    }
                    .disabled(validationMessage != nil)
                }
            }
            .confirmationDialog(
                "Delete \(tuning.name)?",
                isPresented: $showsDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    onDelete()
                    dismiss()
                }
            }
        }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var draft: CustomTuning {
        CustomTuning(id: tuning.id, name: trimmedName, pitches: pitches)
    }

    private var validationMessage: String? {
        if trimmedName.isEmpty { return "Give the tuning a name." }
        if trimmedName.count > 40 { return "Use 40 characters or fewer." }
        if !nameIsAvailable(trimmedName) { return "That name is already used." }
        if !draft.isValid {
            return "Keep every string between 55 and 400 Hz (A1–G4)."
        }
        return nil
    }
}
