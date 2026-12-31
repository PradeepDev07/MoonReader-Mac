import Foundation
import SwiftUI

enum EPUBHighlightColor: String, Codable, CaseIterable, Identifiable {
    case amber = "Amber"
    case sage = "Sage"
    case sky = "Sky"
    case rose = "Rose"

    var id: String { rawValue }

    var swatchColor: Color {
        switch self {
        case .amber: Color(red: 0.91, green: 0.72, blue: 0.29)
        case .sage: Color(red: 0.39, green: 0.71, blue: 0.51)
        case .sky: Color(red: 0.37, green: 0.64, blue: 0.92)
        case .rose: Color(red: 0.87, green: 0.48, blue: 0.56)
        }
    }

    func cssBackground(for theme: EPUBReaderTheme) -> String {
        let alpha: Double = (theme == .dark || theme == .highContrast) ? 0.38 : 0.36
        switch self {
        case .amber: return String(format: "rgba(232, 184, 75, %.2f)", alpha)
        case .sage: return String(format: "rgba(100, 180, 130, %.2f)", alpha)
        case .sky: return String(format: "rgba(94, 162, 234, %.2f)", alpha)
        case .rose: return String(format: "rgba(223, 123, 142, %.2f)", alpha)
        }
    }
}

struct EPUBAnnotation: Codable, Identifiable, Equatable {
    let id: String
    let bookId: String
    let chapterHref: String
    let chapterTitle: String
    let spineIndex: UInt32
    let quote: String
    let prefixContext: String
    let suffixContext: String
    let anchor: String
    let scrollFraction: Double
    var color: EPUBHighlightColor
    var note: String
    let createdAt: Int64
    var updatedAt: Int64
}

struct EPUBAnnotationDocument: Codable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int = currentSchemaVersion
    var bookId: String
    var annotations: [EPUBAnnotation]
}

/// Persists per-book EPUB highlights and notes in versioned atomic JSON files
/// with `.bak` fallback recovery so corrupted writes never lose user notes.
final class EPUBAnnotationsStore {
    static let shared = EPUBAnnotationsStore()

    private let directoryURL: URL
    private let fileManager: FileManager

    init(directoryURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.directoryURL = appSupport
                .appendingPathComponent("MoonReader", isDirectory: true)
                .appendingPathComponent("annotations", isDirectory: true)
        }
    }

    func load(bookID: String) -> [EPUBAnnotation] {
        let primary = fileURL(for: bookID)
        let backup = backupURL(for: bookID)

        if let doc = readDocument(at: primary) {
            return sortNewestFirst(doc.annotations)
        }
        if fileManager.fileExists(atPath: primary.path) {
            // Preserve unreadable primary file for diagnostics before recovering from backup.
            let timestamp = Int64(Date().timeIntervalSince1970)
            let quarantine = directoryURL.appendingPathComponent("\(safeStem(bookID)).corrupt-\(timestamp).json")
            try? fileManager.moveItem(at: primary, to: quarantine)
        }
        if let recovered = readDocument(at: backup) {
            try? save(recovered.annotations, bookID: bookID)
            return sortNewestFirst(recovered.annotations)
        }
        return []
    }

    func save(_ annotations: [EPUBAnnotation], bookID: String) throws {
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let primary = fileURL(for: bookID)
        let backup = backupURL(for: bookID)

        if fileManager.fileExists(atPath: primary.path),
           let existingData = try? Data(contentsOf: primary),
           (try? JSONDecoder().decode(EPUBAnnotationDocument.self, from: existingData)) != nil {
            try existingData.write(to: backup, options: .atomic)
        }

        let payload = EPUBAnnotationDocument(
            schemaVersion: EPUBAnnotationDocument.currentSchemaVersion,
            bookId: bookID,
            annotations: sortNewestFirst(annotations)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        try data.write(to: primary, options: .atomic)
    }

    private func readDocument(at url: URL) -> EPUBAnnotationDocument? {
        guard let data = try? Data(contentsOf: url),
              let doc = try? JSONDecoder().decode(EPUBAnnotationDocument.self, from: data),
              doc.schemaVersion >= 1
        else {
            return nil
        }
        return doc
    }

    private func sortNewestFirst(_ items: [EPUBAnnotation]) -> [EPUBAnnotation] {
        items.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.createdAt > rhs.createdAt
        }
    }

    private func fileURL(for bookID: String) -> URL {
        directoryURL.appendingPathComponent("\(safeStem(bookID)).json")
    }

    private func backupURL(for bookID: String) -> URL {
        directoryURL.appendingPathComponent("\(safeStem(bookID)).json.bak")
    }

    private func safeStem(_ bookID: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let mapped = bookID.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let stem = String(mapped)
        return stem.isEmpty ? "book" : stem
    }
}

