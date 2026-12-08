import Foundation

@main
struct PitchDetectorTests {
    static func main() {
        do {
            try run()
            print("PASS  guitar tuner pitch detection, custom tunings, persistence, string matching, note labels and cents")
        } catch {
            fatalError("Guitar tuner tests failed: \(error)")
        }
    }

    private static func run() throws {
        let sampleRate = 44_100.0
        let sampleCount = 4_096

        try expect(GuitarTuning.standard.count == 6, "standard tuning must have six strings")
        for (index, string) in GuitarTuning.standard.enumerated() {
            try expect(string.number == 6 - index, "strings must run from the low E to the high E")
            let samples = sine(
                frequency: string.frequency,
                sampleRate: sampleRate,
                count: sampleCount
            )
            guard let reading = PitchDetector.detect(samples: samples, sampleRate: sampleRate) else {
                throw TestFailure("no pitch detected for \(string.label)")
            }
            let cents = GuitarTuning.cents(from: reading.frequency, to: string.frequency)
            try expect(
                abs(cents) < 12,
                "\(string.label) detected at \(reading.frequency) Hz (\(cents) cents)"
            )
            try expect(
                reading.confidence >= PitchDetector.minimumConfidence && reading.confidence <= 1,
                "\(string.label) must carry a usable YIN confidence, got \(reading.confidence)"
            )
            try expect(
                GuitarTuning.closestString(to: reading.frequency)?.number == string.number,
                "\(string.label) should match string \(string.number)"
            )
        }

        try expect(
            GuitarTuningPreset.allCases == [.standard, .dropD, .halfStepDown],
            "the tuner must offer standard, Drop D and half-step down"
        )
        try expect(
            GuitarTuningPreset.standard.strings == GuitarTuning.standard,
            "the standard preset must use the standard strings"
        )

        let dropD = GuitarTuningPreset.dropD.strings
        try expect(dropD.count == 6, "Drop D must have six strings")
        try expect(dropD[0].label == "D2", "Drop D's low string must be D2")
        try expect(abs(dropD[0].frequency - 73.416_191_979_351_9) < 0.001,
                   "Drop D's low D must be 73.416 Hz")
        for index in 1..<dropD.count {
            try expect(abs(dropD[index].frequency - GuitarTuning.standard[index].frequency) < 0.001,
                       "Drop D must keep string \(dropD[index].number) in standard pitch")
        }
        try expect(
            GuitarTuning.closestString(to: dropD[0].frequency, in: dropD)?.number == 6,
            "Drop D's low D must match string 6"
        )

        let halfStepDown = GuitarTuningPreset.halfStepDown.strings
        try expect(halfStepDown.count == 6, "half-step down must have six strings")
        for (index, string) in halfStepDown.enumerated() {
            let standard = GuitarTuning.standard[index]
            let cents = GuitarTuning.cents(from: standard.frequency, to: string.frequency)
            try expect(abs(cents - 100) < 0.1,
                       "string \(string.number) should be 100 cents below standard, got \(cents)")
        }
        try expect(halfStepDown[0].label == "E♭2", "half-step down's low string must be E-flat 2")
        try expect(halfStepDown[0].displayName == "Low E♭", "the low string should be labelled Low E-flat")
        try expect(halfStepDown[5].displayName == "High E♭", "the high string should be labelled High E-flat")
        try expect(
            GuitarTuningPreset.halfStepDown.notesLine == "E♭ A♭ D♭ G♭ B♭ E♭",
            "the half-step down reference line must use flat names"
        )
        try expect(GuitarTuningPreset.dropD.string(number: 6)?.label == "D2",
                   "Drop D must look up its low D by string number")
        try expect(GuitarTuningPreset.halfStepDown.string(number: 6)?.label == "E♭2",
                   "half-step down must look up its low E-flat by string number")

        // The new low strings must survive the same YIN detector and automatic
        // matching path as standard tuning.
        for preset in [GuitarTuningPreset.dropD, .halfStepDown] {
            let low = preset.strings[0]
            let samples = sine(frequency: low.frequency, sampleRate: sampleRate, count: sampleCount)
            guard let reading = PitchDetector.detect(samples: samples, sampleRate: sampleRate) else {
                throw TestFailure("no pitch detected for \(preset.title) \(low.label)")
            }
            let cents = GuitarTuning.cents(from: reading.frequency, to: low.frequency)
            try expect(abs(cents) < 12,
                       "\(preset.title) \(low.label) detected at \(reading.frequency) Hz (\(cents) cents)")
            try expect(
                GuitarTuning.closestString(to: reading.frequency, in: preset.strings)?.number == 6,
                "\(preset.title) \(low.label) should match string 6"
            )
        }
        try expect(
            GuitarTuning.note(for: halfStepDown[0].frequency, preferFlats: true)?.label == "E♭2",
            "the half-step down detected note must use the flat spelling"
        )
        try expect(
            GuitarTuning.note(for: halfStepDown[0].frequency)?.label == "D♯2",
            "the default chromatic spelling must stay sharp"
        )

        // Custom tunings are six named pitches. Drop C and Drop B exercise the
        // lowered detector floor; the tab arranger is deliberately not involved.
        let dropCPitches = [
            TuningPitch(note: "C", octave: 2),
            TuningPitch(note: "G", octave: 2),
            TuningPitch(note: "C", octave: 3),
            TuningPitch(note: "F", octave: 3),
            TuningPitch(note: "A", octave: 3),
            TuningPitch(note: "D", octave: 4)
        ]
        let dropBPitches = [
            TuningPitch(note: "B", octave: 1),
            TuningPitch(note: "F♯", octave: 2),
            TuningPitch(note: "B", octave: 2),
            TuningPitch(note: "E", octave: 3),
            TuningPitch(note: "G♯", octave: 3),
            TuningPitch(note: "C♯", octave: 4)
        ]
        let dropC = CustomTuning(name: "Drop C", pitches: dropCPitches)
        let dropB = CustomTuning(name: "Drop B", pitches: dropBPitches)

        try expect(dropC.isValid && dropB.isValid, "Drop C and Drop B must be valid six-note tunings")
        try expect(
            dropC.strings.map(\.label) == ["C2", "G2", "C3", "F3", "A3", "D4"],
            "Drop C labels must be low string first"
        )
        try expect(
            dropB.strings.map(\.label) == ["B1", "F♯2", "B2", "E3", "G♯3", "C♯4"],
            "Drop B labels must be low string first"
        )
        try expect(
            dropC.strings.map(\.number) == [6, 5, 4, 3, 2, 1],
            "custom strings must keep the six-to-one numbering"
        )
        try expect(
            TuningSelection.custom(dropC).title == "Drop C",
            "a custom selection must use its saved name"
        )
        try expect(
            TuningSelection.custom(dropC).notesLine == "C2 G2 C3 F3 A3 D4",
            "the custom reference line must show every open note"
        )

        // A result-opened tuner uses standard tuning plus the tab's capo. Capo N
        // raises every open string by N semitones, so the target is the pitch the
        // player hears when plucking at the capo.
        try expect(!TunerContext.free.isStandardOnly, "the free tuner must keep presets and customs")
        try expect(TunerContext.tab(capo: 2).isStandardOnly, "a tab tuner must be standard-only")
        try expect(TunerContext.tab(capo: -3).capo == 0, "a tab tuner must clamp a negative capo")
        try expect(TunerContext.tab(capo: 99).capo == 12, "a tab tuner must clamp to the tab capo limit")

        let capoTwo = TunerTarget.strings(GuitarTuning.standard, capo: 2)
        try expect(
            capoTwo.map(\.label) == ["F♯2", "B2", "E3", "A3", "C♯4", "F♯4"],
            "capo targets must be the sounding pitches, low string first"
        )
        try expect(capoTwo.map(\.number) == [6, 5, 4, 3, 2, 1],
                   "capo targets must keep the six-to-one string numbers")
        try expect(
            abs((capoTwo.first?.frequency ?? 0) - 92.499) < 0.01,
            "the capo 2 low string must target F♯2"
        )
        try expect(
            TunerTarget.maximumDetectionFrequency(for: GuitarTuning.standard) == 400,
            "the free range must stay at 400 Hz when all targets fit"
        )
        try expect(
            TunerTarget.maximumDetectionFrequency(for: capoTwo) == 400,
            "a capo whose highest target is below 400 Hz must not widen the range"
        )
        try expect(
            TunerTarget.strings(GuitarTuning.standard, capo: 0) == GuitarTuning.standard,
            "zero capo must leave open-string targets unchanged"
        )

        let capoTwelve = TunerTarget.strings(GuitarTuning.standard, capo: 12)
        try expect(capoTwelve.last?.label == "E5", "capo 12 must raise the high E to E5")
        let capoMaximum = TunerTarget.maximumDetectionFrequency(for: capoTwelve)
        try expect(capoMaximum > 700, "a high capo must raise the detector ceiling for E5")
        let highSamples = sine(
            frequency: capoTwelve.last?.frequency ?? 0,
            sampleRate: sampleRate,
            count: sampleCount
        )
        guard let highReading = PitchDetector.detect(
            samples: highSamples,
            sampleRate: sampleRate,
            maximumFrequency: capoMaximum
        ) else {
            throw TestFailure("capo 12's high E5 must be detectable")
        }
        try expect(
            abs(GuitarTuning.cents(from: highReading.frequency, to: capoTwelve.last?.frequency ?? 0)) < 12,
            "capo 12's high E5 must stay within 12 cents"
        )

        try expect(
            PitchDetector.minimumSupportedFrequency == 55,
            "the detector floor must be 55 Hz for Drop B"
        )
        try expect(
            PitchDetector.minimumConfidence == 0.65,
            "the detector must expose its YIN confidence floor"
        )
        try expect(
            abs(PitchDetector.confidence(fromNormalizedDifference: 0.20) - 0.80) < 0.0001,
            "YIN confidence must be the complement of the CMND score"
        )
        try expect(
            PitchDetector.confidence(fromNormalizedDifference: 1.4) == 0
                && PitchDetector.confidence(fromNormalizedDifference: -0.2) == 1,
            "YIN confidence must stay bounded to zero through one"
        )
        let cleanA = sine(frequency: 110, sampleRate: sampleRate, count: sampleCount)
        try expect(
            PitchDetector.detect(samples: cleanA, sampleRate: sampleRate, minimumConfidence: 1.0) == nil,
            "the minimumConfidence parameter must be enforced"
        )
        try expect(
            TuningPitch.supportedPitches.contains(TuningPitch(note: "A", octave: 1)),
            "the custom editor's range must start at A1"
        )
        try expect(
            TuningPitch.supportedPitches.contains(TuningPitch(note: "B", octave: 1)),
            "the custom editor must offer Drop B's low B1"
        )
        try expect(
            TuningPitch.supportedPitches.contains(TuningPitch(note: "E♭", octave: 2)),
            "the custom editor must offer flat spellings"
        )
        try expect(
            TuningPitch.supportedPitches.contains(TuningPitch(note: "G", octave: 4)),
            "the custom editor's range must end at G4"
        )
        try expect(
            !TuningPitch.supportedPitches.contains(TuningPitch(note: "C", octave: 1)),
            "the custom editor must not offer a target below the detector floor"
        )
        try expect(
            !TuningPitch.supportedPitches.contains(TuningPitch(note: "A", octave: 4)),
            "the custom editor must not offer a target above the detector ceiling"
        )

        for custom in [dropC, dropB] {
            for string in custom.strings {
                let samples = sine(
                    frequency: string.frequency,
                    sampleRate: sampleRate,
                    count: sampleCount
                )
                guard let reading = PitchDetector.detect(samples: samples, sampleRate: sampleRate) else {
                    throw TestFailure("no pitch detected for \(custom.name) \(string.label)")
                }
                let cents = GuitarTuning.cents(from: reading.frequency, to: string.frequency)
                try expect(
                    abs(cents) < 12,
                    "\(custom.name) \(string.label) detected at \(reading.frequency) Hz (\(cents) cents)"
                )
                try expect(
                    GuitarTuning.closestString(to: reading.frequency, in: custom.strings)?.number == string.number,
                    "\(custom.name) \(string.label) should match string \(string.number)"
                )
            }
        }

        let belowFloor = sine(frequency: 45, sampleRate: sampleRate, count: sampleCount)
        try expect(
            PitchDetector.detect(samples: belowFloor, sampleRate: sampleRate) == nil,
            "the detector must not report a pitch below its 55 Hz floor"
        )
        let atFloor = sine(frequency: 55, sampleRate: sampleRate, count: sampleCount)
        guard let floorReading = PitchDetector.detect(samples: atFloor, sampleRate: sampleRate) else {
            throw TestFailure("the detector must accept a target at its 55 Hz floor")
        }
        try expect(
            abs(GuitarTuning.cents(from: floorReading.frequency, to: 55)) < 10,
            "A1 at the 55 Hz floor must stay within 10 cents"
        )
        try expect(
            abs((TuningPitch(note: "E♭", octave: 2).frequency ?? 0) - 77.781_7) < 0.001,
            "custom pitches must accept flat spellings"
        )

        // Persistence is a JSON round-trip over an injected UserDefaults suite,
        // so the test never touches the app's real preferences.
        let suiteName = "AudioToTab.PitchDetectorTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestFailure("could not create a throwaway UserDefaults suite")
        }
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let library = TuningLibrary(defaults: defaults)
        library.saveCustomTunings([dropC, dropB])
        let reloaded = TuningLibrary(defaults: defaults).loadCustomTunings()
        try expect(
            reloaded.map(\.name) == ["Drop C", "Drop B"],
            "custom tunings must survive a JSON round-trip"
        )
        try expect(
            reloaded.first?.pitches == dropCPitches,
            "custom pitches must survive a JSON round-trip"
        )

