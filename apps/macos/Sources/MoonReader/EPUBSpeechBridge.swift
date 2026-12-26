import Foundation

enum EPUBSpeechScripts {
    /// Shared JS helper walking readable DOM text nodes in exact UTF-16 order.
    private static let sharedDOMHelper = """
    function __moonreaderClearSpeechMarks() {
        const marks = Array.from(document.querySelectorAll('mark[data-moonreader-speech="1"]'));
        for (const mark of marks) {
            const parent = mark.parentNode;
            if (!parent) continue;
            while (mark.firstChild) {
                parent.insertBefore(mark.firstChild, mark);
            }
            parent.removeChild(mark);
            parent.normalize();
        }
    }

    function __moonreaderCollectTextNodes() {
        const root = document.body;
        if (!root) return [];
        const skippedTags = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TITLE', 'SVG']);
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
            acceptNode(node) {
                if (!node.nodeValue || node.nodeValue.length === 0) {
                    return NodeFilter.FILTER_REJECT;
                }
                let el = node.parentElement;
                while (el && el !== root) {
                    if (skippedTags.has(el.tagName)) {
                        return NodeFilter.FILTER_REJECT;
                    }
                    const style = window.getComputedStyle(el);
                    if (style && (style.display === 'none' || style.visibility === 'hidden')) {
                        return NodeFilter.FILTER_REJECT;
                    }
                    el = el.parentElement;
                }
                return NodeFilter.FILTER_ACCEPT;
            }
        });
        const entries = [];
        let offset = 0;
        let node;
        while ((node = walker.nextNode())) {
            const len = node.nodeValue.length;
            entries.push({ node, start: offset, end: offset + len });
            offset += len;
        }
        return entries;
    }
    """

    static let extractChapterTextScript: String = """
    (() => {
        \(sharedDOMHelper)
        __moonreaderClearSpeechMarks();
        const entries = __moonreaderCollectTextNodes();
        if (entries.length === 0) {
            return { text: '', visibleOffset: 0 };
        }
        let text = '';
        let visibleOffset = 0;
        let foundVisible = false;
        for (const entry of entries) {
            text += entry.node.nodeValue;
            if (!foundVisible && entry.node.nodeValue.trim().length > 0) {
                const range = document.createRange();
                range.selectNodeContents(entry.node);
                const rect = range.getBoundingClientRect();
                if (rect.width > 0 && rect.height > 0 &&
                    rect.right > 0 && rect.left < window.innerWidth &&
                    rect.bottom > 10 && rect.top < window.innerHeight) {
                    visibleOffset = entry.start;
                    foundVisible = true;
                }
            }
        }
        return { text, visibleOffset };
    })();
    """

    static func applyHighlightScript(
        startOffset: Int,
        endOffset: Int,
        backgroundCSS: String,
        foregroundCSS: String,
        scrollIntoView: Bool,
        smoothScroll: Bool
    ) -> String {
        let bgLit = EPUBReaderAppearance.javascriptStringLiteral(backgroundCSS)
        let fgLit = EPUBReaderAppearance.javascriptStringLiteral(foregroundCSS)
        let shouldScroll = scrollIntoView ? "true" : "false"
        let behaviorLit = smoothScroll ? "'smooth'" : "'auto'"
        return """
        (() => {
            \(sharedDOMHelper)
            __moonreaderClearSpeechMarks();
            const targetStart = \(max(0, startOffset));
            const targetEnd = \(max(0, endOffset));
            if (targetEnd <= targetStart) return;

            const entries = __moonreaderCollectTextNodes();
            const slices = [];
            for (const entry of entries) {
                if (entry.end <= targetStart) continue;
                if (entry.start >= targetEnd) break;
                const localStart = Math.max(0, targetStart - entry.start);
                const localEnd = Math.min(entry.node.nodeValue.length, targetEnd - entry.start);
                if (localEnd > localStart) {
                    slices.push({ node: entry.node, localStart, localEnd });
                }
            }

            let firstMark = null;
            for (const slice of slices) {
                const node = slice.node;
                const parent = node.parentNode;
                if (!parent) continue;
                const raw = node.nodeValue;
                const beforeText = raw.slice(0, slice.localStart);
                const matchText = raw.slice(slice.localStart, slice.localEnd);
                const afterText = raw.slice(slice.localEnd);

                const frag = document.createDocumentFragment();
                if (beforeText.length > 0) {
                    frag.appendChild(document.createTextNode(beforeText));
                }
                const mark = document.createElement('mark');
                mark.setAttribute('data-moonreader-speech', '1');
                mark.style.backgroundColor = \(bgLit);
                mark.style.color = \(fgLit);
                mark.style.borderRadius = '3px';
                mark.style.padding = '0 1px';
                mark.style.transition = 'background-color 140ms ease, color 140ms ease';
                mark.textContent = matchText;
                if (!firstMark) firstMark = mark;
                frag.appendChild(mark);
                if (afterText.length > 0) {
                    frag.appendChild(document.createTextNode(afterText));
                }
                parent.replaceChild(frag, node);
            }

            if (\(shouldScroll) && firstMark) {
                const rect = firstMark.getBoundingClientRect();
                if (window.__moonreaderIsPaged) {
                    const stride = Math.max(1, window.innerWidth);
                    if (rect.left < 0 || rect.right > window.innerWidth) {
                        const absLeft = document.documentElement.scrollLeft + rect.left;
                        const targetPage = Math.max(0, Math.floor(absLeft / stride));
                        document.documentElement.scrollLeft = targetPage * stride;
                        if (window.__moonreaderReportState) window.__moonreaderReportState();
                    }
                } else {
                    if (rect.top < 48 || rect.bottom > window.innerHeight - 80) {
                        firstMark.scrollIntoView({ block: 'center', behavior: \(behaviorLit) });
                    }
                }
            }
        })();
        """
    }

    static func updateHighlightStyleScript(backgroundCSS: String, foregroundCSS: String) -> String {
        let bgLit = EPUBReaderAppearance.javascriptStringLiteral(backgroundCSS)
        let fgLit = EPUBReaderAppearance.javascriptStringLiteral(foregroundCSS)
        return """
        (() => {
            const marks = document.querySelectorAll('mark[data-moonreader-speech="1"]');
            for (const mark of marks) {
                mark.style.backgroundColor = \(bgLit);
                mark.style.color = \(fgLit);
            }
        })();
        """
    }

    static let clearHighlightScript: String = """
    (() => {
        \(sharedDOMHelper)
        __moonreaderClearSpeechMarks();
    })();
    """
}
