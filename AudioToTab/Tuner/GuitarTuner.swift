import AVFoundation
import Foundation
import Observation

/// Opens the microphone and turns its input into a stable guitar-string reading.
///
/// The tap copies each buffer off the audio thread, then YIN runs in a detached
/// task so the render thread is never blocked by the detector. Only one analysis
/// is allowed at a time; extra buffers are dropped rather than building a backlog.
@MainActor
@Observable
final class GuitarTuner {
    enum State: Equatable {
        case idle
        case starting
        case running
        case denied
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var reading: TunerReading?
    /// The active preset or custom tuning. Switching it changes the target
    /// frequencies without tearing down the microphone or creating another
    /// tuner screen.
    private(set) var tuning: TuningSelection = .preset(.standard)
    /// User-defined tunings, in creation order. Loaded from `TuningLibrary`
    /// and persisted on every edit.
    private(set) var customTunings: [CustomTuning] = []
    /// A result-opened tuner is fixed to standard tuning and the tab's capo.
    let isStandardOnly: Bool
    /// Semitones added to every open-string target. Always zero in free mode.
    private(set) var capo: Int
    /// The capo the tab was opened with, kept so the tuner can switch back to
    /// the capo targets after showing open strings.
    private(set) var tabCapo: Int
    private let library: TuningLibrary
    /// The manual pick and the Auto lock behind the one resolved target that
    /// drives the gauge cents, the highlighted string and the reference tone.
    private var targetState = TunerTargetState()

    init(context: TunerContext = .free, library: TuningLibrary = TuningLibrary()) {
        self.library = library
        self.isStandardOnly = context.isStandardOnly
        self.capo = context.isStandardOnly ? context.capo : 0
        self.tabCapo = context.isStandardOnly ? context.capo : 0
        if context.isStandardOnly {
            tuning = .preset(.standard)
            customTunings = []
        } else {
            let stored = library.loadCustomTunings()
            customTunings = stored
            tuning = library.loadSelection(customTunings: stored) ?? .preset(.standard)
        }
    }

    private var engine: AVAudioEngine?
    private var hasTap = false
    private var analysisInFlight = false
    private var smoothedLogFrequency: Double?
    /// Every start and stop invalidates analyses already in flight.
    private var generation = 0

    private var interruptionObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var configurationObserver: NSObjectProtocol?
    private var mediaLostObserver: NSObjectProtocol?
    private var mediaResetObserver: NSObjectProtocol?
    private var waitingForInterruption = false
    private var waitingForMediaReset = false

    /// Raw input energy, independent of whether YIN found a pitch.
    private(set) var level: Double = 0

    var isRunning: Bool { state == .running }

    /// The six targets the player is asked to match. A tab-opened tuner shifts
    /// standard tuning by the capo, so the target is the sounding pitch at the
    /// capo rather than the open-string pitch.
    var strings: [GuitarString] {
        TunerTarget.strings(tuning.strings, capo: capo)
    }

    /// The compact reference line under the tuning control.
    var notesLine: String { strings.map(\.label).joined(separator: " ") }

    var title: String {
        if isStandardOnly {
            if capo > 0 { return "Standard · capo \(capo)" }
            if tabCapo > 0 { return "Standard · open strings" }
            return "Standard"
        }
        return tuning.title
    }

    /// The tab context raises the detector ceiling for high-capo top strings;
    /// free mode keeps the documented 55–400 Hz range.
    private var detectionMaximumFrequency: Double {
        guard isStandardOnly else { return PitchDetector.maximumSupportedFrequency }
        return TunerTarget.maximumDetectionFrequency(for: strings)
    }

    /// Read the manual choice through the active tuning, so changing tuning
    /// cannot leave a stale frequency from the previous strings behind.
    var selectedString: GuitarString? {
        guard let number = targetState.manualNumber else { return nil }
        return strings.first { $0.number == number }
    }

    /// The string the gauge is measured against: the user's pick, or the
    /// locked open string in the active tuning's automatic mode.
    var targetString: GuitarString? {
        targetState.target(in: strings)
    }