        library.saveSelection(.custom(dropC))
        try expect(
            TuningLibrary(defaults: defaults).loadSelection(customTunings: reloaded) == .custom(dropC),
            "the active custom tuning must persist"
        )
        library.saveSelection(.preset(.dropD))
        try expect(
            TuningLibrary(defaults: defaults).loadSelection(customTunings: reloaded) == .preset(.dropD),
            "the active preset must persist"
        )
        defaults.set("custom.\(UUID().uuidString)", forKey: TuningLibrary.selectedTuningKey)
        try expect(
            TuningLibrary(defaults: defaults).loadSelection(customTunings: reloaded) == nil,
            "a deleted custom tuning must not leave a stale selection"
        )

        defaults.set(Data("not a tuning list".utf8), forKey: TuningLibrary.customTuningsKey)
        try expect(
            TuningLibrary(defaults: defaults).loadCustomTunings().isEmpty,
            "corrupt tuning data must fall back to the presets"
        )

        let duplicateID = CustomTuning(id: dropC.id, name: "Copy", pitches: dropBPitches)
        let duplicateName = CustomTuning(name: "drop c", pitches: dropBPitches)
        let reservedName = CustomTuning(name: "Standard", pitches: dropBPitches)
        let unsupported = CustomTuning(
            name: "Too high",
            pitches: Array(dropC.pitches.dropLast()) + [TuningPitch(note: "A", octave: 4)]
        )
        defaults.set(
            try JSONEncoder().encode([dropC, duplicateID, duplicateName, reservedName, unsupported]),
            forKey: TuningLibrary.customTuningsKey
        )
        try expect(
            TuningLibrary(defaults: defaults).loadCustomTunings().map(\.name) == ["Drop C"],
            "loading must drop duplicate ids/names, reserved names and unsupported notes"
        )

