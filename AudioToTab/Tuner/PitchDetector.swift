import Foundation

/// One pitch estimate from the microphone.
struct TunerReading: Equatable, Sendable {
    let frequency: Double
    /// YIN's confidence in the period, from 0 (aperiodic) to 1 (clean).
    let confidence: Double

    init(frequency: Double, confidence: Double) {
        self.frequency = frequency
        self.confidence = confidence
    }
}

/// One open string in a guitar tuning.
struct GuitarString: Identifiable, Hashable, Sendable {
    /// 6 is the lowest-pitched physical string and 1 is the highest.
    let number: Int
    let note: String
    let octave: Int
    let frequency: Double

    var id: Int { number }

    /// The scientific pitch label, such as `E2`.
    var label: String { "\(note)\(octave)" }

    var displayName: String {
        switch number {
        case 6: return "Low \(note)"
        case 1: return "High \(note)"
        default: return note
        }
    }
}

/// A chromatic note name and how far the detected pitch is from it.
struct TuningNote: Equatable, Sendable {
    let name: String
    let octave: Int
    let cents: Double

    var label: String { "\(name)\(octave)" }
}

enum GuitarTuning {
    /// Standard tuning, low string first. Frequencies use A4 = 440 Hz.
    static let standard: [GuitarString] = [
        GuitarString(number: 6, note: "E", octave: 2, frequency: 82.406_889_228_217_5),
        GuitarString(number: 5, note: "A", octave: 2, frequency: 110.0),
        GuitarString(number: 4, note: "D", octave: 3, frequency: 146.832_383_958_703_8),
        GuitarString(number: 3, note: "G", octave: 3, frequency: 195.997_717_990_874_6),
        GuitarString(number: 2, note: "B", octave: 3, frequency: 246.941_650_628_062),
        GuitarString(number: 1, note: "E", octave: 4, frequency: 329.627_556_912_869_9)
    ]

    /// Drop D: the low E is lowered a whole step to D; the other five strings
    /// deliberately reuse the standard array so they cannot drift apart.
    static let dropD: [GuitarString] = {
        var strings = standard
        strings[0] = GuitarString(number: 6, note: "D", octave: 2, frequency: frequency(midi: 38))
        return strings
    }()

    /// Every string one semitone below standard (E-flat standard).
    static let halfStepDown: [GuitarString] = [
        GuitarString(number: 6, note: "E♭", octave: 2, frequency: frequency(midi: 39)),
        GuitarString(number: 5, note: "A♭", octave: 2, frequency: frequency(midi: 44)),
        GuitarString(number: 4, note: "D♭", octave: 3, frequency: frequency(midi: 49)),
        GuitarString(number: 3, note: "G♭", octave: 3, frequency: frequency(midi: 54)),
        GuitarString(number: 2, note: "B♭", octave: 3, frequency: frequency(midi: 58)),
        GuitarString(number: 1, note: "E♭", octave: 4, frequency: frequency(midi: 63))
    ]

    /// Maps the note spellings used by the presets and the custom editor to a
    /// chromatic pitch class. Both sharp and flat names are accepted so stored
    /// custom tunings keep their original spelling.
    static func pitchClass(for note: String) -> Int? {
        switch note {
        case "C": return 0
        case "C♯", "D♭", "C#", "Db": return 1
        case "D": return 2
        case "D♯", "E♭", "D#", "Eb": return 3
        case "E": return 4
        case "F": return 5
        case "F♯", "G♭", "F#", "Gb": return 6
        case "G": return 7
        case "G♯", "A♭", "G#", "Ab": return 8
        case "A": return 9
        case "A♯", "B♭", "A#", "Bb": return 10
        case "B": return 11
        default: return nil
        }
    }

    static func frequency(midi: Int) -> Double {
        440 * pow(2, Double(midi - 69) / 12)
    }

    /// Positive means sharp, negative means flat.
    static func cents(from frequency: Double, to target: Double) -> Double {
        guard frequency.isFinite, target.isFinite, frequency > 0, target > 0 else {
            return .infinity
        }
        return 1_200 * log2(frequency / target)
    }

