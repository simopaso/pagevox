import SwiftUI

// A trial, not the port: it exists to answer, on a real iPhone, whether a page can
// be read aloud with the screen locked and driven from the lock screen, before any
// of the Android app's logic is carried over.
@main
struct PageVoxTrialApp: App {
    @StateObject private var narrator = Narrator()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(narrator)
        }
    }
}
