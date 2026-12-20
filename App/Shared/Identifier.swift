import CoreML
import Foundation

/// One class the model knows, in output order (classes.json, copied from the site).
struct InsectClass: Decodable {
    let id: String
    let commonName: String
    let scientificName: String
    let invasive: Bool?
}

struct Guess {
    let id: String
    let commonName: String
    let scientificName: String
    let invasive: Bool
    /// 0-100.
    let confidence: Double
}

enum Verdict {
    /// The best guess can be trusted.
    case identified
    /// The model doesn't know this insect ("other_insect", or too unlike every known insect).
    case notInList
    /// The model isn't sure enough.
    case unsure
}

struct Identification {
    let guesses: [Guess]
    let similarity: Double
    let usedLowResModel: Bool
    let verdict: Verdict
}

/// Settings of the Pyinsect 2.8 Oregon (damagefix2) models. They match the site's modelConfig.ts.
private struct ModelSettings {
    let resource: String
    /// Photos less similar than this to every known insect are not identified.
    let minSimilarity: Double
}

private let mainModel = ModelSettings(
    resource: "PyinsectOregon", minSimilarity: 0.49750953912734985)
private let lowResModel = ModelSettings(
    resource: "PyinsectOregonLowRes", minSimilarity: 0.44701600074768066)
/// Photos with a shorter side below this many pixels use the low-res model.
private let lowResMaxSide = 200
private let minConfidence = 50.0
private let otherInsectID = "other_insect"
private let emeraldAshBorerID = "agrilus_planipennis"
/// The emerald ash borer always counts at this confidence, even in poor photos.
private let emeraldAshBorerMinConfidence = 60.0

final class Identifier {
    let classes: [InsectClass]
    private let modelFolder: URL
    private var models: [String: MLModel] = [:]
    private let lock = NSLock()

    /// - Parameter folder: Folder with classes.json and the compiled .mlmodelc models.
    init(folder: URL) throws {
        modelFolder = folder
        let data = try Data(contentsOf: folder.appendingPathComponent("classes.json"))
        classes = try JSONDecoder().decode([InsectClass].self, from: data)
    }

    private func model(_ settings: ModelSettings) throws -> MLModel {
        if let model = models[settings.resource] { return model }
        let configuration = MLModelConfiguration()
        // Float32 on the CPU gives the same scores as the site; the Apple TV HD has no Neural Engine.
        configuration.computeUnits = .cpuOnly
        let url = modelFolder.appendingPathComponent(settings.resource + ".mlmodelc")
        let model = try MLModel(contentsOf: url, configuration: configuration)
        models[settings.resource] = model
        return model
    }

    /// Identifies the insect or damage in a photo file. Slow: call it off the main thread.
    func identify(photoData: Data, orientation: UInt32? = nil) throws -> Identification {
        lock.lock()
        defer { lock.unlock() }

        let photo = try decodePhoto(photoData, orientation: orientation)
        let isSmall = min(photo.width, photo.height) < lowResMaxSide
        let settings = isSmall ? lowResModel : mainModel

        let input = try MLMultiArray(
            shape: [1, 3, NSNumber(value: inputSide), NSNumber(value: inputSide)],
            dataType: .float32)
        preprocess(photo, into: input.dataPointer.bindMemory(
            to: Float.self, capacity: 3 * inputSide * inputSide))

        let output = try model(settings).prediction(
            from: MLDictionaryFeatureProvider(dictionary: ["input": input]))
        guard let logits = output.featureValue(for: "logits")?.multiArrayValue,
              let sim = output.featureValue(for: "sim")?.multiArrayValue
        else { throw PhotoError.unreadable }

        let scores = (0..<logits.count).map { logits[$0].doubleValue }
        let top = scores.max() ?? 0
        let exponentials = scores.map { exp($0 - top) }
        let total = exponentials.reduce(0, +)
        let guesses = exponentials.enumerated()
            .map { index, value -> Guess in
                let known = classes[index]
                return Guess(
                    id: known.id, commonName: known.commonName,
                    scientificName: known.scientificName,
                    invasive: known.invasive ?? false, confidence: value / total * 100)
            }
            .sorted { $0.confidence > $1.confidence }
            .prefix(3)

        let similarity = sim[0].doubleValue
        return Identification(
            guesses: Array(guesses),
            similarity: similarity,
            usedLowResModel: isSmall,
            verdict: verdict(best: guesses.first!, similarity: similarity, settings: settings))
    }

    /// Same rules as the site (identifyPhoto.ts) and executor v5.
    private func verdict(best: Guess, similarity: Double, settings: ModelSettings) -> Verdict {
        if best.id == emeraldAshBorerID && best.confidence >= emeraldAshBorerMinConfidence {
            return .identified
        }
        if best.id == otherInsectID || similarity < settings.minSimilarity { return .notInList }
        if best.confidence < minConfidence { return .unsure }
        return .identified
    }

    /// Index of a class in the model's output order (for tests).
    func index(of id: String) -> Int? { classes.firstIndex { $0.id == id } }
}