    /// The reference tone plays the displayed target, so Auto's reference
    /// follows the same lock as the gauge.
    var referenceString: GuitarString? {
        targetState.referenceString(in: strings)
    }

    var detectedNote: TuningNote? {
        guard let reading else { return nil }
        return GuitarTuning.note(
            for: reading.frequency,
            preferFlats: tuning.prefersFlats
        )
    }

    /// Positive is sharp, negative is flat. `nil` until a pitch is heard.
    var cents: Double? {
        targetState.cents(for: reading, in: strings)
    }

    var isInTune: Bool {
        guard reading != nil, let cents else { return false }
        return abs(cents) <= 5
    }

    func select(_ string: GuitarString?) {
        targetState.select(string?.number)
        if string == nil {
            targetState.resetAuto()
            // Seed the lock from the reading already on screen so tapping Auto
            // does not blank the target for one audio buffer.
            if let reading {
                targetState.observe(frequency: reading.frequency, strings: strings)
            }
        }
    }

    /// The manual choice is stored as a string number, so it follows the player
    /// to the same numbered string in the new preset. Automatic mode re-targets
    /// through `targetString`.
    func selectTuning(_ preset: GuitarTuningPreset) {
        selectTuning(.preset(preset))
    }

    func selectTuning(_ selection: TuningSelection) {
        guard !isStandardOnly, selection != tuning else { return }
        tuning = selection
        library.saveSelection(selection)
        // The old reading belongs to the old strings. Drop it and invalidate
        // any analysis already running, so neither can briefly judge one
        // tuning's pitch against another's target.
        invalidateReading()
    }

    func isSelected(_ selection: TuningSelection) -> Bool {
        tuning.id == selection.id
    }

    var currentCustomTuning: CustomTuning? {
        guard case .custom(let custom) = tuning else { return nil }
        return custom
    }

    func isNameAvailable(_ name: String, excluding id: UUID?) -> Bool {
        TuningLibrary.isNameAvailable(name, in: customTunings, excluding: id)
    }

    /// Switches a tab-opened tuner between capo targets and open strings. It
    /// deliberately does not persist: the tab owns the capo, and the free
    /// tuner's preset/custom choice must not be overwritten by this context.
    func setCapo(_ newCapo: Int) {
        guard isStandardOnly else { return }
        let clamped = min(max(newCapo, 0), TunerContext.maximumCapo)
        guard clamped != capo else { return }
        capo = clamped
        invalidateReading()
    }

    /// The old reading belongs to the old targets. A late analysis must not be
    /// applied to the new target set, so bump the generation as well.
    private func invalidateReading() {
        reading = nil
        smoothedLogFrequency = nil
        targetState.resetAuto()
        if state == .running {
            generation &+= 1
            analysisInFlight = false
        }
    }

    /// Removes the tab's capo from this tuner context. The result screen owns
    /// the actual tab rebuild; this keeps the card from offering a capo target
    /// after the user has explicitly removed it.
    func removeTabCapo() {
        guard isStandardOnly else { return }
        tabCapo = 0
        setCapo(0)
    }

    /// Saves a new or edited tuning and makes it the active target. The editor
    /// has already validated the name and the six supported notes; this is the
    /// final guard so corrupted callers cannot persist an unusable tuning.
    @discardableResult
    func saveCustomTuning(_ custom: CustomTuning) -> Bool {
        guard !isStandardOnly else { return false }
        guard let result = TuningLibrary.saving(custom, in: customTunings) else {
            return false
        }
        customTunings = result.tunings
        library.saveCustomTunings(result.tunings)
        selectTuning(.custom(result.saved))
        return true
    }

    /// Deleting the active tuning falls back to Standard; deleting an inactive
    /// one leaves the active target alone. Either way the removal is persisted.
    func deleteCustomTuning(_ custom: CustomTuning) {
        guard !isStandardOnly else { return }
        let fallback = TuningLibrary.selectionAfterDeleting(custom, selected: tuning)
        customTunings = TuningLibrary.removing(custom, from: customTunings)
        library.saveCustomTunings(customTunings)
        if fallback != tuning {
            selectTuning(fallback)
        }
    }

    func isTarget(_ string: GuitarString) -> Bool {
        targetState.isTarget(string, in: strings)
    }

