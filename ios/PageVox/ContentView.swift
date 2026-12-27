import SwiftUI

/// Below this width the phone layout; above it (an unfolded iPhone Duo, an iPad, a
/// phone on its side) the controls move into a side rail, with the library or the
/// contents as a panel beside the page. The Android app's breakpoint.
private let wideLayoutWidth: CGFloat = 600

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var phase

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= wideLayoutWidth
            Group {
                if wide { wideLayout } else { phoneLayout }
            }
            .sheet(isPresented: sheetBinding(!wide, \.showLibrary)) {
                NavigationStack { LibraryView(inPanel: false) }
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: sheetBinding(!wide, \.showContents)) {
                NavigationStack { ContentsView(inPanel: false) }
                    .presentationDetents([.medium, .large])
            }
        }
        .sheet(isPresented: $model.showSettings) { NavigationStack { SettingsView() } }
        .sheet(isPresented: $model.showLog) { NavigationStack { LogView() } }
        .onChange(of: phase) { _, p in model.sceneActive(p == .active) }
    }

    /// The library and contents are sheets on a phone and panels beside the page
    /// on a wide screen; folding moves an open one from one to the other.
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

    private var phoneLayout: some View {
        VStack(spacing: 0) {
            AddressBar()
            page
            VStack(spacing: 8) {
                Scrubber()
                PhoneToolbar()
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 4)
        }
    }

    private var wideLayout: some View {
        HStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                RailControls().padding(.vertical, 12)
            }
            .frame(width: 84)
            VStack(spacing: 0) {
                AddressBar()
                page
                Scrubber().padding(12)
            }
            if model.showLibrary || model.showContents {
                Group {
                    if model.showContents { ContentsView(inPanel: true) } else { LibraryView(inPanel: true) }
                }
                .frame(width: 340)
                .glassEffect(.regular, in: .rect(cornerRadius: 28))
                .padding(.vertical, 12)
                .padding(.trailing, 12)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35), value: model.showLibrary || model.showContents)
    }
}

// MARK: - Controls

/// The phone's floating toolbar.
private struct PhoneToolbar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    BarButton("chevron.backward", L("nav_back"), enabled: model.page.canGoBack) { model.page.goBack() }
                    SkipButton(forward: false)
                }
                .padding(.horizontal, 6)
                .glassEffect(.regular.interactive(), in: .capsule)
                PlayButton()
                HStack(spacing: 4) {
                    SkipButton(forward: true)
                    BarButton("books.vertical", L("menu_library")) { model.showLibrary = true }
                    MoreMenu(compact: true)
                }
                .padding(.horizontal, 6)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
        }
    }
}

/// The side rail: every control in the phone bar's order, plus the ones the phone
/// keeps in its menu, so nothing on a wide screen hides behind ⋯.
private struct RailControls: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        GlassEffectContainer(spacing: 14) {
            VStack(spacing: 14) {
                VStack(spacing: 4) {
                    BarButton("chevron.backward", L("nav_back"), enabled: model.page.canGoBack) { model.page.goBack() }
                    BarButton("chevron.forward", L("nav_forward"), enabled: model.page.canGoForward) {
                        model.page.goForward()
                    }
                    SkipButton(forward: false)
                }
                .padding(.vertical, 6)
                .glassEffect(.regular.interactive(), in: .capsule)
                PlayButton()
                VStack(spacing: 4) {
                    SkipButton(forward: true)
                    BarButton("arrow.up", L("menu_up_one_level"), enabled: model.canGoUp) { model.goUp() }
                    BarButton("house", L("menu_home")) { model.goHome() }
                }
                .padding(.vertical, 6)
                .glassEffect(.regular.interactive(), in: .capsule)
                VStack(spacing: 4) {
                    ToggleBarButton("books.vertical", L("menu_library"), on: model.showLibrary) {
                        model.showContents = false
                        model.showLibrary.toggle()
                    }
                    ToggleBarButton("list.bullet", L("panel_contents"), on: model.showContents) {
                        model.showLibrary = false
                        model.showContents.toggle()
                    }
                    ToggleBarButton("doc.plaintext", L("menu_reader_mode"), on: model.store.readerMode) {
                        model.toggleReaderMode()
                    }
                    ToggleBarButton("highlighter", L("menu_follow_along"), on: model.store.followAlong) {
                        model.toggleFollowAlong()
                    }
                    MoreMenu(compact: false)
                }
                .padding(.vertical, 6)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
        }
    }
}

