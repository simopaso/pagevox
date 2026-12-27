import AppIntents
import Foundation

// PageVox in Shortcuts, on the Action button and for Siri. An iPhone app can't be
// the system's browser without Apple's entitlement, and has no headphone-button
// resume after iOS has closed it; these actions are what iOS offers instead.
//
// The three playback ones are AudioPlaybackIntents, which iOS runs in the background
// and lets start sound: "Continue reading" on the Action button reads on with the
// phone in a pocket, in an app that may have just been started for it.

private func words(_ key: String.LocalizationValue) -> LocalizedStringResource {
    LocalizedStringResource(key, table: "iOS")
}

enum ReadingError: Error, CustomLocalizedStringResourceConvertible {
    case nothingToRead

    var localizedStringResource: LocalizedStringResource { words("intent_nothing") }
}

struct ContinueReadingIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("intent_continue", table: "iOS")
    static let description = IntentDescription(LocalizedStringResource("intent_continue_about", table: "iOS"))

    @MainActor
    func perform() async throws -> some IntentResult {
        guard await AppModel.shared.startReading() else { throw ReadingError.nothingToRead }
        return .result()
    }
}

struct PauseReadingIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("intent_pause", table: "iOS")

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.narrator.pause()
        return .result()
    }
}

struct ToggleReadingIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("intent_toggle", table: "iOS")

    @MainActor
    func perform() async throws -> some IntentResult {
        let model = AppModel.shared
        if model.narrator.isPlaying {
            model.narrator.pause()
        } else if !(await model.startReading()) {
            throw ReadingError.nothingToRead
        }
        return .result()
    }
}

/// "Read page aloud" with a link: for a shortcut in the share sheet, or one that
/// reads the morning's article.
struct ReadPageIntent: AppIntent {
    static let title = LocalizedStringResource("intent_read_page", table: "iOS")
    static let description = IntentDescription(LocalizedStringResource("intent_read_page_about", table: "iOS"))
    static let openAppWhenRun = true

    @Parameter(title: LocalizedStringResource("intent_page", table: "iOS"))
    var page: URL

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.openAndRead(page.absoluteString)
        return .result()
    }
}

struct PageVoxShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ContinueReadingIntent(),
                    phrases: ["Continue reading in \(.applicationName)", "Read on in \(.applicationName)"],
                    shortTitle: LocalizedStringResource("intent_continue", table: "iOS"),
                    systemImageName: "play.fill")
        AppShortcut(intent: ToggleReadingIntent(),
                    phrases: ["Play or pause \(.applicationName)"],
                    shortTitle: LocalizedStringResource("intent_toggle", table: "iOS"),
                    systemImageName: "playpause.fill")
        AppShortcut(intent: PauseReadingIntent(),
                    phrases: ["Pause \(.applicationName)"],
                    shortTitle: LocalizedStringResource("intent_pause", table: "iOS"),
                    systemImageName: "pause.fill")
    }
}
