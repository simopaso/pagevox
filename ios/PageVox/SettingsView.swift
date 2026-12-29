import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Settings: the Android app's SettingsDialog.
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var exporting = false
    @State private var importing = false
    @State private var pendingImport: Store.Backup?
    @State private var confirmClear = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    VoicePicker()
                } label: {
                    LabeledContent { Text(voiceName) } label: { Label(L("settings_voice"), systemImage: "waveform") }
                }
                NavigationLink {
                    PronunciationList()
                } label: {
                    LabeledContent {
                        Text(model.store.pronunciations.isEmpty ? "" : "\(model.store.pronunciations.count)")
                    } label: {
                        Label(I("pronunciation_title"), systemImage: "character.bubble")
                    }
                }
                Toggle(isOn: Binding(get: { model.store.hideNowPlaying },
                                     set: { model.store.hideNowPlaying = $0; model.narrator.refreshNowPlaying() })) {
                    Label(I("settings_hide_now_playing"), systemImage: "lock")
                }
            } header: {
                Text(I("settings_reading"))
            } footer: {
                Text(I("settings_hide_now_playing_summary"))
            }

            Section {
                Label {
                    HStack(spacing: 12) {
                        Text(L("menu_home"))
                        // Empty is the built-in manual, which the field says
                        // itself where an address would be.
                        TextField(L("menu_user_manual"), text: Binding(
                            get: { model.store.homeUrl },
                            set: { model.store.homeUrl = $0.trimmingCharacters(in: .whitespaces) }))
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "house")
                }
                Toggle(isOn: Binding(get: { model.store.forceDarkWeb },
                                     set: { model.store.forceDarkWeb = $0; model.applyPageSettings() })) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("settings_dark_web"))
                            Text(L("settings_dark_web_summary")).font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "moon")
                    }
                }
            } header: {
                Text(I("settings_pages"))
            }

            Section {
                Button { exporting = true } label: {
                    SettingsAction(title: L("settings_export"), detail: L("settings_export_summary"),
                                   symbol: "square.and.arrow.up")
                }
                Button { importing = true } label: {
                    SettingsAction(title: L("settings_import"), detail: L("settings_import_summary"),
                                   symbol: "square.and.arrow.down")
                }
                Button { confirmClear = true } label: {
                    SettingsAction(title: L("settings_clear_site_data"), detail: L("settings_clear_site_data_summary"),
                                   symbol: "trash", destructive: true)
                }
            } header: {
                Text(I("settings_data"))
            }

            Section {
                NavigationLink { LicensesView() } label: { Label(L("settings_licenses"), systemImage: "doc.text") }
                Link(destination: URL(string: "https://paso.fi/pagevox-privacy.html")!) {
                    SettingsLink(title: L("settings_privacy"), symbol: "hand.raised")
                }
                Link(destination: URL(string: "https://paypal.me/SimoPaso")!) {
                    SettingsLink(title: L("menu_support_development"), symbol: "heart")
                }
                Button {
                    model.showSettings = false
                    model.showLog = true
                } label: {
                    SettingsLink(title: I("diagnostics"), symbol: "stethoscope")
                }
            } header: {
                Text(I("settings_about"))
            } footer: {
                Text("PageVox " + appVersion)
            }
        }
        .navigationTitle(L("settings_title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(L("close")) { model.showSettings = false }
            }
        }
        .fileExporter(isPresented: $exporting, document: BackupDocument(data: model.store.exportBackup()),
                      contentType: .json, defaultFilename: backupName) { result in
            message = L((try? result.get()) != nil ? "export_done" : "export_failed")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText, .data]) { result in
            guard let url = try? result.get() else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url), let backup = Store.parseBackup(data) {
                pendingImport = backup
            } else {
                message = L("import_invalid")
            }
        }
        .alert(L("import_confirm_title"), isPresented: Binding(get: { pendingImport != nil },
                                                             set: { if !$0 { pendingImport = nil } })) {
            Button(L("cancel"), role: .cancel) { pendingImport = nil }
            Button(L("import_confirm"), role: .destructive) {
                if let b = pendingImport {
                    model.store.apply(b)
                    model.applyPageSettings()
                    message = L("import_done")
                }
                pendingImport = nil
            }
        } message: {
            Text(L("import_confirm_message") + "\n\n" +
                 L("import_confirm_counts", pendingImport?.bookmarks.count ?? 0, pendingImport?.history.count ?? 0))
        }
        .alert(L("clear_site_data_title"), isPresented: $confirmClear) {
            Button(L("cancel"), role: .cancel) {}
            Button(L("clear_site_data_confirm"), role: .destructive) {
                SessionCookies.shared.forget()
                WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                        modifiedSince: .distantPast) {}
            }
        } message: {
            Text(L("clear_site_data_message"))
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        }
    }

    private var voiceName: String {
        if let label = KokoroVoices.label(of: model.store.selectedVoice) { return "Kokoro " + label }
        guard let v = Voices.voice(id: model.store.selectedVoice) else { return L("settings_voice_system_default") }
        return v.name
    }

    /// "1.7 (11)": the build number tells two builds of one version apart.
    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }

    private var backupName: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return "pagevox-backup-\(f.string(from: Date())).json"
    }
}

