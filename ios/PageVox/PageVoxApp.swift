import SwiftUI

/// PageVox for iPhone: a browser that reads pages aloud. The Android app's text
/// logic and page scripts are shared (ios/shared); the browser, the voice and the
/// interface are the iPhone's own.
@main
struct PageVoxApp: App {
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                // pagevox://open?url=… from a Shortcut or another app.
                .onOpenURL { model.openExternal($0) }
        }
    }
}