    // MARK: - Lifecycle

    func start() async {
        guard state != .running, state != .starting else { return }

        generation &+= 1
        let startGeneration = generation
        endObserving()
        state = .starting
        reading = nil
        level = 0
        smoothedLogFrequency = nil
        targetState.resetAuto()
        analysisInFlight = false
        waitingForInterruption = false
        waitingForMediaReset = false

        guard await MicrophonePermission.request() else {
            guard startGeneration == generation else { return }
            state = .denied
            return
        }
        guard startGeneration == generation else { return }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement)
            // A preferred rate is only a hint; the tap always uses the rate the
            // input node actually reports.
            try? session.setPreferredSampleRate(44_100)
            try session.setActive(true)
        } catch {
            guard startGeneration == generation else { return }
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            state = .failed("The microphone couldn't be opened. \(error.localizedDescription)")
            return
        }

        guard startGeneration == generation else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            return
        }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            state = .failed("No microphone input is available right now.")
            return
        }

        input.installTap(onBus: 0, bufferSize: 4_096, format: format) { [weak self] buffer, _ in
            guard let samples = Self.monoSamples(from: buffer) else { return }
            let sampleRate = buffer.format.sampleRate
            Task { @MainActor [weak self] in
                self?.receive(samples: samples, sampleRate: sampleRate)
            }
        }
        hasTap = true

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            hasTap = false
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            guard startGeneration == generation else { return }
            state = .failed("The tuner couldn't start listening. \(error.localizedDescription)")
            return
        }

        self.engine = engine
        guard startGeneration == generation else {
            tearDownEngine()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            return
        }
        beginObserving(engine: engine)
        state = .running
    }

    func stop() {
        generation &+= 1
        waitingForInterruption = false
        waitingForMediaReset = false
        endObserving()
        state = .idle
        reading = nil
        level = 0
        smoothedLogFrequency = nil
        targetState.resetAuto()
        analysisInFlight = false
        tearDownEngine()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Audio changes

    /// A phone call, Siri, or another app taking the session.
    private func handleInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard let typeRaw,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
            return
        }

        switch type {
        case .began:
            guard state == .running else { return }
            waitingForInterruption = true
            reading = nil
            level = 0
            smoothedLogFrequency = nil
            tearDownEngine()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            state = .failed("The tuner was interrupted. Tap Try again when you're ready.")

        case .ended:
            guard waitingForInterruption else { return }
            waitingForInterruption = false
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw ?? 0)
            if options.contains(.shouldResume) {
                scheduleRestart()
            } else {
                state = .failed("Audio was interrupted. Tap Try again.")
            }

        @unknown default:
            break
        }
    }

    /// Headphones unplugged, a Bluetooth input disappeared, or the route format
    /// changed. The engine is rebuilt against the new input.
    private func handleRouteChange(reasonRaw: UInt?) {
        guard state == .running,
              let reasonRaw,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else {
            return
        }

        switch reason {
        case .oldDeviceUnavailable, .newDeviceAvailable, .routeConfigurationChange:
            recoverFromAudioChange()
        default:
            break
        }
    }

    /// The engine stops and uninitializes itself when its I/O format changes.
    /// Rebuilding the tap and engine is the supported recovery.
    private func recoverFromAudioChange() {
        guard state == .running else { return }
        reading = nil
        level = 0
        smoothedLogFrequency = nil
        tearDownEngine()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        state = .idle
        scheduleRestart()
    }

    private func handleMediaServicesLost() {
        guard state == .running else { return }
        waitingForMediaReset = true
        reading = nil
        level = 0
        smoothedLogFrequency = nil
        tearDownEngine()
        state = .failed("Audio services are unavailable. Tap Try again.")
    }

    private func handleMediaServicesReset() {
        guard state == .running || waitingForMediaReset else { return }
        waitingForMediaReset = false
        reading = nil
        level = 0
        smoothedLogFrequency = nil
        tearDownEngine()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        state = .idle
        scheduleRestart()
    }

    /// A restart is only valid for the session that scheduled it. Closing the
    /// sheet or backgrounding the app calls `stop()`, which bumps `generation`
    /// and makes any pending route/interruption restart a no-op.
    private func scheduleRestart() {
        let restartGeneration = generation
        Task { @MainActor [weak self] in
            guard let self,
                  restartGeneration == self.generation,
                  self.state != .running,
                  self.state != .starting else {
                return
            }
            await self.start()
        }
    }

    private func beginObserving(engine: AVAudioEngine) {
        endObserving()
        let center = NotificationCenter.default

        interruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleInterruption(typeRaw: type, optionsRaw: options)
            }
        }

        routeObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleRouteChange(reasonRaw: reason)
            }
        }

        configurationObserver = center.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.recoverFromAudioChange()
            }
        }

        mediaLostObserver = center.addObserver(
            forName: AVAudioSession.mediaServicesWereLostNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMediaServicesLost()
            }
        }

        mediaResetObserver = center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMediaServicesReset()
            }
        }
    }

    private func endObserving() {
        let center = NotificationCenter.default
        if let interruptionObserver {
            center.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
        if let routeObserver {
            center.removeObserver(routeObserver)
            self.routeObserver = nil
        }
        if let configurationObserver {
            center.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
        if let mediaLostObserver {
            center.removeObserver(mediaLostObserver)
            self.mediaLostObserver = nil
        }
        if let mediaResetObserver {
            center.removeObserver(mediaResetObserver)
            self.mediaResetObserver = nil
        }
    }

    private func tearDownEngine() {
        guard let engine else { return }
        engine.stop()
        if hasTap {
            engine.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
        self.engine = nil
    }

    // MARK: - Input

    private func receive(samples: [Float], sampleRate: Double) {
        guard state == .running else { return }
        // Update the meter from the raw buffer even when the detector cannot
        // name a pitch. A noisy room then reads as signal instead of silence.
        let rawLevel = PitchDetector.signalLevel(samples: samples)
        level = level * 0.6 + rawLevel * 0.4
        guard !analysisInFlight else { return }
        analysisInFlight = true
        let analysisGeneration = generation

        let maximumFrequency = detectionMaximumFrequency
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                PitchDetector.detect(
                    samples: samples,
                    sampleRate: sampleRate,
                    maximumFrequency: maximumFrequency
                )
            }.value

            guard let self,
                  analysisGeneration == self.generation,
                  self.state == .running else {
                return
            }
            self.analysisInFlight = false
            self.apply(result)
        }
    }

    private func apply(_ result: TunerReading?) {
        guard state == .running else { return }
        guard let result else {
            reading = nil
            smoothedLogFrequency = nil
            // A silent/noisy buffer breaks the consecutive-reading sequence,
            // but the selected Auto target stays put.
            targetState.discardChallenger()
            return
        }

        // Smooth in log-frequency so the same filter behaves consistently at
        // the low and high strings. A large jump starts a new reading instead of
        // dragging the old one across a string change.
        let logFrequency = log2(result.frequency)
        let smoothedLog: Double
        if let previous = smoothedLogFrequency, abs(previous - logFrequency) < 0.08 {
            smoothedLog = previous * 0.65 + logFrequency * 0.35
        } else {
            smoothedLog = logFrequency
        }
        smoothedLogFrequency = smoothedLog
        let smoothedFrequency = pow(2, smoothedLog)
        targetState.observe(frequency: smoothedFrequency, strings: strings)
        reading = TunerReading(frequency: smoothedFrequency, confidence: result.confidence)
    }

    private nonisolated static func monoSamples(from buffer: AVAudioPCMBuffer) -> [Float]? {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0, let data = buffer.floatChannelData else { return nil }
        let channelCount = Int(buffer.format.channelCount)
        guard channelCount > 0 else { return nil }

        if channelCount == 1 {
            return Array(UnsafeBufferPointer(start: data[0], count: frameCount))
        }

        var mixed = [Float](repeating: 0, count: frameCount)
        for channel in 0..<channelCount {
            let source = data[channel]
            for index in 0..<frameCount {
                mixed[index] += source[index]
            }
        }
        let scale = 1 / Float(channelCount)
        for index in 0..<frameCount {
            mixed[index] *= scale
        }
        return mixed
    }
}