/// A row of Settings that does something: what it does, and a line about it, in
/// the text's own colours. The system's blue for a whole two-line row read as a
/// wall of links.
private struct SettingsAction: View {
    let title: String
    let detail: String
    let symbol: String
    var destructive = false

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(destructive ? Color.red : Color.primary)
                // The colour itself: ".secondary" inside a button is a pale
                // shade of the button's tint, not the grey of the other rows.
                Text(detail).font(.caption).foregroundStyle(Color.secondary)
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(destructive ? Color.red : Color.accentColor)
        }
    }
}

/// A one-line row that leads somewhere: the words in the text's colour, the symbol
/// in the app's.
private struct SettingsLink: View {
    let title: String
    let symbol: String

    var body: some View {
        Label {
            Text(title).foregroundStyle(Color.primary)
        } icon: {
            Image(systemName: symbol).foregroundStyle(Color.accentColor)
        }
    }
}

/// The pronunciation list: words and names the voice gets wrong, and what to say
/// in their place. The rules of matching are Pronunciation.kt's.
struct PronunciationList: View {
    @EnvironmentObject private var model: AppModel
    @FocusState private var focused: UUID?

    var body: some View {
        // By hand: the store is a constant of the model, which "$model.store" can't
        // reach through.
        let entries = Binding(get: { model.store.pronunciations }, set: { model.store.pronunciations = $0 })
        List {
            Section {
                ForEach(entries) { $entry in
                    HStack(spacing: 10) {
                        VStack(spacing: 6) {
                            TextField(I("pronunciation_word"), text: $entry.word)
                                .font(.body.weight(.medium))
                                .focused($focused, equals: entry.id)
                            TextField(I("pronunciation_say_as"), text: $entry.sayAs)
                                .foregroundStyle(.secondary)
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        Button { hear(entry) } label: {
                            Image(systemName: "speaker.wave.2")
                                .frame(width: 36, height: 36)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.borderless)
                        .disabled(entry.sayAs.trimmingCharacters(in: .whitespaces).isEmpty || model.narrator.isPlaying)
                        .accessibilityLabel(I("pronunciation_hear"))
                    }
                }
                .onDelete { offsets in
                    // Out of the field first: a row deleted from under the cursor
                    // has been a crash in SwiftUI before.
                    focused = nil
                    model.store.pronunciations.remove(atOffsets: offsets)
                }
                Button {
                    let entry = Pronunciation(word: "", sayAs: "")
                    model.store.pronunciations.append(entry)
                    focused = entry.id
                } label: {
                    Label(I("pronunciation_add"), systemImage: "plus")
                }
            } footer: {
                Text(I("pronunciation_about"))
            }
        }
        .navigationTitle(I("pronunciation_title"))
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            // Rows that were added and left empty go; then the page being read
            // takes the list into use.
            model.store.pronunciations.removeAll { $0.word.trimmingCharacters(in: .whitespaces).isEmpty }
            model.narrator.pronunciationsChanged()
        }
    }

