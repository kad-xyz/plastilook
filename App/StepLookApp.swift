import SwiftUI

@main
struct StepLookApp: App {
    private let title = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ""

    var body: some Scene {
        // The only window: closing it quits the app. Its size is the size of the content.
        Window(title, id: "main") {
            ContentView()
        }
        .windowResizability(.contentSize)
    }
}
