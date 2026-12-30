import SwiftUI

/// The second side of the two-sided layout (an open iPhone Duo, an iPad): the text
/// being read in large type, the page's contents, or the library, with the reading
/// position under them. iOS keeps the two sides clear of the fold.
///
/// The text side is the page as PageVox reads it: its sentences, with the one being
/// spoken marked and kept in view, and a tap on any sentence reads from there. The
/// web page beside it keeps its own layout, pictures and links; this is the same
/// page for the eyes of someone who is listening.
struct ReaderPane: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                // Symbols, not words: "Bookmarks & history" in Finnish alone is
                // wider than a third of this side.
                Picker("", selection: $model.paneTab) {
                    Image(systemName: "text.alignleft").accessibilityLabel(I("pane_text")).tag(PaneTab.text)
                    Image(systemName: "list.bullet").accessibilityLabel(L("panel_contents")).tag(PaneTab.contents)
                    Image(systemName: "books.vertical").accessibilityLabel(L("menu_library")).tag(PaneTab.library)
                }
                .pickerStyle(.segmented)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 6)

            Group {
                switch model.paneTab {
                case .text: ReadingText()
                case .contents: ContentsView(inPanel: true)
                case .library: LibraryView(inPanel: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Scrubber()
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
    }
}

/// The page's sentences, the current one marked and kept in the middle.
private struct ReadingText: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let n = model.narrator
        if !n.hasPage || !n.isReading(model.page.url) {
            VStack(spacing: 12) {
                if model.busy || model.page.isLoading { ProgressView() }
                Text(I("pane_text_empty"))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
        } else {
            let headings = Set(n.sectionStarts)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(n.display.enumerated()), id: \.offset) { i, sentence in
                            SentenceRow(text: sentence, heading: headings.contains(i), current: i == n.index)
                                .id(i)
                                .onTapGesture { n.play(from: i, by: "a tap in the text side") }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                }
                .onAppear { proxy.scrollTo(n.index, anchor: .center) }
                .onChange(of: n.index) { _, i in
                    withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(i, anchor: .center) }
                }
                .onChange(of: n.pageUrl) { _, _ in proxy.scrollTo(n.index, anchor: .center) }
            }
        }
    }
}

private struct SentenceRow: View {
    let text: String
    let heading: Bool
    let current: Bool

    var body: some View {
        Text(text)
            .font(heading ? .title2.weight(.bold) : .title3)
            .lineSpacing(4)
            .foregroundStyle(current ? Color.primary : Color.primary.opacity(0.55))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(current ? Color.accentColor.opacity(0.22) : .clear, in: .rect(cornerRadius: 12))
            .contentShape(.rect)
            .padding(.top, heading ? 14 : 0)
            .accessibilityAddTraits(heading ? [.isHeader, .isButton] : .isButton)
    }
}