        guard let parsedPreset = TuningSelection(storageID: "preset.dropD", customTunings: []) else {
            throw TestFailure("a stored preset selection must parse")
        }
        try expect(parsedPreset == .preset(.dropD), "a stored preset id must restore Drop D")
        guard let parsedCustom = TuningSelection(
            storageID: "custom.\(dropC.id.uuidString)",
            customTunings: [dropC]
        ) else {
            throw TestFailure("a stored custom selection must parse")
        }
        try expect(parsedCustom == .custom(dropC), "a stored custom id must restore its tuning")
        try expect(
            TuningSelection(storageID: "custom.\(UUID().uuidString)", customTunings: [dropC]) == nil,
            "a stale custom id must not restore a deleted tuning"
        )

        // The collection rules are pure so the test does not need a live tuner.
        try expect(
            !TuningLibrary.isNameAvailable("Standard", in: []),
            "a built-in preset name must stay reserved"
        )
        try expect(
            !TuningLibrary.isNameAvailable("drop d", in: []),
            "preset-name reservation must be case-insensitive"
        )
        try expect(
            TuningLibrary.isNameAvailable("Drop C", in: []),
            "a fresh custom name must be accepted"
        )
        guard let created = TuningLibrary.saving(dropC, in: []) else {
            throw TestFailure("a valid custom tuning must be accepted")
        }
        try expect(created.tunings == [dropC], "saving a new tuning must append it")
        try expect(created.saved == dropC, "saving must return the persisted value")

