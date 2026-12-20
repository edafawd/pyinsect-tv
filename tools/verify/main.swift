// Runs the app's own identification code (App/Shared) on photos and prints one JSON line each,
// in the same format as tools/reference.py, so the build can compare the two.
//   verify MODEL_FOLDER PHOTO...
import Foundation

let arguments = CommandLine.arguments
let identifier = try Identifier(folder: URL(fileURLWithPath: arguments[1]))
for path in arguments.dropFirst(2) {
    let url = URL(fileURLWithPath: path)
    let result = try identifier.identify(photoData: try Data(contentsOf: url))
    let line: [String: Any] = [
        "photo": url.lastPathComponent,
        "lowRes": result.usedLowResModel,
        "top3": result.guesses.map { [identifier.index(of: $0.id)!, $0.confidence] as [Any] },
        "sim": result.similarity,
        "verdict": "\(result.verdict)",
    ]
    let json = try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys])
    print(String(data: json, encoding: .utf8)!)
}
