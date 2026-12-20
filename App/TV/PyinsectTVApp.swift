import SwiftUI

@main
struct PyinsectTVApp: App {
    var body: some Scene {
        WindowGroup {
            PhotoGridView()
        }
    }
}

/// The models and class list, loaded once from the app bundle.
enum Shared {
    static let identifier: Result<Identifier, Error> = Result {
        try Identifier(folder: Bundle.main.resourceURL!)
    }
}
