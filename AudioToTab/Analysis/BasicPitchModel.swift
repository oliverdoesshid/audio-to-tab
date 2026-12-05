import CoreML
import Foundation

enum TranscriptionError: LocalizedError {
    case modelUnavailable
    case unexpectedModelSignature(String)
    case emptyResult

    var errorDescription: String? {
        switch self {
        case .modelUnavailable:
            return "The on-device transcription model isn't in the app bundle. Add Resources/nmp.mlpackage back to the target and rebuild."
        case .unexpectedModelSignature(let detail):
            return "The transcription model didn't look like Basic Pitch. \(detail)"
        case .emptyResult:
            return "No notes were detected. Try a cleaner recording, a solo instrument, or a longer clip."
        }
    }
}

/// Thin wrapper around Spotify's Basic Pitch NMP network, bundled as `nmp.mlpackage`.
///
/// The package also emits a `Identity` contour tensor (264 bins) that only feeds
/// pitch bends; the tab never needs it, so it is not read.
///
/// Signature (Apache-2.0, see Resources/BASIC_PITCH_LICENSE.txt):
///   input  `input_2`     Float32 [1, 43844, 1]  — 22.05 kHz mono, ~2 s
///   outputs `Identity_1` [1, 172, 88]  note activations, 88 keys from A0
///           `Identity_2` [1, 172, 88]  onset activations
struct BasicPitchModel {
    struct Output {
        var note: [Float]
        var onset: [Float]
    }

    private static let resourceName = "nmp"
    private static let noteOutput = "Identity_1"
    private static let onsetOutput = "Identity_2"

    /// True when the model is in the bundle — without loading or compiling it, so
    /// the UI can ask this freely.
    static var isBundled: Bool {
        Bundle.main.url(forResource: resourceName, withExtension: "mlmodelc") != nil
            || Bundle.main.url(forResource: resourceName, withExtension: "mlpackage") != nil
    }

    private let model: MLModel
    private let inputName: String

    /// Throws `.modelUnavailable` when the model isn't bundled, so callers have one
    /// failure channel to handle instead of an optional and an error.
    static func load() throws -> BasicPitchModel {
        guard let url = modelURL() else { throw TranscriptionError.modelUnavailable }

        let configuration = MLModelConfiguration()
        // The network is tiny; the Neural Engine keeps the rest of the phone cool.
        configuration.computeUnits = .cpuAndNeuralEngine
        let model = try MLModel(contentsOf: url, configuration: configuration)
        return try make(model)
    }

    private static func modelURL() -> URL? {
        let bundle = Bundle.main
        if let compiled = bundle.url(forResource: resourceName, withExtension: "mlmodelc") {
            return compiled
        }
        // Xcode normally compiles .mlpackage at build time. If the package was
        // copied verbatim (for example through a folder reference) compile it now.
        if let package = bundle.url(forResource: resourceName, withExtension: "mlpackage") {
            return try? MLModel.compileModel(at: package)
        }
        return nil
    }

    /// Reads the signature out of the model before anything tries to run it, so a
    /// mismatch fails with a sentence instead of a shape error mid-prediction.
    private static func make(_ model: MLModel) throws -> BasicPitchModel {
        let inputs = model.modelDescription.inputDescriptionsByName
        guard let input = inputs.first(where: { $0.value.type == .multiArray })?.key else {
            throw TranscriptionError.unexpectedModelSignature("It has no array input.")
        }

        // One known model ships with the app, so a clear failure beats guessing
        // which of two 88-bin tensors is the onset one.
        let outputs = model.modelDescription.outputDescriptionsByName
        let missing = [noteOutput, onsetOutput].filter { outputs[$0] == nil }
        guard missing.isEmpty else {
            throw TranscriptionError.unexpectedModelSignature(
                "Missing \(missing.joined(separator: " and ")); found \(outputs.keys.sorted().joined(separator: ", "))."
            )
        }

        return BasicPitchModel(model: model, inputName: input)
    }

    /// Runs one ~2 s window. `window.count` must equal `BasicPitchPipeline.audioNSamples`.
    func predict(window: [Float]) throws -> Output {
        // `shape:` takes `[NSNumber]`, which an `[Int]` literal will not convert to.
        let shape = [1, window.count, 1].map { NSNumber(value: $0) }
        let array = try MLMultiArray(shape: shape, dataType: .float32)
        // Storage for a Float32 array is already bound to Float; binding it again
        // would be undefined behaviour, so assume the existing binding.
        let destination = array.dataPointer.assumingMemoryBound(to: Float.self)
        window.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            destination.update(from: base, count: source.count)
        }

        let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(multiArray: array)])
        let prediction = try model.prediction(from: provider)

        return Output(
            note: try floats(from: prediction, name: Self.noteOutput),
            onset: try floats(from: prediction, name: Self.onsetOutput)
        )
    }

    private func floats(from prediction: MLFeatureProvider, name: String) throws -> [Float] {
        guard let value = prediction.featureValue(for: name)?.multiArrayValue else {
            throw TranscriptionError.unexpectedModelSignature("Missing the \(name) output.")
        }
        guard value.dataType == .float32 else {
            throw TranscriptionError.unexpectedModelSignature("The \(name) output isn't Float32.")
        }
        let pointer = value.dataPointer.assumingMemoryBound(to: Float.self)
        return Array(UnsafeBufferPointer(start: pointer, count: value.count))
    }
}