    static func closestString(
        to frequency: Double,
        in strings: [GuitarString] = standard
    ) -> GuitarString? {
        guard frequency.isFinite, frequency > 0 else { return nil }
        return strings.min {
            abs(cents(from: frequency, to: $0.frequency))
                < abs(cents(from: frequency, to: $1.frequency))
        }
    }

    static func note(for frequency: Double, preferFlats: Bool = false) -> TuningNote? {
        guard frequency.isFinite, frequency > 0 else { return nil }
        let midi = 69 + 12 * log2(frequency / 440)
        guard midi.isFinite else { return nil }

        let nearest = Int(midi.rounded())
        let sharpNames = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
        let flatNames = ["C", "D♭", "D", "E♭", "E", "F", "G♭", "G", "A♭", "A", "B♭", "B"]
        let names = preferFlats ? flatNames : sharpNames
        let pitchClass = ((nearest % 12) + 12) % 12
        return TuningNote(
            name: names[pitchClass],
            octave: nearest / 12 - 1,
            cents: (midi - Double(nearest)) * 100
        )
    }
}

/// Keeps the automatic string target on the string being tuned while the
/// player is close to it, and only follows a different string after the new
/// target has been clearly closer for two consecutive readings. A single
/// harmonic or noisy buffer can therefore move the needle without moving the
/// target.
struct AutoTargetLock: Equatable, Sendable {
    /// How much closer another string must be before it can become the target.
    static let switchMarginCents = 15.0
    /// Consecutive readings required for a challenger to take over.
    static let requiredChallengerReadings = 2

    private(set) var selectedNumber: Int?
    private var challengerNumber: Int?
    private var challengerReadings = 0

    mutating func reset() {
        selectedNumber = nil
        discardChallenger()
    }

    /// A frame with no usable pitch breaks the consecutive-reading sequence,
    /// but the selected target should survive the brief silence. Clear only
    /// the challenger, not the lock.
    mutating func discardChallenger() {
        challengerNumber = nil
        challengerReadings = 0
    }

    /// The currently locked target, if this tuning still contains that string.
    func target(in strings: [GuitarString]) -> GuitarString? {
        guard let selectedNumber else { return nil }
        return strings.first { $0.number == selectedNumber }
    }

    /// Feeds one fresh reading into the lock. The first reading chooses the
    /// nearest string; subsequent readings keep that choice until another
    /// string is both closer by the hysteresis margin and stable for two
    /// readings. Returns the target to display after this reading.
    @discardableResult
    mutating func update(frequency: Double, strings: [GuitarString]) -> GuitarString? {
        guard let closest = GuitarTuning.closestString(to: frequency, in: strings) else {
            return target(in: strings)
        }
        guard let selected = target(in: strings) else {
            selectedNumber = closest.number
            discardChallenger()
            return closest
        }

        if closest.number == selected.number {
            discardChallenger()
            return selected
        }

        let currentCents = abs(GuitarTuning.cents(from: frequency, to: selected.frequency))
        let challengerCents = abs(GuitarTuning.cents(from: frequency, to: closest.frequency))
        guard challengerCents + Self.switchMarginCents < currentCents else {
            discardChallenger()
            return selected
        }

        if challengerNumber == closest.number {
            challengerReadings += 1
        } else {
            challengerNumber = closest.number
            challengerReadings = 1
        }

        guard challengerReadings >= Self.requiredChallengerReadings else {
            return selected
        }

        selectedNumber = closest.number
        discardChallenger()
        return closest
    }
}

/// Resolves the string the tuner should display. A valid manual choice always
/// wins; otherwise the automatic target comes only from the lock, so there is
/// no second nearest-string path that can briefly flip the gauge or reference.
enum TunerTargetResolver {
    static func target(
        manualNumber: Int?,
        autoTarget: AutoTargetLock,
        strings: [GuitarString]
    ) -> GuitarString? {
        if let manualNumber,
           let manual = strings.first(where: { $0.number == manualNumber }) {
            return manual
        }
        return autoTarget.target(in: strings)
    }
}

/// The pure target-selection state behind the tuner screen. It owns the manual
/// pick and the Auto lock, so the gauge cents, the highlighted string and the
/// reference tone all read one resolved target and cannot disagree.
struct TunerTargetState: Equatable, Sendable {
    /// `nil` means automatic string selection.
    private(set) var manualNumber: Int?
    private(set) var autoTarget = AutoTargetLock()