enum EPUBAnnotationScripts {
    static let extractSelectionScript: String = """
    (() => {
        const sel = window.getSelection ? window.getSelection() : null;
        if (!sel || sel.rangeCount === 0 || sel.isCollapsed) {
            return null;
        }
        const quote = (sel.toString() || '').trim();
        if (!quote) return null;

        const range = sel.getRangeAt(0);
        const root = document.body;
        if (!root) return null;

        const skippedTags = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TITLE', 'SVG']);
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
            acceptNode(node) {
                if (!node.nodeValue || node.nodeValue.length === 0) return NodeFilter.FILTER_REJECT;
                let el = node.parentElement;
                while (el && el !== root) {
                    if (skippedTags.has(el.tagName)) return NodeFilter.FILTER_REJECT;
                    el = el.parentElement;
                }
                return NodeFilter.FILTER_ACCEPT;
            }
        });

        let fullText = '';
        let startGlobal = -1;
        let endGlobal = -1;
        let node;
        while ((node = walker.nextNode())) {
            if (node === range.startContainer) {
                startGlobal = fullText.length + range.startOffset;
            }
            if (node === range.endContainer) {
                endGlobal = fullText.length + range.endOffset;
            }
            fullText += node.nodeValue;
        }

        let prefixContext = '';
        let suffixContext = '';
        if (startGlobal >= 0 && endGlobal >= startGlobal) {
            prefixContext = fullText.slice(Math.max(0, startGlobal - 32), startGlobal);
            suffixContext = fullText.slice(endGlobal, Math.min(fullText.length, endGlobal + 32));
        }

        let el = range.startContainer.nodeType === Node.TEXT_NODE
            ? range.startContainer.parentElement
            : range.startContainer;
        const path = [];
        let cur = el;
        while (cur && cur !== root && cur.parentElement) {
            const siblings = cur.parentElement.children;
            let idx = 0;
            for (let i = 0; i < siblings.length; i++) {
                if (siblings[i] === cur) { idx = i; break; }
            }
            path.unshift(idx);
            cur = cur.parentElement;
        }
        const anchor = '/' + path.join('/');

        let fraction = 0;
        if (window.__moonreaderIsPaged) {
            const stride = Math.max(1, window.innerWidth);
            const pageCount = Math.max(1, Math.ceil((document.documentElement.scrollWidth - 4) / stride));
            const pageIndex = Math.max(0, Math.min(pageCount - 1, Math.round(document.documentElement.scrollLeft / stride)));
            fraction = pageCount > 1 ? pageIndex / (pageCount - 1) : 0;
        } else {
            const maxScroll = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
            fraction = Math.max(0, Math.min(1, window.scrollY / maxScroll));
        }

        return { quote, prefixContext, suffixContext, anchor, scrollFraction: fraction };
    })();
    """