private struct BarButton: View {
    let icon: String
    let label: String
    var enabled = true
    let action: () -> Void

    init(_ icon: String, _ label: String, enabled: Bool = true, action: @escaping () -> Void) {
        self.icon = icon
        self.label = label
        self.enabled = enabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.5))
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

/// A rail button that stays lit while its panel or mode is on.
private struct ToggleBarButton: View {
    let icon: String
    let label: String
    let on: Bool
    let action: () -> Void

    init(_ icon: String, _ label: String, on: Bool, action: @escaping () -> Void) {
        self.icon = icon
        self.label = label
        self.on = on
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44)
                .background(on ? Color.accentColor.opacity(0.22) : .clear, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(on ? Color.accentColor : Color.primary)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Previous/next sentence; held, previous/next section, as on Android.
private struct SkipButton: View {
    @EnvironmentObject private var model: AppModel
    let forward: Bool

    var body: some View {
        Image(systemName: forward ? "forward.fill" : "backward.fill")
            .font(.system(size: 18, weight: .medium))
            .frame(width: 44, height: 44)
            .contentShape(.circle)
            .onTapGesture { model.narrator.skipSentence(forward ? 1 : -1) }
            .onLongPressGesture(minimumDuration: 0.45) {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                model.narrator.skipSection(forward)
            }
            .accessibilityElement()
            .accessibilityLabel(L(forward ? "next_sentence" : "previous_sentence"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.narrator.skipSentence(forward ? 1 : -1) }
            .accessibilityAction(named: L(forward ? "next_section" : "previous_section")) {
                model.narrator.skipSection(forward)
            }
    }
}

/// Play/pause. Round when paused, a rounded square while reading, like the
/// Android app's expressive button; a spinner while the page is being read.
private struct PlayButton: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let playing = model.narrator.isPlaying
        Button { model.togglePlay() } label: {
            ZStack {
                if model.busy {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .foregroundStyle(.white)
            .frame(width: 60, height: 60)
            .background(Color.accentColor, in: .rect(cornerRadius: playing ? 18 : 30))
            .animation(.spring(response: 0.35, dampingFraction: 0.6), value: playing)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: playing ? 18 : 30))
        .accessibilityLabel(L("play_pause"))
        .accessibilityValue(model.busy ? L("loading") : "")
    }
}

/// ⋯: the rest. On a phone it also holds what the rail shows as buttons.
private struct MoreMenu: View {
    @EnvironmentObject private var model: AppModel
    let compact: Bool

    var body: some View {
        Menu {
            if compact {
                Button { model.page.goForward() } label: { Label(L("nav_forward"), systemImage: "chevron.forward") }
                    .disabled(!model.page.canGoForward)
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
                if compact {
                    Toggle(isOn: Binding(get: { model.store.readerMode }, set: { _ in model.toggleReaderMode() })) {
                        Label(L("menu_reader_mode"), systemImage: "doc.plaintext")
                    }
                    Toggle(isOn: Binding(get: { model.store.followAlong }, set: { _ in model.toggleFollowAlong() })) {
                        Label(L("menu_follow_along"), systemImage: "highlighter")
                    }
                }
                Toggle(isOn: Binding(get: { model.store.continueToNextFile },
                                     set: { model.store.continueToNextFile = $0 })) {
                    Label(L("menu_continue_next_file"), systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                Picker(selection: Binding(get: { model.store.speechRate }, set: { model.narrator.setRate($0) })) {
                    ForEach(speechRatePresets, id: \.self) { rate in
                        Text(rate.formatted(.number.precision(.fractionLength(0...2))) + "×").tag(rate)
                    }
                } label: {
                    Label(L("menu_reading_speed"), systemImage: "gauge.with.dots.needle.67percent")
                }
                .pickerStyle(.menu)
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
            Image(systemName: "ellipsis")
                .font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .foregroundStyle(.primary)
        .accessibilityLabel(L("more_options"))
    }
}