    var isAutomatic: Bool { manualNumber == nil }

    func target(in strings: [GuitarString]) -> GuitarString? {
        TunerTargetResolver.target(
            manualNumber: manualNumber,
            autoTarget: autoTarget,
            strings: strings
        )
    }

    /// The reference tone deliberately plays the same target the gauge measures:
    /// the manual pick or the locked Auto string. There is no separate guess.
    func referenceString(in strings: [GuitarString]) -> GuitarString? {
        target(in: strings)
    }

    /// Positive is sharp, negative is flat, measured only against the resolved
    /// target. `nil` until both a pitch and a target exist.
    func cents(for reading: TunerReading?, in strings: [GuitarString]) -> Double? {
        guard let reading, let target = target(in: strings) else { return nil }
        return GuitarTuning.cents(from: reading.frequency, to: target.frequency)
    }

    func isTarget(_ string: GuitarString, in strings: [GuitarString]) -> Bool {
        target(in: strings)?.number == string.number
    }

    /// A manual pick wins until Auto is selected again.
    mutating func select(_ stringNumber: Int?) {
        manualNumber = stringNumber
    }

    /// Feeds a fresh Auto reading into the lock. A manual pick is unaffected.
    mutating func observe(frequency: Double, strings: [GuitarString]) {
        guard isAutomatic else { return }
        autoTarget.update(frequency: frequency, strings: strings)
    }

    /// A silent or low-confidence frame breaks the challenger sequence but
    /// keeps the selected target.
    mutating func discardChallenger() {
        autoTarget.discardChallenger()
    }

    /// Drops the Auto lock without clearing a manual pick.
    mutating func resetAuto() {
        autoTarget.reset()
    }
}

/// Checks the detected period against the lower and upper octave using a
/// direct spectral magnitude. YIN can lock onto a strong second harmonic when
/// the fundamental is weak; if a real lower-octave component is present, it is
/// the better fundamental. The reverse check promotes a subharmonic only when
/// the candidate itself has almost no energy.
enum HarmonicGuard {
    static let lowerOctaveSupportRatio = 0.10
    static let upperOctaveSupportRatio = 0.10

    static func correctedFrequency(
        _ frequency: Double,
        samples: [Double],
        sampleRate: Double,
        minimumFrequency: Double,
        maximumFrequency: Double
    ) -> Double {
        guard frequency.isFinite, frequency > 0,
              sampleRate.isFinite, sampleRate > 0,
              minimumFrequency.isFinite, minimumFrequency > 0,
              maximumFrequency.isFinite, maximumFrequency > minimumFrequency,
              !samples.isEmpty else {
            return frequency
        }

        let candidateMagnitude = magnitude(
            at: frequency,
            samples: samples,
            sampleRate: sampleRate
        )
        guard candidateMagnitude > 0 else { return frequency }

        let lower = frequency / 2
        if lower >= minimumFrequency, lower <= maximumFrequency {
            let lowerMagnitude = magnitude(
                at: lower,
                samples: samples,
                sampleRate: sampleRate
            )
            if lowerMagnitude >= candidateMagnitude * lowerOctaveSupportRatio {
                return lower
            }
        }

        let upper = frequency * 2
        if upper <= maximumFrequency {
            let upperMagnitude = magnitude(
                at: upper,
                samples: samples,
                sampleRate: sampleRate
            )
            if candidateMagnitude < upperMagnitude * upperOctaveSupportRatio {
                return upper
            }
        }

        return frequency
    }

    private static func magnitude(
        at frequency: Double,
        samples: [Double],
        sampleRate: Double
    ) -> Double {
        guard frequency.isFinite, frequency > 0,
              sampleRate.isFinite, sampleRate > 0 else {
            return 0
        }
        let omega = 2 * Double.pi * frequency / sampleRate
        var real = 0.0
        var imaginary = 0.0
        for (index, sample) in samples.enumerated() {
            let phase = omega * Double(index)
            real += sample * cos(phase)
            imaginary -= sample * sin(phase)
        }
        return sqrt(real * real + imaginary * imaginary) / Double(samples.count)
    }
}

