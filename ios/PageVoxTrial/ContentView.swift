import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject private var narrator: Narrator
    @StateObject private var web = WebStore()
    @State private var address = "https://en.wikipedia.org/wiki/Speech_synthesis"
    @State private var showLog = false
    @State private var preparing = false
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Address", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($addressFocused)
                    .onSubmit { web.open(address) }
                Button {
                    showLog = true
                } label: {
                    Image(systemName: "list.bullet.rectangle")
                }
                .accessibilityLabel("Log")
            }
            .padding(8)

            WebView(webView: web.webView)

            controls
        }
        .onAppear { web.open(address) }
        .onChange(of: web.url) { _, new in
            if !addressFocused { address = new }
        }
        .sheet(isPresented: $showLog) {
            LogView(lines: narrator.log)
        }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            if !narrator.sentences.isEmpty {
                Text(narrator.sentences[min(narrator.index, narrator.sentences.count - 1)])
                    .font(.footnote)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(narrator.index + 1) / \(narrator.sentences.count)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Picker("Speech", selection: $narrator.engineMode) {
                ForEach(SpeechEngine.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            HStack(spacing: 36) {
                Button { narrator.skip(by: -1) } label: {
                    Image(systemName: "backward.fill")
                }
                .accessibilityLabel("Previous sentence")
                Button {
                    Task { await togglePlay() }
                } label: {
                    if preparing {
                        ProgressView()
                    } else {
                        Image(systemName: narrator.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 52))
                    }
                }
                .frame(width: 56, height: 56)
                .accessibilityLabel(narrator.isPlaying ? "Pause" : "Play")
                Button { narrator.skip(by: 1) } label: {
                    Image(systemName: "forward.fill")
                }
                .accessibilityLabel("Next sentence")
            }
            .font(.title2)
        }
        .padding()
        .background(.bar)
    }

    private func togglePlay() async {
        if narrator.isPlaying {
            narrator.pause()
            return
        }
        let here = web.url
        if narrator.pageURL != here || narrator.sentences.isEmpty {
            preparing = true
            defer { preparing = false }
            guard let ex = await web.extract() else {
                narrator.note("Couldn't read the page's text")
                return
            }
            let sentences = PageText.sentences(of: ex)
            guard !sentences.isEmpty else {
                narrator.note("The page has no text to read")
                return
            }
            narrator.load(
                url: here,
                title: web.title.isEmpty ? here : web.title,
                language: ex.lang.isEmpty ? nil : ex.lang,
                sentences: sentences
            )
        }
        narrator.play()
    }
}

/// The trial's report: what happened while the screen was off. Copy it and paste
/// it into the chat.
struct LogView: View {
    let lines: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(Array(lines.enumerated().reversed()), id: \.offset) { item in
                Text(item.element)
                    .font(.caption.monospaced())
            }
            .navigationTitle("Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Copy") { UIPasteboard.general.string = lines.joined(separator: "\n") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
