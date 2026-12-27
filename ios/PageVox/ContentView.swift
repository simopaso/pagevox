import SwiftUI

/// From this width (an open iPhone Duo, an iPad) the library or the contents open as
/// a panel beside the page, and the toolbar shows more buttons. The Android app's
/// breakpoint.
private let wideLayoutWidth: CGFloat = 600

/// The controls are one system toolbar, never a bar drawn by hand: on iPhone Duo
/// the status bar is a column at the side of the screen, and iOS stacks a
/// *system* toolbar's buttons in that column under the clock. A bar of our own
/// stays inside the safe area and leaves the column as an empty strip. Where there
/// is no such column the same toolbar is an ordinary bar at the bottom.
struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var phase

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= wideLayoutWidth
            NavigationStack {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        AddressBar()
                        page
                        Scrubber()
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                    }
                    if wide && (model.showLibrary || model.showContents) { panel }
                }
                .animation(.spring(duration: 0.35), value: model.showLibrary || model.showContents)
                // The page's own colour, out to every edge and behind the status
                // bar's column, so the page and the controls are one surface.
                .background(model.page.pageColor.ignoresSafeArea())
                .toolbar(.hidden, for: .navigationBar)
                .toolbar { ReadingToolbar(model: model, wide: wide) }
            }
            .sheet(isPresented: sheetBinding(!wide, \.showLibrary)) {
                // Full height at once, as on Android: half a sheet of history is
                // a list to scroll before it is a list to read.
                NavigationStack { LibraryView(inPanel: false) }
                    .presentationDetents([.large])
                    .preferredColorScheme(model.page.systemScheme)
            }
            .sheet(isPresented: sheetBinding(!wide, \.showContents)) {
                NavigationStack { ContentsView(inPanel: false) }
                    .presentationDetents([.large])
                    .preferredColorScheme(model.page.systemScheme)
            }
        }
        .sheet(isPresented: $model.showSettings) {
            NavigationStack { SettingsView() }.preferredColorScheme(model.page.systemScheme)
        }
        .sheet(isPresented: $model.showLog) {
            NavigationStack { LogView() }.preferredColorScheme(model.page.systemScheme)
        }
        // The clock and the buttons lie on the page's colour, so they follow the
        // page: dark on a white page even when the phone is in dark mode.
        .preferredColorScheme(model.page.chromeScheme)
        .onChange(of: phase) { _, p in model.sceneActive(p == .active) }
    }

    /// The library and contents are sheets on a narrow screen and a panel beside the
    /// page on a wide one; folding moves an open one from one to the other.
    private func sheetBinding(_ enabled: Bool, _ key: ReferenceWritableKeyPath<AppModel, Bool>) -> Binding<Bool> {
        Binding(get: { enabled && model[keyPath: key] }, set: { model[keyPath: key] = $0 })
    }

    private var page: some View {
        ZStack(alignment: .top) {
            PageView(controller: model.page)
            if model.page.isLoading {
                ProgressView(value: model.page.progress)
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
            }
        }
    }

    private var panel: some View {
        Group {
            if model.showContents { ContentsView(inPanel: true) } else { LibraryView(inPanel: true) }
        }
        .frame(width: 320)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .padding(.vertical, 12)
        .padding(.horizontal, 8)
        .transition(.move(edge: .trailing).combined(with: .opacity))
    }
}

// MARK: - Controls

/// The reading controls. Every item is a plain symbol button or menu, which is
/// what iOS will stack vertically; text or custom-drawn items stay horizontal.
///
/// The column has room for nine on an open iPhone Duo. With ten, iOS moved two of
/// them (the library and the contents) into an overflow menu of its own, a second
/// "…" under ours. So there are nine at most: Forward lives in the menu (a swipe
/// from the screen's edge goes forward too), and our menu has its own symbol,
/// since iOS keeps "…" for what it overflows itself in a tighter pose. Then the
/// playing buttons and the menu are the last to go.
private struct ReadingToolbar: ToolbarContent {
    @ObservedObject var model: AppModel
    let wide: Bool

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .bottomBar) {
            Button(L("nav_back"), systemImage: "chevron.backward") { model.page.goBack() }
                .disabled(!model.page.canGoBack)
            if wide {
                Button(L("menu_up_one_level"), systemImage: "arrow.up") { model.goUp() }
                    .disabled(!model.canGoUp)
                Button(L("menu_home"), systemImage: "house") { model.goHome() }
            }
        }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) { SkipButton(model: model, forward: false) }
            .visibilityPriority(.high)
        ToolbarItem(placement: .bottomBar) { PlayButton(model: model) }
            .visibilityPriority(.high)
        ToolbarItem(placement: .bottomBar) { SkipButton(model: model, forward: true) }
            .visibilityPriority(.high)
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItemGroup(placement: .bottomBar) {
            Button(L("menu_library"), systemImage: "books.vertical") {
                model.showContents = false
                model.showLibrary.toggle()
            }
            if wide {
                Button(L("panel_contents"), systemImage: "list.bullet") {
                    model.showLibrary = false
                    model.showContents.toggle()
                }
            }
        }
        ToolbarItem(placement: .bottomBar) { MoreMenu(model: model, compact: !wide) }
            .visibilityPriority(.high)
    }
}