/// The tunings offered by the live tuner. Keep the order deliberate: the menu
/// starts with standard and then adds the common low-string and down-tuned
/// presets.
enum GuitarTuningPreset: String, CaseIterable, Identifiable, Sendable {
    case standard
    case dropD
    case halfStepDown

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "Standard"
        case .dropD: return "Drop D"
        case .halfStepDown: return "Half-step down"
        }
    }

    var strings: [GuitarString] {
        switch self {
        case .standard: return GuitarTuning.standard
        case .dropD: return GuitarTuning.dropD
        case .halfStepDown: return GuitarTuning.halfStepDown
        }
    }

    /// Low string first, for the compact reference line under the menu.
    var notesLine: String {
        strings.map(\.note).joined(separator: " ")
    }

    /// Half-step down names its open strings with flats, so the small detected
    /// note should use the same spelling as the big target note.
    var prefersFlats: Bool { self == .halfStepDown }

    func string(number: Int) -> GuitarString? {
        strings.first { $0.number == number }
    }
}

/// How a tuner was opened. The normal tuner is free to load presets and custom
/// tunings; a tuner opened from a result is standard-tuning only and carries the
/// tab's capo so every target is the pitch that actually sounds at the capo.
struct TunerContext: Equatable, Sendable {
    // Mirrors TabArrangementLimits.maximumCapo. The pure tuner test target does
    // not compile the tab model, so this small value is kept local; the source
    // check asserts the two values stay aligned.
    static let maximumCapo = 12

    let capo: Int
    let isStandardOnly: Bool

    static let free = TunerContext(capo: 0, isStandardOnly: false)

    static func tab(capo: Int) -> TunerContext {
        TunerContext(
            capo: min(max(capo, 0), maximumCapo),
            isStandardOnly: true
        )
    }
}

/// The string targets for a capo. Plucking a standard-tuned string at capo N
/// sounds N semitones above its open pitch, which is the pitch the tab reader
/// needs to match. The helper stays pure so the capo targets can be tested
/// without a microphone.
enum TunerTarget {
    static func strings(_ strings: [GuitarString], capo: Int) -> [GuitarString] {
        guard capo > 0 else { return strings }
        let ratio = pow(2.0, Double(capo) / 12.0)
        return strings.map { string in
            let frequency = string.frequency * ratio
            guard let note = GuitarTuning.note(for: frequency) else { return string }
            return GuitarString(
                number: string.number,
                note: note.name,
                octave: note.octave,
                frequency: frequency
            )
        }
    }

    /// A high capo can put the top strings above the normal tuner ceiling. The
    /// tab context raises the detector's upper bound just enough to hear those
    /// targets; the free tuner keeps its documented 55–400 Hz range.
    static func maximumDetectionFrequency(for strings: [GuitarString]) -> Double {
        let highest = strings.map(\.frequency).max() ?? 0
        guard highest > PitchDetector.maximumSupportedFrequency else {
            return PitchDetector.maximumSupportedFrequency
        }
        return highest * 1.1
    }
}

/// One editable pitch in a custom tuning, low string first.
struct TuningPitch: Codable, Hashable, Sendable {
    var note: String
    var octave: Int

    /// Sharp and flat spellings offered by the custom-tuning editor. Both
    /// enharmonic names are listed so a tuning can be authored with the same
    /// spelling the player uses, rather than silently converting it.
    static let noteNames = [
        "C", "C♯", "D♭", "D", "D♯", "E♭", "E",
        "F", "F♯", "G♭", "G", "G♯", "A♭", "A", "A♯", "B♭", "B"
    ]

    var label: String { "\(note)\(octave)" }

    var midi: Int? {
        guard let pitchClass = GuitarTuning.pitchClass(for: note) else { return nil }
        return 12 * (octave + 1) + pitchClass
    }

    var frequency: Double? {
        guard let midi else { return nil }
        return GuitarTuning.frequency(midi: midi)
    }

    var isSupported: Bool {
        guard let frequency else { return false }
        return frequency >= PitchDetector.minimumSupportedFrequency
            && frequency <= PitchDetector.maximumSupportedFrequency
    }