        let renamed = CustomTuning(id: dropC.id, name: "Drop C low", pitches: dropCPitches)
        guard let edited = TuningLibrary.saving(renamed, in: created.tunings) else {
            throw TestFailure("editing an existing tuning must be accepted")
        }
        try expect(edited.tunings.count == 1, "editing must update in place, not add a duplicate")
        try expect(edited.saved.name == "Drop C low", "editing must persist the new name")
        if let _ = TuningLibrary.saving(
            CustomTuning(name: "drop c", pitches: dropBPitches),
            in: [dropC]
        ) {
            throw TestFailure("a duplicate custom name must be rejected")
        }
        if let _ = TuningLibrary.saving(
            CustomTuning(name: "Standard", pitches: dropCPitches),
            in: []
        ) {
            throw TestFailure("a built-in preset name must be rejected")
        }
        try expect(
            TuningLibrary.removing(dropC, from: [dropC, dropB]).map(\.id) == [dropB.id],
            "deleting a custom tuning must remove only that definition"
        )
        try expect(
            TuningLibrary.selectionAfterDeleting(dropC, selected: .custom(dropC)) == .preset(.standard),
            "deleting the active custom tuning must fall back to Standard"
        )
        try expect(
            TuningLibrary.selectionAfterDeleting(dropC, selected: .custom(dropB)) == .custom(dropB),
            "deleting an inactive custom tuning must leave the selection alone"
        )

