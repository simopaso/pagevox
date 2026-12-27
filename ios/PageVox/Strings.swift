import Foundation

// The interface's words. Keys are the Android app's string resource names: the
// Localizable tables are generated from app/src/main/res/values*/strings.xml at
// build time (ios/tools/android_strings.py), so both apps say the same thing in
// the same five languages. What only the iPhone app needs is in iOS.strings.

/// An Android string resource by name.
func L(_ key: String) -> String {
    NSLocalizedString(key, comment: "")
}

/// An Android string resource with format arguments (%1$d, %1$@ …).
func L(_ key: String, _ args: CVarArg...) -> String {
    String(format: NSLocalizedString(key, comment: ""), locale: Locale.current, arguments: args)
}

/// A string only the iPhone app has.
func I(_ key: String) -> String {
    NSLocalizedString(key, tableName: "iOS", comment: "")
}

/// "18 min left", "1 h 5 min left": the library's rough readout, no seconds.
/// Same steps as the Android app's timeLeftOf.
func timeLeftText(ms: Int64) -> String {
    if ms <= 0 { return L("time_left_almost_done") }
    if ms < 60_000 { return L("time_left_under_a_minute") }
    let minutes = Int(ms / 60_000)
    if minutes < 60 { return L("time_left_minutes", minutes) }
    if minutes % 60 == 0 { return L("time_left_hours", minutes / 60) }
    return L("time_left_hours_minutes", minutes / 60, minutes % 60)
}