    /// Every note the custom editor can offer, low to high. The range is the
    /// same one the detector searches, so a stored custom tuning can never
    /// contain a target the tuner cannot hear.
    static let supportedPitches: [TuningPitch] = {
        let pitches = (1...4).flatMap { octave in
            noteNames.compactMap { note -> TuningPitch? in
                let pitch = TuningPitch(note: note, octave: octave)
                return pitch.isSupported ? pitch : nil
            }
        }
        return pitches.sorted {
            let left = $0.midi ?? 0
            let right = $1.midi ?? 0
            if left == right { return $0.note < $1.note }
            return left < right
        }
    }()
}

/// A user-defined six-string tuning. These are live-tuner targets only; the
/// tab arranger keeps its standard `Fretboard` and is deliberately untouched.
struct CustomTuning: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    var name: String
    /// Low string first, exactly six entries for a valid tuning.
    var pitches: [TuningPitch]

    init(id: UUID = UUID(), name: String, pitches: [TuningPitch]) {
        self.id = id
        self.name = name
        self.pitches = pitches
    }

    var strings: [GuitarString] {
        pitches.enumerated().compactMap { index, pitch in
            guard let frequency = pitch.frequency else { return nil }
            return GuitarString(
                number: 6 - index,
                note: pitch.note,
                octave: pitch.octave,
                frequency: frequency
            )
        }
    }

    var notesLine: String { pitches.map(\.label).joined(separator: " ") }

    var prefersFlats: Bool { pitches.contains { $0.note.contains("♭") } }

    var isValid: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty
            && trimmed.count <= 40
            && pitches.count == 6
            && pitches.allSatisfy { $0.isSupported }
    }

    func normalized() -> CustomTuning? {
        guard isValid else { return nil }
        var copy = self
        copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return copy
    }

    /// A new editor draft starts from standard tuning, so the six pickers are
    /// always populated and every note is inside the detector range.
    static func newDraft() -> CustomTuning {
        CustomTuning(
            name: "",
            pitches: GuitarTuning.standard.map { TuningPitch(note: $0.note, octave: $0.octave) }
        )
    }
}

/// The tuner's active target, either a built-in preset or a persisted custom
/// tuning. The storage ID is stable across launches.
enum TuningSelection: Hashable, Identifiable, Sendable {
    case preset(GuitarTuningPreset)
    case custom(CustomTuning)

    var id: String {
        switch self {
        case .preset(let preset): return "preset.\(preset.rawValue)"
        case .custom(let custom): return "custom.\(custom.id.uuidString)"
        }
    }

    var title: String {
        switch self {
        case .preset(let preset): return preset.title
        case .custom(let custom): return custom.name
        }
    }

    var strings: [GuitarString] {
        switch self {
        case .preset(let preset): return preset.strings
        case .custom(let custom): return custom.strings
        }
    }

    var notesLine: String {
        switch self {
        case .preset(let preset): return preset.notesLine
        case .custom(let custom): return custom.notesLine
        }
    }

    var prefersFlats: Bool {
        switch self {
        case .preset(let preset): return preset.prefersFlats
        case .custom(let custom): return custom.prefersFlats
        }
    }

    func string(number: Int) -> GuitarString? {
        strings.first { $0.number == number }
    }

    init?(storageID: String, customTunings: [CustomTuning]) {
        if storageID.hasPrefix("preset.") {
            let raw = String(storageID.dropFirst("preset.".count))
            guard let preset = GuitarTuningPreset(rawValue: raw) else { return nil }
            self = .preset(preset)
        } else if storageID.hasPrefix("custom.") {
            let raw = String(storageID.dropFirst("custom.".count))
            guard let id = UUID(uuidString: raw),
                  let custom = customTunings.first(where: { $0.id == id }) else {
                return nil
            }
            self = .custom(custom)
        } else {
            return nil
        }
    }
}

