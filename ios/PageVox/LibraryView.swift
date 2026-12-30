import PageVoxCore
import SwiftUI

/// As a tab of the second side a list's rows start at the very edge of that side,
/// against the page; in a sheet they get the system's margins.
private let panelRowInsets = EdgeInsets(top: 8, leading: 18, bottom: 8, trailing: 18)

/// Continue listening, series, bookmarks and history: the Android app's
/// LibrarySheet, with a shelf of the stories read in parts. A sheet on a phone; on
/// a wide screen a tab of the second side ([inPanel]), which has the title and the
/// way out.
struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let inPanel: Bool
    @State private var tab: Tab?
    @State private var confirmClear = false
    /// The series whose parts are listed.
    @State private var expanded: Set<String> = []

    enum Tab: Hashable { case continueListening, series, bookmarks, history }

    var body: some View {
        let series = model.store.series
        let current = tab ?? startTab(series)
        VStack(spacing: 0) {
            Picker("", selection: Binding(get: { current }, set: { tab = $0 })) {
                Text(L("tab_continue")).tag(Tab.continueListening)
                Text(I("tab_series")).tag(Tab.series)
                Text(L("tab_bookmarks")).tag(Tab.bookmarks)
                Text(L("tab_history")).tag(Tab.history)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            if current == .series {
                seriesShelf(series)
            } else {
                pageList(current)
            }
        }
        .navigationTitle(inPanel ? "" : L("menu_library"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !inPanel {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L("close")) { model.showLibrary = false }
                }
            }
        }
        .confirmationDialog(L("clear_history"), isPresented: $confirmClear, titleVisibility: .visible) {
            Button(L("clear_history"), role: .destructive) {
                model.store.clearHistory()
                model.page.forgetHistory()
            }
            Button(L("cancel"), role: .cancel) {}
        }
    }

    /// What is being listened to comes first; a library with nothing started opens
    /// on its history.
    private func startTab(_ series: [Series]) -> Tab {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "show") == "series" { return .series }
        #endif
        if !model.store.continueListening.isEmpty { return .continueListening }
        return series.isEmpty ? .history : .series
    }

    // MARK: Pages

    @ViewBuilder
    private func pageList(_ current: Tab) -> some View {
        let list = pages(for: current)
        if list.isEmpty {
            switch current {
            case .bookmarks: EmptyShelf(title: L("tab_bookmarks"), symbol: "bookmark", text: L("empty_bookmarks"))
            case .history: EmptyShelf(title: L("tab_history"), symbol: "clock", text: L("empty_history"))
            default: EmptyShelf(title: L("tab_continue"), symbol: "headphones", text: L("empty_continue"))
            }
        } else {
            List {
                ForEach(list) { page in
                    HStack(spacing: 8) {
                        Button { open(page.url) } label: { PageRow(page: page, rate: model.store.speechRate) }
                            .buttonStyle(.plain)
                        // What is being listened to goes on at one touch: the
                        // row opens the page, this opens it and reads on.
                        if current == .continueListening { ReadOnButton { read(page.url) } }
                    }
                    .contextMenu { rowMenu(page, in: current) }
                    .alignmentGuide(.listRowSeparatorLeading) { _ in rowTextLeading }
                }
                .onDelete { offsets in
                    for i in offsets { remove(list[i], in: current) }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(inPanel ? panelRowInsets : nil)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            if current == .history {
                Button(L("clear_history"), role: .destructive) { confirmClear = true }
                    .padding(.vertical, 10)
            }
        }
    }

    @ViewBuilder
    private func rowMenu(_ page: WebPage, in current: Tab) -> some View {
        let marked = model.store.isBookmarked(page.url)
        Button { open(page.url) } label: { Label(I("open"), systemImage: "arrow.up.forward") }
        Button { model.store.toggleBookmark(url: page.url, title: page.title) } label: {
            Label(L(marked ? "remove_bookmark" : "add_bookmark"), systemImage: marked ? "bookmark.slash" : "bookmark")
        }
        Button { UIPasteboard.general.string = page.url } label: { Label(I("copy_address"), systemImage: "doc.on.doc") }
        Button(role: .destructive) { remove(page, in: current) } label: { Label(I("remove"), systemImage: "trash") }
    }

    private func pages(for tab: Tab) -> [WebPage] {
        switch tab {
        case .continueListening: return model.store.continueListening
        case .bookmarks: return model.store.bookmarks
        case .history, .series: return model.store.history
        }
    }

    private func remove(_ page: WebPage, in tab: Tab) {
        if tab == .bookmarks { model.store.removeBookmark(page) } else { model.store.removeHistory(page) }
    }

    private func open(_ url: String) {
        model.page.load(url)
        if !inPanel { model.showLibrary = false }
    }

    /// Opens the page and reads on from its place.
    private func read(_ url: String) {
        model.openAndRead(url)
        if !inPanel { model.showLibrary = false }
    }

    // MARK: Series

    @ViewBuilder
    private func seriesShelf(_ all: [Series]) -> some View {
        if all.isEmpty {
            EmptyShelf(title: I("tab_series"), symbol: "books.vertical", text: I("empty_series"))
        } else {
            List {
                ForEach(all) { series in
                    let open = expanded.contains(series.id)
                    let target = series.currentIsDone ? series.nextUrl ?? series.current.page.url
                                                      : series.current.page.url
                    SeriesRow(series: series, rate: model.store.speechRate, expanded: open,
                              go: { self.open(target) },
                              read: { self.read(target) },
                              toggle: {
                                  withAnimation(.easeInOut(duration: 0.2)) {
                                      expanded.formSymmetricDifference([series.id])
                                  }
                              })
                        .alignmentGuide(.listRowSeparatorLeading) { _ in rowTextLeading }
                    if open {
                        ForEach(series.parts) { part in
                            Button { self.open(part.page.url) } label: {
                                PartRow(part: part, current: part.id == series.current.id)
                            }
                            .buttonStyle(.plain)
                            .alignmentGuide(.listRowSeparatorLeading) { _ in rowTextLeading }
                        }
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(inPanel ? panelRowInsets : nil)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }
}

/// A shelf with nothing on it: what it is for, not a blank sheet.
private struct EmptyShelf: View {
    let title: String
    let symbol: String
    let text: String

    var body: some View {
        ContentUnavailableView(title, systemImage: symbol, description: Text(text))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A small coloured tile with the site's first letter, the same colour for the
/// same site every time: a list of pages is told apart at a glance by where they
/// are from. Not the site's own icon, which would be a download per row.
struct SiteTile: View {
    let url: String

    var body: some View {
        let manual = isManualUrl(url)
        let site = siteName(url)
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(manual ? Color(red: 0.34, green: 0.32, blue: 0.84) : SiteTile.color(site))
            if manual {
                Image(systemName: "book.fill").font(.subheadline)
            } else {
                Text(SiteTile.letter(site))
                    .font(.headline.weight(.semibold))
            }
        }
        .foregroundStyle(.white)
        .frame(width: 36, height: 36)
        .accessibilityHidden(true)
    }

    /// The first letter of the name a person knows the site by: W for
    /// en.wikipedia.org and for wikipedia.co.uk, not the E of a language edition.
    static func letter(_ site: String) -> String {
        var labels = site.split(separator: ".").map(String.init)
        if labels.count > 1 { labels.removeLast() }
        // "co" in "co.uk": a short ending in front of a country's.
        if labels.count > 1, let last = labels.last, last.count <= 3,
           ["co", "com", "org", "net", "ac", "gov", "edu"].contains(last) { labels.removeLast() }
        guard let first = labels.last?.first else { return "?" }
        return String(first).uppercased()
    }

    /// From the name itself, not from Swift's hash, which changes at every start.
    static func color(_ site: String) -> Color {
        let n = site.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) % 3600 }
        return Color(hue: Double(n % 360) / 360, saturation: 0.52, brightness: 0.70)
    }
}

/// The site of an address without "www.": what a person calls it.
func siteName(_ url: String) -> String {
    URL(string: url)?.host.map { String($0.trimmingPrefix("www.")) } ?? ""
}

/// An address as a person reads it: no scheme, no "www.", no percent signs.
func shortAddress(_ url: String) -> String {
    if isManualUrl(url) { return L("menu_user_manual") }
    var s = url
    for prefix in ["https://", "http://", "www."] where s.lowercased().hasPrefix(prefix) {
        s = String(s.dropFirst(prefix.count))
    }
    while s.hasSuffix("/") { s.removeLast() }
    return s.removingPercentEncoding ?? s
}

private struct PageRow: View {
    let page: WebPage
    let rate: Double

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SiteTile(url: page.url)
            VStack(alignment: .leading, spacing: 4) {
                Text(page.title.isEmpty ? page.url : page.title)
                    .font(.body)
                    .lineLimit(2)
                Text(shortAddress(page.url))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if page.isUnfinished {
                    ReadingProgress(page: page, rate: rate, prefix: nil)
                } else if page.isFinished {
                    Label(I("series_finished"), systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }
}

/// Where a library row's text starts: past the site tile. The lines between rows
/// start there too. Left to itself the system starts each line at the row's
/// first text, which is the tile's letter on one row and the title on the next.
private let rowTextLeading: CGFloat = 48

/// "43% · 12 min left" over a thin bar.
private struct ReadingProgress: View {
    let page: WebPage
    let rate: Double
    /// Goes in front: the part's name on the series shelf.
    let prefix: String?

    var body: some View {
        let fraction = min(1, max(0, Double(page.position) / Double(max(1, page.sentenceCount))))
        // remainingMs is stored at 1×: what's left depends on today's speed.
        let left = Int64(Double(page.remainingMs) / max(0.1, rate))
        let summary = L("progress_summary", Int((fraction * 100).rounded()), timeLeftText(ms: left))
        VStack(alignment: .leading, spacing: 5) {
            Text(prefix.map { $0 + " · " + summary } ?? summary)
                .font(.caption)
                .lineLimit(1)
            ProgressView(value: fraction)
                .tint(.accentColor)
                .scaleEffect(x: 1, y: 0.7, anchor: .center)
        }
    }
}

/// One story on the series shelf: its name, the part reading is at, and the way
/// on. The whole row goes on with the story; the arrow at its end lists the parts.
private struct SeriesRow: View {
    let series: Series
    let rate: Double
    let expanded: Bool
    let go: () -> Void
    let read: () -> Void
    let toggle: () -> Void

    var body: some View {
        let page = series.current.page
        let part = partName(series.current)
        // Centred, like a Continue row: with the top as the line, the round
        // button (40 pt) and the counter (30 pt) sat 5 pt apart.
        HStack(alignment: .center, spacing: 12) {
            Button(action: go) {
                HStack(alignment: .top, spacing: 12) {
                    SiteTile(url: page.url)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(series.title.isEmpty ? page.title : series.title)
                            .font(.body.weight(.semibold))
                            .lineLimit(2)
                        if series.currentIsDone {
                            Text((part.map { $0 + " · " } ?? "") + I("series_finished"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if series.nextUrl != nil {
                                // Words only: the play symbol is the button
                                // at the row's end.
                                Text(series.nextNumber.map { String(format: I("series_up_next"), $0) }
                                     ?? I("series_up_next_plain"))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.top, 2)
                            }
                        } else if page.isUnfinished {
                            ReadingProgress(page: page, rate: rate, prefix: part)
                        } else {
                            Text((part.map { $0 + " · " } ?? "") + I("series_not_started"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            // Nothing to read on in a story that has been read to its end.
            if !(series.currentIsDone && series.nextUrl == nil) { ReadOnButton(action: read) }
            Button(action: toggle) {
                HStack(spacing: 4) {
                    Text(verbatim: "\(series.parts.count)").font(.caption.monospacedDigit())
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.07), in: .capsule)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(I("series_show_parts"))
        }
        .padding(.vertical, 4)
    }
}

/// Opens a page and reads on from its place, in one touch.
private struct ReadOnButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "play.circle.fill")
                .font(.title)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.accentColor)
                .frame(width: 40, height: 40)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(I("intent_continue"))
    }
}

/// "Part 7", or nil for a text file with no number in its name.
private func partName(_ part: Series.Part) -> String? {
    part.number >= 0 ? String(format: I("series_part"), part.number) : nil
}

/// One part in a series' list of parts.
private struct PartRow: View {
    let part: Series.Part
    let current: Bool

    var body: some View {
        let page = part.page
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(partName(part) ?? page.title)
                    .font(.subheadline.weight(current ? .semibold : .regular))
                    .foregroundStyle(current ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                if partName(part) != nil {
                    Text(page.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if page.isUnfinished {
                let percent = Int((Double(page.position) / Double(max(1, page.sentenceCount)) * 100).rounded())
                Text(verbatim: "\(percent) %").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            } else if page.isFinished {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary)
                    .accessibilityLabel(I("series_finished"))
            }
        }
        .padding(.leading, rowTextLeading)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }
}

/// The page's sections: the Android app's ContentsPanel.
struct ContentsView: View {
    @EnvironmentObject private var model: AppModel
    let inPanel: Bool

    var body: some View {
        let n = model.narrator
        VStack(spacing: 0) {
            if !n.hasPage || !n.isReading(model.page.url) {
                EmptyShelf(title: L("panel_contents"), symbol: "list.bullet", text: L("contents_nothing_loaded"))
            } else if n.sectionStarts.isEmpty {
                EmptyShelf(title: L("panel_contents"), symbol: "list.bullet", text: L("contents_no_sections"))
            } else {
                let current = n.sectionStarts.lastIndex { $0 <= n.index }
                ScrollViewReader { proxy in
                    List {
                        ForEach(Array(n.sectionStarts.enumerated()), id: \.offset) { i, start in
                            Button {
                                n.play(from: start, by: "the contents list")
                                if !inPanel { model.showContents = false }
                            } label: {
                                Text(i < n.sectionTitles.count ? n.sectionTitles[i] : "")
                                    .fontWeight(i == current ? .semibold : .regular)
                                    .foregroundStyle(i == current ? Color.accentColor : Color.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(Color.clear)
                            .listRowInsets(inPanel ? panelRowInsets : nil)
                            .id(i)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
                }
            }
        }
        .navigationTitle(inPanel ? "" : L("panel_contents"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !inPanel {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L("close")) { model.showContents = false }
                }
            }
        }
    }
}

/// What reading has been doing: sentences, pauses, interruptions, chapters. For
/// telling what happened with the screen off.
struct LogView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List(Array(model.narrator.log.enumerated().reversed()), id: \.offset) { item in
            Text(item.element).font(.caption.monospaced())
        }
        .navigationTitle(I("diagnostics"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(I("copy")) { UIPasteboard.general.string = model.narrator.log.joined(separator: "\n") }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(L("close")) { model.showLog = false }
            }
        }
    }
}