    static func renderHighlightsScript(
        annotations: [EPUBAnnotation],
        theme: EPUBReaderTheme
    ) -> String {
        struct Payload: Encodable {
            let id: String
            let quote: String
            let prefix: String
            let suffix: String
            let background: String
        }

        let items = annotations.map {
            Payload(
                id: $0.id,
                quote: $0.quote,
                prefix: $0.prefixContext,
                suffix: $0.suffixContext,
                background: $0.color.cssBackground(for: theme)
            )
        }
        let encodedItems: String
        if let data = try? JSONEncoder().encode(items),
           let str = String(data: data, encoding: .utf8) {
            encodedItems = str
        } else {
            encodedItems = "[]"
        }

        return """
        (() => {
            const existing = Array.from(document.querySelectorAll('mark[data-moonreader-annotation]'));
            for (const mark of existing) {
                const parent = mark.parentNode;
                if (!parent) continue;
                while (mark.firstChild) {
                    parent.insertBefore(mark.firstChild, mark);
                }
                parent.removeChild(mark);
                parent.normalize();
            }

            const items = \(encodedItems);
            if (!document.body || items.length === 0) return;

            const skippedTags = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TITLE', 'SVG']);
            function collectNodes() {
                const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
                    acceptNode(node) {
                        if (!node.nodeValue || node.nodeValue.length === 0) return NodeFilter.FILTER_REJECT;
                        let el = node.parentElement;
                        while (el && el !== document.body) {
                            if (skippedTags.has(el.tagName)) return NodeFilter.FILTER_REJECT;
                            el = el.parentElement;
                        }
                        return NodeFilter.FILTER_ACCEPT;
                    }
                });
                const entries = [];
                let text = '';
                let node;
                while ((node = walker.nextNode())) {
                    const start = text.length;
                    text += node.nodeValue;
                    entries.push({ node, start, end: text.length });
                }
                return { entries, text };
            }

            for (const item of items) {
                if (!item.quote) continue;
                const snapshot = collectNodes();
                const text = snapshot.text;
                const candidates = [];
                let pos = 0;
                while (true) {
                    const idx = text.indexOf(item.quote, pos);
                    if (idx === -1) break;
                    let score = 0;
                    if (item.prefix) {
                        const actualPrefix = text.slice(Math.max(0, idx - item.prefix.length), idx);
                        if (actualPrefix === item.prefix) score += 2;
                        else if (actualPrefix.includes(item.prefix.slice(-10))) score += 1;
                    }
                    if (item.suffix) {
                        const afterStart = idx + item.quote.length;
                        const actualSuffix = text.slice(afterStart, afterStart + item.suffix.length);
                        if (actualSuffix === item.suffix) score += 2;
                        else if (actualSuffix.includes(item.suffix.slice(0, 10))) score += 1;
                    }
                    candidates.push({ start: idx, end: idx + item.quote.length, score });
                    pos = idx + item.quote.length;
                }
                if (candidates.length === 0) continue;
                candidates.sort((a, b) => b.score - a.score);
                const match = candidates[0];

                const slices = [];
                for (const entry of snapshot.entries) {
                    if (entry.end <= match.start) continue;
                    if (entry.start >= match.end) break;
                    const localStart = Math.max(0, match.start - entry.start);
                    const localEnd = Math.min(entry.node.nodeValue.length, match.end - entry.start);
                    if (localEnd > localStart) {
                        slices.push({ node: entry.node, localStart, localEnd });
                    }
                }

                for (const slice of slices) {
                    const node = slice.node;
                    const parent = node.parentNode;
                    if (!parent) continue;
                    const raw = node.nodeValue;
                    const frag = document.createDocumentFragment();
                    if (slice.localStart > 0) {
                        frag.appendChild(document.createTextNode(raw.slice(0, slice.localStart)));
                    }
                    const mark = document.createElement('mark');
                    mark.setAttribute('data-moonreader-annotation', item.id);
                    mark.style.backgroundColor = item.background;
                    mark.style.color = 'inherit';
                    mark.style.borderRadius = '3px';
                    mark.style.padding = '0 1px';
                    mark.textContent = raw.slice(slice.localStart, slice.localEnd);
                    frag.appendChild(mark);
                    if (slice.localEnd < raw.length) {
                        frag.appendChild(document.createTextNode(raw.slice(slice.localEnd)));
                    }
                    parent.replaceChild(frag, node);
                }
            }
        })();
        """
    }

    /// Lightweight color-only update for existing `<mark>` nodes when the reading theme changes,
    /// avoiding DOM teardown or `TreeWalker` rescans during zoom/typography adjustments.
    static func updateHighlightColorsScript(
        annotations: [EPUBAnnotation],
        theme: EPUBReaderTheme
    ) -> String {
        var colorMap: [String: String] = [:]
        colorMap.reserveCapacity(annotations.count)
        for item in annotations {
            colorMap[item.id] = item.color.cssBackground(for: theme)
        }
        let encodedMap: String
        if let data = try? JSONEncoder().encode(colorMap),
           let str = String(data: data, encoding: .utf8) {
            encodedMap = str
        } else {
            encodedMap = "{}"
        }
        return """
        (() => {
            const colors = \(encodedMap);
            const marks = document.querySelectorAll('mark[data-moonreader-annotation]');
            for (const mark of marks) {
                const id = mark.getAttribute('data-moonreader-annotation');
                if (id && colors[id]) {
                    mark.style.backgroundColor = colors[id];
                }
            }
        })();
        """
    }
}
