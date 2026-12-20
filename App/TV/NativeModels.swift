import CoreML
import Foundation

/// Runs the site's AI models in Core ML (converted at build time by tools/convert.py), for the
/// page's AI shim. Inputs and outputs are float32, in the same shapes as the ONNX files.
final class NativeModels {
    static let shared = NativeModels()

    private struct Spec {
        let resource: String
        let units: MLComputeUnits
    }

    /// Classifiers and finder in float32 on the CPU (same answers as the site); the big AI-photo
    /// detector in float16 on the GPU (it would take far longer on the CPU).
    private let specs: [String: Spec] = [
        "main": Spec(resource: "PyinsectOregon", units: .cpuOnly),
        "lowres": Spec(resource: "PyinsectOregonLowRes", units: .cpuOnly),
        "finder": Spec(resource: "InsectFinder", units: .cpuOnly),
        "aidetect": Spec(resource: "AIDetector", units: .cpuAndGPU),
    ]
    var names: [String] { specs.keys.sorted() }

    private var loaded: [String: MLModel] = [:]
    private let queue = DispatchQueue(label: "pyinsect.models", qos: .userInitiated)

    private func model(_ name: String) throws -> MLModel {
        if let model = loaded[name] { return model }
        guard let spec = specs[name],
              let url = Bundle.main.url(forResource: spec.resource, withExtension: "mlmodelc")
        else { throw NSError(domain: "Pyinsect", code: 1, userInfo: [NSLocalizedDescriptionKey: "no native model \(name)"]) }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = spec.units
        let model = try MLModel(contentsOf: url, configuration: configuration)
        loaded[name] = model
        return model
    }

    /// Loads a model and tells the page its input and output names.
    func describe(_ name: String, done: @escaping (BridgeResponse) -> Void) {
        queue.async {
            do {
                let description = try self.model(name).modelDescription
                done(.json(["inputs": description.inputDescriptionsByName.keys.sorted(),
                            "outputs": description.outputDescriptionsByName.keys.sorted()]))
            } catch {
                done(.error(error.localizedDescription))
            }
        }
    }

    /// Runs a model on one float32 tensor and answers with every output as base64 float32.
    func run(_ name: String, dims: [Int], input: Data, done: @escaping (BridgeResponse) -> Void) {
        queue.async {
            do {
                let model = try self.model(name)
                guard let inputName = model.modelDescription.inputDescriptionsByName.keys.first else {
                    throw NSError(domain: "Pyinsect", code: 2, userInfo: [NSLocalizedDescriptionKey: "model has no input"])
                }
                let count = dims.reduce(1, *)
                guard count * 4 == input.count else {
                    throw NSError(domain: "Pyinsect", code: 3, userInfo: [
                        NSLocalizedDescriptionKey: "input is \(input.count) bytes, expected \(count * 4) for \(dims)"])
                }
                let array = try MLMultiArray(shape: dims.map { NSNumber(value: $0) }, dataType: .float32)
                input.withUnsafeBytes { bytes in
                    array.dataPointer.copyMemory(from: bytes.baseAddress!, byteCount: input.count)
                }
                let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: [inputName: array]))
                var answer: [String: Any] = [:]
                for outputName in output.featureNames {
                    guard let values = output.featureValue(for: outputName)?.multiArrayValue else { continue }
                    var floats = [Float](repeating: 0, count: values.count)
                    for i in 0..<values.count { floats[i] = values[i].floatValue }
                    let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
                    answer[outputName] = ["dims": values.shape.map { $0.intValue }, "data": data.base64EncodedString()]
                }
                done(.json(answer))
            } catch {
                done(.error(error.localizedDescription))
            }
        }
    }
}