        try expect(
            !CustomTuning(name: "Too few", pitches: Array(dropC.pitches.prefix(5))).isValid,
            "a custom tuning must have six strings"
        )
        var tooLow = dropC
        tooLow.pitches[0] = TuningPitch(note: "C", octave: 1)
        try expect(!tooLow.isValid, "a target below the detector floor must be rejected")
        try expect(
            !CustomTuning(name: "   ", pitches: dropC.pitches).isValid,
            "a custom tuning needs a name"
        )
        try expect(
            CustomTuning(name: "  Drop C  ", pitches: dropC.pitches).normalized()?.name == "Drop C",
            "the stored name must be trimmed"
        )

        let standardLabels = GuitarTuning.standard.map(\.label)
        _ = dropC.strings
        try expect(
            GuitarTuning.standard.map(\.label) == standardLabels,
            "custom tunings must not mutate the standard tuning"
        )

        // A strong second harmonic should not win over the fundamental.
        let harmonic = sum([
            sine(frequency: 82.406_889, amplitude: 0.24, sampleRate: sampleRate, count: sampleCount),
            sine(frequency: 164.813_778, amplitude: 0.12, sampleRate: sampleRate, count: sampleCount),
            sine(frequency: 247.220_667, amplitude: 0.05, sampleRate: sampleRate, count: sampleCount)
        ])
        if let reading = PitchDetector.detect(samples: harmonic, sampleRate: sampleRate) {
            let cents = GuitarTuning.cents(from: reading.frequency, to: 82.406_889)
            try expect(abs(cents) < 20, "harmonic-rich low E detected at \(reading.frequency) Hz")
        } else {
            throw TestFailure("harmonic-rich low E produced no reading")
        }

        let silence = [Float](repeating: 0, count: sampleCount)
        try expect(PitchDetector.detect(samples: silence, sampleRate: sampleRate) == nil,
                   "silence must not produce a note")
        try expect(PitchDetector.signalLevel(samples: silence) == 0,
                   "silence must report zero signal")
        var noiseState: UInt32 = 123_456_789
        let noise = (0..<sampleCount).map { _ -> Float in
            noiseState = 1_103_515_245 &* noiseState &+ 12_345
            let value = Double(noiseState) / Double(UInt32.max) * 2 - 1
            return Float(value * 0.5)
        }
        try expect(
            PitchDetector.detect(samples: noise, sampleRate: sampleRate) == nil,
            "aperiodic noise below the confidence floor must not produce a note"
        )
        let loudSignal = sine(frequency: 196, sampleRate: sampleRate, count: sampleCount)
        try expect(PitchDetector.signalLevel(samples: loudSignal) > 0.2,
                   "an audible tone must report signal even before pitch matching")