/// Previous/next sentence. Held, it offers the section: a system toolbar button
/// has no long-press action of its own, only a menu.
private struct SkipButton: View {
    @ObservedObject var model: AppModel
    let forward: Bool

    var body: some View {
        Menu {
            Button(L(forward ? "next_section" : "previous_section"),
                   systemImage: forward ? "forward.end.fill" : "backward.end.fill") {
                model.narrator.skipSection(forward)
            }
        } label: {
            Label(L(forward ? "next_sentence" : "previous_sentence"),
                  systemImage: forward ? "forward.fill" : "backward.fill")
        } primaryAction: {
            model.narrator.skipSentence(forward ? 1 : -1)
        }
    }
}

/// Play/pause, in the app's indigo with a white symbol in light and dark alike.
private struct PlayButton: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let playing = model.narrator.isPlaying
        Button { model.togglePlay() } label: {
            Label(L("play_pause"), systemImage: model.busy ? "hourglass" : playing ? "pause.fill" : "play.fill")
                .contentTransition(.symbolEffect(.replace))
        }
        .sensoryFeedback(.impact(weight: .light), trigger: playing)
        .buttonStyle(.glassProminent)
        .tint(Color(red: 0.34, green: 0.32, blue: 0.84))
        .accessibilityValue(model.busy ? L("loading") : "")
    }
}

/// ⋯: the rest. On a narrow screen it also holds what a wide one shows as buttons.
private struct MoreMenu: View {
    @ObservedObject var model: AppModel
    let compact: Bool

    var body: some View {
        Menu {
            Button { model.page.goForward() } label: { Label(L("nav_forward"), systemImage: "chevron.forward") }
                .disabled(!model.page.canGoForward)
            if compact {
                Button { model.goUp() } label: { Label(L("menu_up_one_level"), systemImage: "arrow.up") }
                    .disabled(!model.canGoUp)
                Button { model.goHome() } label: { Label(L("menu_home"), systemImage: "house") }
                Button { model.showContents = true } label: { Label(L("panel_contents"), systemImage: "list.bullet") }
            }
            Button { model.toggleBookmark() } label: {
                Label(L(model.isBookmarked ? "remove_bookmark" : "add_bookmark"),
                      systemImage: model.isBookmarked ? "bookmark.fill" : "bookmark")
            }
            Button { model.page.findInPage() } label: { Label(I("find_in_page"), systemImage: "magnifyingglass") }
            Section(L("menu_text_size")) {
                ControlGroup {
                    Button { model.changeTextZoom(by: -textZoomStep) } label: {
                        Label(L("decrease_text_size"), systemImage: "textformat.size.smaller")
                    }
                    Button { model.store.textZoom = 100; model.applyPageSettings() } label: {
                        Text(L("text_zoom_percent", model.store.textZoom))
                    }
                    Button { model.changeTextZoom(by: textZoomStep) } label: {
                        Label(L("increase_text_size"), systemImage: "textformat.size.larger")
                    }
                }
            }
            Section {
                Toggle(isOn: Binding(get: { model.store.readerMode }, set: { _ in model.toggleReaderMode() })) {
                    Label(L("menu_reader_mode"), systemImage: "doc.plaintext")
                }
                Toggle(isOn: Binding(get: { model.store.followAlong }, set: { _ in model.toggleFollowAlong() })) {
                    Label(L("menu_follow_along"), systemImage: "highlighter")
                }
                Toggle(isOn: Binding(get: { model.store.continueToNextFile },
                                     set: { model.store.continueToNextFile = $0 })) {
                    Label(L("menu_continue_next_file"), systemImage: "text.line.first.and.arrowtriangle.forward")
                }
            }
            // The speeds in a row, one tap each, like the Android menu's buttons;
            // a submenu was two taps and a scroll.
            Section(L("menu_reading_speed")) {
                Picker(L("menu_reading_speed"),
                       selection: Binding(get: { model.store.speechRate }, set: { model.narrator.setRate($0) })) {
                    ForEach(speechRatePresets, id: \.self) { rate in
                        Text(rate.formatted(.number.precision(.fractionLength(0...2))) + "×").tag(rate)
                    }
                }
                .pickerStyle(.palette)
            }
            Section {
                Button { model.page.load(manualUrl()) } label: { Label(L("menu_user_manual"), systemImage: "book") }
                Button { model.showSettings = true } label: { Label(L("menu_settings"), systemImage: "gearshape") }
                // A donation link that opens outside the app and unlocks nothing.
                Link(destination: URL(string: "https://paypal.me/SimoPaso")!) {
                    Label(L("menu_support_development"), systemImage: "heart")
                }
            }
        } label: {
            Label(L("more_options"), systemImage: "line.3.horizontal")
        }
    }
}