    /// The replacement in the reading voice, so it can be tuned by ear.
    private func hear(_ entry: Pronunciation) {
        let selected = model.store.selectedVoice
        if let name = KokoroVoices.name(of: selected), KokoroVoices.shared.isUsable {
            KokoroVoices.shared.sample(name, text: entry.sayAs)
        } else {
            let system = KokoroVoices.name(of: selected) == nil ? selected : ""
            let voice = Voices.forPage(language: model.narrator.language, selected: system)
            VoicePicker.Preview.say(voice, text: entry.sayAs)
        }
    }
}

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) { data = configuration.file.regularFileContents ?? Data() }

    func fileWrapper(configuration: WriteConfiguration) -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Automatic (the best installed voice for each page's language), or one voice.
/// Voices are grouped by language, the interface language's first, and within a
/// language the best first: the small ones that come with the phone are poor, and
/// the good ones have to be downloaded in the iPhone's Settings, which the footer
/// says. An app can't open that page or download a voice itself.
///
/// The Kokoro voices come first after Automatic: they are the app's own, far better
/// than what the phone has, and the one thing here that the app does download.
struct VoicePicker: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var kokoro = KokoroVoices.shared
    /// The download is 150 MB to fetch again: deleting it asks first.
    @State private var confirmDelete = false

    var body: some View {
        let groups = Dictionary(grouping: Voices.all, by: \.language)
        let mine = Locale.current.language.languageCode?.identifier ?? "en"
        let languages = groups.keys.sorted { a, b in
            let am = a.hasPrefix(mine), bm = b.hasPrefix(mine)
            if am != bm { return am }
            return displayName(a) < displayName(b)
        }
        List {
            Section {
                row(id: "", name: L("settings_voice_system_default"), detail: I("voice_automatic_detail"))
            } footer: {
                Text(I("voices_hint"))
            }
            Section {
                ForEach(KokoroVoices.all) { v in
                    row(id: v.id, name: v.label, detail: nil)
                }
                if kokoro.state != .notDownloaded {
                    Button(I("kokoro_delete"), role: .destructive) { confirmDelete = true }
                        .confirmationDialog(I("kokoro_delete"), isPresented: $confirmDelete, titleVisibility: .visible) {
                            Button(I("kokoro_delete"), role: .destructive) {
                                // Before the files go: a chosen Kokoro voice
                                // would download them again at the next play.
                                if KokoroVoices.name(of: model.store.selectedVoice) != nil {
                                    model.store.selectedVoice = ""
                                    model.narrator.voiceChanged()
                                }
                                kokoro.delete()
                            }
                            Button(L("cancel"), role: .cancel) {}
                        }
                }
            } header: {
                Text(I("kokoro_title"))
            } footer: {
                Text(I("kokoro_about") + " " + kokoroStatus)
            }
            ForEach(languages, id: \.self) { lang in
                Section(displayName(lang)) {
                    ForEach(groups[lang]!.sorted { (Voices.rank($1), $0.name) < (Voices.rank($0), $1.name) }, id: \.identifier) { v in
                        row(id: v.identifier, name: v.name, detail: quality(v))
                    }
                }
            }
        }
        .navigationTitle(L("settings_voice"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(id: String, name: String, detail: String?) -> some View {
        Button {
            model.store.selectedVoice = id
            if let name = KokoroVoices.name(of: id) {
                // The download starts here, where the footer says what it costs.
                kokoro.prepare(now: true)
                // While a page is being read, the page is the sample.
                if !model.narrator.isPlaying { kokoro.sample(name) }
            }
            model.narrator.voiceChanged()
            if let v = Voices.voice(id: id) { Preview.say(v) }
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(name)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if model.store.selectedVoice == id {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                        .accessibilityLabel(L("state_selected"))
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var kokoroStatus: String {
        switch kokoro.state {
        case .notDownloaded: return I("kokoro_not_downloaded")
        case .downloading(let fraction): return String(format: I("kokoro_downloading"), Int(fraction * 100))
        case .preparing: return I("kokoro_preparing")
        case .downloaded, .ready:
            return kokoro.megabytes > 0 ? String(format: I("kokoro_downloaded"), kokoro.megabytes) : ""
        case .failed(let why): return String(format: I("kokoro_failed"), why)
        }
    }

    private func displayName(_ code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? code
    }

    private func quality(_ v: AVSpeechSynthesisVoice) -> String? {
        switch v.quality {
        case .premium: return I("voice_premium")
        case .enhanced: return I("voice_enhanced")
        default: return nil
        }
    }

    /// A word in the chosen voice, so choosing is hearing.
    @MainActor
    enum Preview {
        static let synthesizer = AVSpeechSynthesizer()
        static func say(_ voice: AVSpeechSynthesisVoice?, text: String = "PageVox") {
            synthesizer.stopSpeaking(at: .immediate)
            let u = AVSpeechUtterance(string: text)
            if let voice { u.voice = voice }
            synthesizer.speak(u)
        }
    }
}

private struct LicensesView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(L("licenses_intro"))
                Text("PageVox — Apache License 2.0\nKotlin Standard Library — Apache License 2.0\n"
                     + "FluidAudio — Apache License 2.0\nKokoro-82M voice model (hexgrad) — Apache License 2.0")
                    .font(.callout)
                Text(L("licenses_apache_heading")).font(.headline)
                Text(apacheText).font(.caption.monospaced())
            }
            .padding()
        }
        .navigationTitle(L("settings_licenses"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var apacheText: String {
        guard let url = Bundle.main.url(forResource: "apache-2.0", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return "See https://www.apache.org/licenses/LICENSE-2.0"
        }
        return text
    }
}