        // A strong second harmonic can make YIN prefer the octave. The spectral
        // guard should recover the lower fundamental when it has real energy.
        let dominantSecond = sum([
            sine(frequency: 82.406_889, amplitude: 0.10, sampleRate: sampleRate, count: sampleCount),
            sine(frequency: 164.813_778, amplitude: 0.35, sampleRate: sampleRate, count: sampleCount)
        ])
        guard let octaveGuarded = PitchDetector.detect(
            samples: dominantSecond,
            sampleRate: sampleRate
        ) else {
            throw TestFailure("the octave guard test signal must be detectable")
        }
        try expect(
            abs(GuitarTuning.cents(from: octaveGuarded.frequency, to: 82.406_889)) < 15,
            "a strong second harmonic must stay on the low E, got \(octaveGuarded.frequency) Hz"
        )
        try expect(
            GuitarTuning.closestString(to: octaveGuarded.frequency)?.number == 6,
            "the octave guard must keep the automatic target on string 6"
        )

        let pureSecond = sine(
            frequency: 164.813_778,
            amplitude: 0.35,
            sampleRate: sampleRate,
            count: sampleCount
        )
        let pureSecondLower = HarmonicGuard.correctedFrequency(
            164.813_778,
            samples: pureSecond.map { Double($0) },
            sampleRate: sampleRate,
            minimumFrequency: 55,
            maximumFrequency: 400
        )
        try expect(
            abs(GuitarTuning.cents(from: pureSecondLower, to: 164.813_778)) < 1,
            "the octave guard must not lower a clean second string"
        )
        let missingFundamental = HarmonicGuard.correctedFrequency(
            82.406_889,
            samples: pureSecond.map { Double($0) },
            sampleRate: sampleRate,
            minimumFrequency: 55,
            maximumFrequency: 400
        )
        try expect(
            abs(GuitarTuning.cents(from: missingFundamental, to: 164.813_778)) < 1,
            "a missing-fundamental candidate must promote to the stronger upper octave"
        )

        let a4 = GuitarTuning.note(for: 440)
        try expect(a4?.label == "A4", "440 Hz should be A4")
        try expect(abs((a4?.cents ?? 100)) < 0.01, "440 Hz should be exactly in tune")

        let sharpA = GuitarTuning.note(for: 445)
        try expect(sharpA?.label == "A4", "445 Hz should still be A4")
        try expect((sharpA?.cents ?? 0) > 19 && (sharpA?.cents ?? 0) < 20,
                   "445 Hz should be about 20 cents sharp")

        let lowE = GuitarTuning.note(for: 82.406_889)
        try expect(lowE?.label == "E2", "the low E should be E2")

        try expect(GuitarTuning.closestString(to: 110)?.number == 5, "110 Hz should map to the A string")
        try expect(GuitarTuning.closestString(to: 329.627_557)?.number == 1,
                   "the high E should map to string 1")
        try expect(abs(GuitarTuning.cents(from: 82.406_889, to: 164.813_778) + 1_200) < 0.01,
                   "an octave should be 1200 cents")

        // Auto should not switch on one noisy reading or on a close tie. It
        // follows a new string only after the challenger is clearly closer on
        // consecutive readings.
        var autoLock = AutoTargetLock()
        try expect(
            autoLock.update(frequency: GuitarTuning.standard[0].frequency, strings: GuitarTuning.standard)?.number == 6,
            "Auto must choose the first detected string"
        )
        try expect(
            autoLock.update(frequency: GuitarTuning.standard[1].frequency, strings: GuitarTuning.standard)?.number == 6,
            "one challenger reading must not move the Auto target"
        )
        try expect(
            autoLock.update(frequency: GuitarTuning.standard[1].frequency, strings: GuitarTuning.standard)?.number == 5,
            "two clear challenger readings must move the Auto target"
        )
        try expect(
            autoLock.target(in: GuitarTuning.standard)?.number == 5,
            "the Auto lock must expose its selected target"
        )
        try expect(
            TunerTargetResolver.target(
                manualNumber: nil,
                autoTarget: autoLock,
                strings: GuitarTuning.standard
            )?.number == 5,
            "Auto target resolution must use the lock"
        )
        try expect(
            TunerTargetResolver.target(
                manualNumber: 1,
                autoTarget: autoLock,
                strings: GuitarTuning.standard
            )?.number == 1,
            "a manual choice must win over the Auto lock"
        )
        try expect(
            TunerTargetResolver.target(
                manualNumber: 99,
                autoTarget: autoLock,
                strings: GuitarTuning.standard
            )?.number == 5,
            "an invalid manual number must fall back to the Auto lock"
        )

