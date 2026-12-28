import SwiftUI
import UIKit

/// The address bar: the page's address, typed addresses and searches, history
/// suggestions, bookmark, reload. A tap selects the whole address, so typing
/// replaces it, as on Android.
struct AddressBar: View {
    @EnvironmentObject private var model: AppModel
    @State private var text = ""
    @State private var editing = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                AddressField(text: $text, editing: $editing, full: fullAddress) { submitted in
                    model.open(submitted)
                }
                .frame(height: 40)
                .padding(.horizontal, 14)
                .glassEffect(.regular.interactive(), in: .capsule)
                if !editing {
                    Button { model.toggleBookmark() } label: {
                        Image(systemName: model.isBookmarked ? "bookmark.fill" : "bookmark")
                            .frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L(model.isBookmarked ? "remove_bookmark" : "add_bookmark"))
                    Button { model.page.isLoading ? model.page.stopLoading() : model.page.reload() } label: {
                        Image(systemName: model.page.isLoading ? "xmark" : "arrow.clockwise")
                            .frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(I(model.page.isLoading ? "stop_loading" : "reload"))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            if editing && !suggestions.isEmpty {
                suggestionList
            }
        }
        .onAppear { text = shownAddress }
        .onChange(of: model.page.url) { _, _ in if !editing { text = shownAddress } }
        .onChange(of: editing) { _, now in if !now { text = shownAddress } }
    }

    /// What the bar says while it isn't being typed in: the site, as Safari's
    /// does. A whole address is mostly "https://" and a path nobody reads, cut off
    /// at the bar's end; it is there the moment the bar is tapped.
    private var shownAddress: String {
        let url = model.page.url
        if isManualUrl(url) { return L("menu_user_manual") }
        let site = siteName(url)
        return site.isEmpty ? url : site
    }

    /// What a tap on the bar puts in it, selected, to copy or type over. The
    /// bundled manual's real address is an app path: its name instead.
    private var fullAddress: String {
        isManualUrl(model.page.url) ? L("menu_user_manual") : model.page.url
    }

    private var suggestions: [WebPage] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard q.count >= 2, q != model.page.url.lowercased() else { return [] }
        var seen = Set<String>()
        return (model.store.bookmarks + model.store.history).filter {
            ($0.url.lowercased().contains(q) || $0.title.lowercased().contains(q)) && seen.insert($0.url).inserted
        }.prefix(6).map { $0 }
    }

    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(suggestions) { p in
                Button {
                    editing = false
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    model.page.load(p.url)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.title).lineLimit(1)
                        Text(p.url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }
}

/// A UITextField, because SwiftUI's can't select its whole text when it gains
/// focus: the first tap selects the address, so typing replaces it.
private struct AddressField: UIViewRepresentable {
    @Binding var text: String
    @Binding var editing: Bool
    /// The whole address, shown for editing in place of the site's name.
    let full: String
    let onSubmit: (String) -> Void

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.keyboardType = .webSearch
        field.returnKeyType = .go
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.clearButtonMode = .whileEditing
        field.textContentType = .URL
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.placeholder = I("address_placeholder")
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.textAlignment = .center
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        // The coordinator reads [full] when the field is tapped: keep it current.
        context.coordinator.parent = self
        if field.text != text { field.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: AddressField
        init(_ parent: AddressField) { self.parent = parent }

        @objc func changed(_ field: UITextField) { parent.text = field.text ?? "" }

        func textFieldDidBeginEditing(_ field: UITextField) {
            field.textAlignment = .natural
            field.text = parent.full
            parent.text = parent.full
            parent.editing = true
            // After the tap has placed the caret, or it would undo the selection.
            DispatchQueue.main.async { field.selectAll(nil) }
        }

        func textFieldDidEndEditing(_ field: UITextField) {
            field.textAlignment = .center
            parent.editing = false
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            let typed = field.text ?? ""
            field.resignFirstResponder()
            parent.onSubmit(typed)
            return false
        }
    }
}
