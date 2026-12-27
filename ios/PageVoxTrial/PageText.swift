import Foundation
import NaturalLanguage

/// What the extraction script returns: each readable block's text, the tag it came
/// from (h1–h6 are headings), and the page's declared language.
struct Extraction: Decodable {
    let lang: String
    let texts: [String]
    let tags: [String]
}

enum PageText {
    /// A cut-down copy of the Android app's extractTextJs (normal mode only): the
    /// same skip list and block selection, so a page is read in the same pieces.
    /// The full port would share the script itself rather than a copy.
    static let extractScript = #"""
    (function() {
        var skip = 'nav, footer, aside, dialog, [role=navigation], [role=contentinfo], [role=complementary], ' +
            '[role=dialog], [aria-modal=true], .references, .reflist, ' +
            '[role=doc-endnotes], [role=doc-bibliography]';
        var folded = document.querySelectorAll('[hidden="until-found"]');
        for (var f = 0; f < folded.length; f++) {
            if (folded[f].closest(skip)) continue;
            try { folded[f].dispatchEvent(new Event('beforematch', { bubbles: true })); } catch (e) {}
            folded[f].removeAttribute('hidden');
        }
        var closed = document.querySelectorAll('details:not([open])');
        for (var d = 0; d < closed.length; d++) {
            if (!closed[d].closest(skip)) closed[d].open = true;
        }
        var root = document.body;
        var blockSel = 'p,h1,h2,h3,h4,h5,h6,li,pre';
        var els = root.querySelectorAll(blockSel);
        var texts = [], tags = [];
        if (els.length === 0) {
            var b = (root.innerText || '').trim();
            if (b) { texts.push(b); tags.push(''); }
        } else {
            for (var i = 0; i < els.length; i++) {
                if (els[i].closest(skip) || els[i].getClientRects().length === 0) continue;
                var t;
                if (els[i].querySelector(blockSel)) {
                    var own = els[i].cloneNode(true), inner = own.querySelectorAll(blockSel);
                    for (var n0 = 0; n0 < inner.length; n0++) inner[n0].remove();
                    t = (own.textContent || '').trim();
                } else {
                    t = (els[i].innerText || '').trim();
                }
                if (t) { texts.push(t); tags.push(els[i].tagName.toLowerCase()); }
            }
            for (var u = 0; texts.length === 0 && u < els.length; u++) {
                var ut = (els[u].innerText || '').trim();
                if (ut) { texts.push(ut); tags.push(els[u].tagName.toLowerCase()); }
            }
        }
        var lang = (document.documentElement.getAttribute('lang') || '').trim();
        return JSON.stringify({ lang: lang, texts: texts, tags: tags });
    })();
    """#

    /// Splits blocks into sentences with the system's own sentence tokenizer. A
    /// heading stays one piece, as on Android. Good enough to test playback; the
    /// port would use the shared Kotlin splitter so sentence numbers match.
    static func sentences(of extraction: Extraction) -> [String] {
        var out: [String] = []
        for (i, text) in extraction.texts.enumerated() {
            let tag = i < extraction.tags.count ? extraction.tags[i] : ""
            if tag.count == 2, tag.hasPrefix("h") {
                out.append(text)
                continue
            }
            let tokenizer = NLTokenizer(unit: .sentence)
            tokenizer.string = text
            tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
                let s = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { out.append(s) }
                return true
            }
        }
        return out
    }
}