        // A silent/noisy frame must break the challenger sequence without
        // discarding the selected target.
        var pauseLock = AutoTargetLock()
        _ = pauseLock.update(frequency: GuitarTuning.standard[0].frequency, strings: GuitarTuning.standard)
        _ = pauseLock.update(frequency: GuitarTuning.standard[1].frequency, strings: GuitarTuning.standard)
        pauseLock.discardChallenger()
        try expect(
            pauseLock.target(in: GuitarTuning.standard)?.number == 6,
            "a silent frame must preserve the Auto target"
        )
        try expect(
            pauseLock.update(frequency: GuitarTuning.standard[1].frequency, strings: GuitarTuning.standard)?.number == 6,
            "a challenger before a silent frame must not count after it"
        )
        try expect(
            pauseLock.update(frequency: GuitarTuning.standard[1].frequency, strings: GuitarTuning.standard)?.number == 5,
            "two fresh challenger readings must still switch after a silent frame"
        )

        let closeTargets = [
            GuitarString(number: 6, note: "E", octave: 2, frequency: 82.406_889),
            GuitarString(number: 5, note: "F", octave: 2, frequency: 87.307_057)
        ]
        var closeLock = AutoTargetLock()
        _ = closeLock.update(frequency: closeTargets[0].frequency, strings: closeTargets)
        let closeFrequency = closeTargets[0].frequency * pow(2, 55.0 / 1_200.0)
        _ = closeLock.update(frequency: closeFrequency, strings: closeTargets)
        try expect(
            closeLock.update(frequency: closeFrequency, strings: closeTargets)?.number == 6,
            "a target only ten cents closer must not defeat the Auto hysteresis"
        )

        autoLock.reset()
        try expect(autoLock.target(in: GuitarTuning.standard) == nil, "reset must clear the Auto target")
        try expect(
            autoLock.update(frequency: TunerTarget.strings(GuitarTuning.standard, capo: 2)[0].frequency, strings: TunerTarget.strings(GuitarTuning.standard, capo: 2))?.number == 6,
            "the Auto lock must work with capo-shifted targets"
        )

        // The one resolved target must drive both the gauge cents and the
        // reference string. A locked Auto target is deliberately not the
        // nearest string, so these checks fail if either path recomputes one.
        let targetLowE = GuitarTuning.standard[0]
        let targetA = GuitarTuning.standard[1]
        let targetHighE = GuitarTuning.standard[5]
        let lowEReading = TunerReading(frequency: targetLowE.frequency, confidence: 0.9)
        let aReading = TunerReading(frequency: targetA.frequency, confidence: 0.9)

        var targetState = TunerTargetState()
        targetState.observe(frequency: lowEReading.frequency, strings: GuitarTuning.standard)
        try expect(
            targetState.target(in: GuitarTuning.standard)?.number == 6
                && targetState.referenceString(in: GuitarTuning.standard)?.label == "E2",
            "the first Auto reading must aim the gauge and the reference at the low E"
        )
        try expect(
            abs((targetState.cents(for: lowEReading, in: GuitarTuning.standard) ?? 99)) < 0.01,
            "an in-tune low E must read zero cents against its own target"
        )

        // The A string is 500 cents above the low E. While the lock still holds
        // the low E, the gauge must show that distance rather than zero cents
        // against the incidentally nearest string.
        let lockedCents = targetState.cents(for: aReading, in: GuitarTuning.standard) ?? 0
        try expect(
            abs(lockedCents - 500) < 0.01,
            "a locked Auto target must drive the gauge cents, got \(lockedCents)"
        )
        try expect(
            targetState.referenceString(in: GuitarTuning.standard)?.number == 6,
            "the reference must stay on the locked low E while the gauge is held there"
        )