/// Small JSON store for custom tunings and the last active tuning. It is a
/// value type over an injected `UserDefaults`, so the pure tuner test can use
/// a throwaway suite without touching the app's real preferences.
struct TuningLibrary {
    static let customTuningsKey = "AudioToTab.CustomTunings.v1"
    static let selectedTuningKey = "AudioToTab.SelectedTuning.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadCustomTunings() -> [CustomTuning] {
        guard let data = defaults.data(forKey: Self.customTuningsKey),
              let decoded = try? JSONDecoder().decode([CustomTuning].self, from: data) else {
            return []
        }
        var seenIDs = Set<UUID>()
        var seenNames = GuitarTuningPreset.allCases.map(\.title)
        return decoded.compactMap { tuning in
            guard let valid = tuning.normalized(),
                  seenIDs.insert(valid.id).inserted,
                  !seenNames.contains(where: {
                      $0.caseInsensitiveCompare(valid.name) == .orderedSame
                  }) else {
                return nil
            }
            seenNames.append(valid.name)
            return valid
        }
    }

    func saveCustomTunings(_ tunings: [CustomTuning]) {
        let valid = tunings.compactMap { $0.normalized() }
        guard let data = try? JSONEncoder().encode(valid) else { return }
        defaults.set(data, forKey: Self.customTuningsKey)
    }

    func loadSelection(customTunings: [CustomTuning]) -> TuningSelection? {
        guard let id = defaults.string(forKey: Self.selectedTuningKey) else { return nil }
        return TuningSelection(storageID: id, customTunings: customTunings)
    }

    func saveSelection(_ selection: TuningSelection) {
        defaults.set(selection.id, forKey: Self.selectedTuningKey)
    }

    /// Names are shared across the built-in menu and the custom list. Reserving
    /// the preset titles avoids two identical menu labels and an ambiguous
    /// checkmark. The rule is pure so CI can test it without a live tuner.
    static func isNameAvailable(
        _ name: String,
        in customTunings: [CustomTuning],
        excluding id: UUID? = nil
    ) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if GuitarTuningPreset.allCases.contains(where: {
            $0.title.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return false
        }
        return !customTunings.contains { other in
            other.id != id && other.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    /// Validates and upserts a definition. The saved value is returned so the
    /// caller selects exactly what was persisted, not its untrimmed draft.
    static func saving(
        _ custom: CustomTuning,
        in customTunings: [CustomTuning]
    ) -> (tunings: [CustomTuning], saved: CustomTuning)? {
        guard let valid = custom.normalized(),
              isNameAvailable(valid.name, in: customTunings, excluding: valid.id) else {
            return nil
        }
        var result = customTunings
        if let index = result.firstIndex(where: { $0.id == valid.id }) {
            result[index] = valid
        } else {
            result.append(valid)
        }
        return (result, valid)
    }

    static func removing(
        _ custom: CustomTuning,
        from customTunings: [CustomTuning]
    ) -> [CustomTuning] {
        customTunings.filter { $0.id != custom.id }
    }

    /// Deleting the active custom falls back to Standard; deleting any other
    /// tuning leaves the current selection alone.
    static func selectionAfterDeleting(
        _ custom: CustomTuning,
        selected: TuningSelection
    ) -> TuningSelection {
        guard case .custom(let active) = selected, active.id == custom.id else {
            return selected
        }
        return .preset(.standard)
    }
}

/// A small YIN detector tuned for the range of an open guitar string.
///
/// YIN is a useful fit here because it favours the fundamental over the
/// harmonics that dominate a plucked string's waveform. The detector is pure
/// and synchronous so the same code can run in CI without a microphone.
enum PitchDetector {
    /// The low floor is deliberate: Drop C's C2 is 65.4 Hz and Drop B's B1 is
    /// 61.7 Hz. 55 Hz leaves a little room below both while still rejecting
    /// room rumble. The high bound covers every preset and the custom editor's
    /// G4 ceiling.
    static let minimumSupportedFrequency = 55.0
    static let maximumSupportedFrequency = 400.0
    /// YIN confidence below this is treated as an unpitched/noisy frame. The
    /// existing 0.35 CMND cutoff maps to 0.65 confidence, so this preserves the
    /// detector's previous acceptance boundary while making the value explicit.
    static let minimumConfidence = 0.65

    /// The YIN cumulative-mean-normalized difference is an aperiodicity score;
    /// its complement is the confidence used by the tuner and tests.
    static func confidence(fromNormalizedDifference normalizedDifference: Double) -> Double {
        guard normalizedDifference.isFinite else { return 0 }
        return min(max(1 - normalizedDifference, 0), 1)
    }

    /// Raw input level for the meter. This deliberately does not depend on a
    /// pitch being found, so an unpitched but audible room still shows signal.
    static func signalLevel(samples: [Float]) -> Double {
        guard !samples.isEmpty else { return 0 }
        var energy = 0.0
        for sample in samples {
            let value = Double(sample)
            energy += value * value
        }
        return min(1, sqrt(energy / Double(samples.count)) * 10)
    }

    static func detect(
        samples: [Float],
        sampleRate: Double,
        minimumFrequency: Double = PitchDetector.minimumSupportedFrequency,
        maximumFrequency: Double = PitchDetector.maximumSupportedFrequency,
        minimumConfidence: Double = PitchDetector.minimumConfidence
    ) -> TunerReading? {
        guard sampleRate.isFinite, sampleRate > 0,
              minimumFrequency > 0, maximumFrequency > minimumFrequency,
              minimumConfidence > 0, minimumConfidence <= 1,
              samples.count >= 512 else {
            return nil
        }

        let count = samples.count
        var mean = 0.0
        for sample in samples {
            mean += Double(sample)
        }
        mean /= Double(count)

        var centered = [Double](repeating: 0, count: count)
        var energy = 0.0
        for index in 0..<count {
            let value = Double(samples[index]) - mean
            centered[index] = value
            energy += value * value
        }

        let rms = sqrt(energy / Double(count))
        // Below this the room noise and pickup hiss dominate the difference
        // function, and a "detected" note would just be the detector guessing.
        guard rms > 0.003 else { return nil }

        let minimumLag = max(2, Int(sampleRate / maximumFrequency))
        let maximumLag = min(count / 2, Int(sampleRate / minimumFrequency))
        let analysisCount = count - maximumLag
        guard maximumLag > minimumLag, analysisCount >= minimumLag * 2 else {
            return nil
        }

        var difference = [Double](repeating: 0, count: maximumLag + 1)
        for lag in 1...maximumLag {
            var sum = 0.0
            var index = 0
            while index < analysisCount {
                let delta = centered[index] - centered[index + lag]
                sum += delta * delta
                index += 1
            }
            difference[lag] = sum
        }

        // Cumulative mean normalized difference: the first strong dip is the
        // period, while later dips are multiples of it.
        var normalized = [Double](repeating: 1, count: maximumLag + 1)
        var running = 0.0
        for lag in 1...maximumLag {
            running += difference[lag]
            normalized[lag] = running > 0 ? difference[lag] * Double(lag) / running : 1
        }

        var candidate = -1
        var lag = minimumLag
        while lag <= maximumLag {
            if normalized[lag] < 0.20 {
                var valley = lag
                while valley + 1 <= maximumLag, normalized[valley + 1] < normalized[valley] {
                    valley += 1
                }
                candidate = valley
                break
            }
            lag += 1
        }

        if candidate < 0 {
            candidate = minimumLag
            var fallback = minimumLag + 1
            while fallback <= maximumLag {
                if normalized[fallback] < normalized[candidate] {
                    candidate = fallback
                }
                fallback += 1
            }
        }

        guard candidate >= minimumLag else { return nil }
        let confidence = confidence(fromNormalizedDifference: normalized[candidate])
        guard confidence >= minimumConfidence else { return nil }

        // Sub-sample interpolation keeps the cents readout from jumping in
        // whole-sample steps, which would be very audible at the low E.
        var refinedLag = Double(candidate)
        if candidate > 1, candidate < maximumLag {
            let before = normalized[candidate - 1]
            let at = normalized[candidate]
            let after = normalized[candidate + 1]
            let denominator = before - 2 * at + after
            if abs(denominator) > 1e-12 {
                let shift = 0.5 * (before - after) / denominator
                if abs(shift) <= 1 {
                    refinedLag += shift
                }
            }
        }

        let frequency = sampleRate / refinedLag
        guard frequency.isFinite,
              frequency >= minimumFrequency,
              frequency <= maximumFrequency else {
            return nil
        }

        let guardedFrequency = HarmonicGuard.correctedFrequency(
            frequency,
            samples: centered,
            sampleRate: sampleRate,
            minimumFrequency: minimumFrequency,
            maximumFrequency: maximumFrequency
        )
        guard guardedFrequency.isFinite,
              guardedFrequency >= minimumFrequency,
              guardedFrequency <= maximumFrequency else {
            return nil
        }

        return TunerReading(frequency: guardedFrequency, confidence: confidence)
    }
}
