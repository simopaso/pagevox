import SwiftUI

/// Continue listening, bookmarks and history: the Android app's LibrarySheet. A
/// sheet on a phone, a panel beside the page on a wide screen.
struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let inPanel: Bool
    @State private var tab: Tab?

    enum Tab: Hashable { case continueListening, bookmarks, history }

    var body: some View {
        let current = tab ?? (model.store.continueListening.isEmpty ? .history : .continueListening)
        VStack(spacing: 0) {
            if inPanel {
                PanelHeader(title: L("menu_library")) { model.showLibrary = false }
            }
            Picker("", selection: Binding(get: { current }, set: { tab = $0 })) {
                Text(L("tab_continue")).tag(Tab.continueListening)
                Text(L("tab_bookmarks")).tag(Tab.bookmarks)
                Text(L("tab_history")).tag(Tab.history)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            let list = pages(for: current)
            if list.isEmpty {
                Spacer()
                Text(L(current == .continueListening ? "empty_continue"
                       : current == .bookmarks ? "empty_bookmarks" : "empty_history"))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
                Spacer()
            } else {
                List {
                    ForEach(list) { page in
                        Button { open(page) } label: { PageRow(page: page, rate: model.store.speechRate) }
                            .buttonStyle(.plain)
                    }
                    .onDelete { offsets in
                        for i in offsets {
                            if current == .bookmarks { model.store.removeBookmark(list[i]) }
                            else { model.store.removeHistory(list[i]) }
                        }
                    }
                    .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                if current == .history {
                    Button(L("clear_history"), role: .destructive) { model.store.clearHistory() }
                        .padding(.vertical, 10)
                }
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
    }

    private func pages(for tab: Tab) -> [WebPage] {
        switch tab {
        case .continueListening: return model.store.continueListening
        case .bookmarks: return model.store.bookmarks
        case .history: return model.store.history
        }
    }

    private func open(_ page: WebPage) {
        model.page.load(page.url)
        if !inPanel { model.showLibrary = false }
    }
}

private struct PageRow: View {
    let page: WebPage
    let rate: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(page.title.isEmpty ? page.url : page.title)
                .font(.body)
                .lineLimit(2)
            Text(isManualUrl(page.url) ? L("menu_user_manual") : page.url)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if page.sentenceCount > 0 && page.position > 0 {
                let fraction = min(1, max(0, Double(page.position) / Double(page.sentenceCount)))
                // remainingMs is stored at 1×: what's left depends on today's speed.
                let left = Int64(Double(page.remainingMs) / max(0.1, rate))
                Text(L("progress_summary", Int((fraction * 100).rounded()), timeLeftText(ms: left)))
                    .font(.caption)
                ProgressView(value: fraction)
                    .tint(.accentColor)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }
}

/// The title and close button of a side panel.
struct PanelHeader: View {
    let title: String
    let close: () -> Void

    var body: some View {
        HStack {
            Text(title).font(.title3.weight(.semibold))
            Spacer()
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.glass)
            .accessibilityLabel(L("panel_close"))
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 4)
    }
}

/// The page's sections: the Android app's ContentsPanel.
struct ContentsView: View {
    @EnvironmentObject private var model: AppModel
    let inPanel: Bool

    var body: some View {
        let n = model.narrator
        VStack(spacing: 0) {
            if inPanel {
                PanelHeader(title: L("panel_contents")) { model.showContents = false }
            }
            if !n.hasPage || !n.isReading(model.page.url) {
                Spacer()
                Text(L("contents_nothing_loaded")).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                Spacer()
            } else if n.sectionStarts.isEmpty {
                Spacer()
                Text(L("contents_no_sections")).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                Spacer()
            } else {
                let current = n.sectionStarts.lastIndex { $0 <= n.index }
                ScrollViewReader { proxy in
                    List {
                        ForEach(Array(n.sectionStarts.enumerated()), id: \.offset) { i, start in
                            Button {
                                n.play(from: start)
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