        targetState.observe(frequency: aReading.frequency, strings: GuitarTuning.standard)
        try expect(
            targetState.target(in: GuitarTuning.standard)?.number == 6,
            "one A reading must not move the gauge target off the low E"
        )
        targetState.observe(frequency: aReading.frequency, strings: GuitarTuning.standard)
        try expect(
            targetState.target(in: GuitarTuning.standard)?.number == 5
                && targetState.referenceString(in: GuitarTuning.standard)?.label == "A2",
            "the second A reading must move the gauge and the reference to the A string"
        )
        try expect(
            abs((targetState.cents(for: aReading, in: GuitarTuning.standard) ?? 99)) < 0.01,
            "the gauge must re-zero on the newly resolved target"
        )
        try expect(
            !targetState.isTarget(targetLowE, in: GuitarTuning.standard)
                && targetState.isTarget(targetA, in: GuitarTuning.standard),
            "the string picker highlight must follow the resolved target"
        )

        // A manual pick retargets the gauge and the reference together, even
        // when the heard pitch belongs to another string.
        targetState.select(targetHighE.number)
        try expect(
            targetState.referenceString(in: GuitarTuning.standard)?.label == "E4",
            "a manual pick must choose the reference string"
        )
        let manualCents = targetState.cents(for: lowEReading, in: GuitarTuning.standard) ?? 0
        try expect(
            abs(manualCents + 2_400) < 0.01,
            "a manual high E target must put a low E reading two octaves flat, got \(manualCents)"
        )

        // An invalid manual number falls back to the locked Auto target for both
        // the gauge and the reference; nothing invents a third choice.
        targetState.select(99)
        try expect(
            targetState.referenceString(in: GuitarTuning.standard)?.number == 5
                && abs((targetState.cents(for: aReading, in: GuitarTuning.standard) ?? 99)) < 0.01,
            "an invalid manual number must fall back to the resolved Auto target"
        )

        // Resetting the lock keeps a manual pick, and Auto with no lock has no
        // target, so the gauge has no cents to show.
        targetState.select(targetHighE.number)
        targetState.resetAuto()
        try expect(
            targetState.referenceString(in: GuitarTuning.standard)?.number == 1,
            "resetting the Auto lock must not clear a manual pick"
        )
        targetState.select(nil)
        try expect(
            targetState.target(in: GuitarTuning.standard) == nil
                && targetState.cents(for: aReading, in: GuitarTuning.standard) == nil,
            "Auto with no reading must not guess a target or a cents value"
        )

        // A silent frame keeps the resolved target for the gauge and reference.
        targetState.observe(frequency: lowEReading.frequency, strings: GuitarTuning.standard)
        targetState.discardChallenger()
        try expect(
            targetState.referenceString(in: GuitarTuning.standard)?.number == 6
                && targetState.cents(for: lowEReading, in: GuitarTuning.standard) != nil,
            "a silent frame must keep the reference string and the gauge target"
        )

        // The reference tone is pure math, so CI can check its duration, peak
        // and click-free edges without an audio device.
        let reference = ReferenceTone.samples(
            for: GuitarTuning.standard[0].frequency,
            sampleRate: sampleRate,
            duration: 0.5
        )
        try expect(reference.count == Int(0.5 * sampleRate),
                   "the reference tone must have the requested sample count")
        try expect(reference.allSatisfy { $0.isFinite },
                   "the reference tone must contain only finite samples")
        let referencePeak = reference.map { abs($0) }.max() ?? 0
        try expect(referencePeak > 0.1 && referencePeak <= 0.25,
                   "the reference tone peak should be audible but not clipped, got \(referencePeak)")
        try expect(abs(reference.first ?? 1) < 0.001 && abs(reference.last ?? 1) < 0.001,
                   "the reference tone must fade in and out without clicks")
    }

    private static func sine(
        frequency: Double,
        amplitude: Double = 0.35,
        sampleRate: Double,
        count: Int
    ) -> [Float] {
        (0..<count).map { index in
            Float(amplitude * sin(2 * Double.pi * frequency * Double(index) / sampleRate))
        }
    }

    private static func sum(_ arrays: [[Float]]) -> [Float] {
        guard let count = arrays.first?.count else { return [] }
        return (0..<count).map { index in
            arrays.reduce(0) { $0 + $1[index] }
        }
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw TestFailure(message)
        }
    }

    private struct TestFailure: Error, CustomStringConvertible {
        let message: String
        init(_ message: String) { self.message = message }
        var description: String { message }
    }
}
