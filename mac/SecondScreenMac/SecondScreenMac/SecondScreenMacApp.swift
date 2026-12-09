import SwiftUI

@main
struct SecondScreenMacApp: App {
    var body: some Scene {
        // "Window" (not WindowGroup): only one window, so only one server uses the port.
        Window("Second Screen", id: "main") {
            ContentView()
        }
    }
}
