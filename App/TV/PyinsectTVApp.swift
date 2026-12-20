import Foundation

/// The models and class list for the offline identifier, loaded once from the app bundle.
enum Shared {
    static let identifier: Result<Identifier, Error> = Result {
        try Identifier(folder: Bundle.main.resourceURL!)
    }
}
