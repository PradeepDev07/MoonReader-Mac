import MoonReaderCore
import SwiftUI
import WebKit

enum EPUBReaderTheme: String, CaseIterable, Identifiable {
    case light = "Light"
    case sepia = "Sepia"
    case dark = "Dark"
    case highContrast = "High Contrast"

    var id: String { rawValue }

    var colors: (background: String, foreground: String, link: String) {
        switch self {
        case .light:
            return ("#ffffff", "#242424", "#245ea8")
        case .sepia:
            return ("#f4ecd8", "#433422", "#805b32")
        case .dark:
            return ("#1c1c1e", "#e7e2d8", "#d5ad75")
        case .highContrast:
            return ("#000000", "#ffffff", "#7cc4ff")
        }
    }

    var nsBackgroundColor: NSColor {
        switch self {
        case .light:
            return .white
        case .sepia:
            return NSColor(calibratedRed: 0.957, green: 0.925, blue: 0.847, alpha: 1)
        case .dark:
            return NSColor(calibratedWhite: 0.11, alpha: 1)
        case .highContrast:
            return .black
        }
    }
}

enum EPUBFontFamily: String, CaseIterable, Identifiable {
    case publisher = "Publisher"
    case serif = "Serif"
    case sans = "Sans"
    case mono = "Mono"

    var id: String { rawValue }

    var cssFontFamily: String? {
        switch self {
        case .publisher:
            return nil
        case .serif:
            return "'New York', 'Iowan Old Style', Georgia, serif"
        case .sans:
            return "-apple-system, BlinkMacSystemFont, 'SF Pro Text', sans-serif"
        case .mono:
            return "'SF Mono', Menlo, monospace"
        }
    }
}

enum EPUBPageWidth: String, CaseIterable, Identifiable {
    case narrow = "Narrow"
    case standard = "Standard"
    case wide = "Wide"

    var id: String { rawValue }

    var maxWidthCSS: String {
        switch self {
        case .narrow: return "36rem"
        case .standard: return "46rem"
        case .wide: return "62rem"
        }
    }
}

struct EPUBReaderAppearance: Equatable {
    var theme: EPUBReaderTheme = .light
    var fontFamily: EPUBFontFamily = .publisher
    var fontScale: Int = 100
    var lineSpacing: Double = 1.65
    var pageWidth: EPUBPageWidth = .standard

    var css: String {
        let colors = theme.colors
        let fontRule = fontFamily.cssFontFamily.map { "font-family: \($0) !important;" } ?? ""
        let lineHeight = String(format: "%.2f", lineSpacing)
        return """
        html, body {
            background: \(colors.background) !important;
            color: \(colors.foreground) !important;
            font-size: \(fontScale)% !important;
            line-height: \(lineHeight) !important;
            \(fontRule)
        }
        body {
            max-width: \(pageWidth.maxWidthCSS) !important;
            margin: 0 auto !important;
            padding: 1.5rem max(1.25rem, 4vw) !important;
            box-sizing: border-box !important;
        }
        p, li, blockquote, div, span {
            line-height: \(lineHeight) !important;
            \(fontRule)
        }
        a { color: \(colors.link) !important; }
        img, svg { max-width: 100% !important; height: auto !important; }
        """
    }

    var styleInjectionScript: String {
        let encodedCSS = Self.javascriptStringLiteral(css)
        return """
        (() => {
            const styleId = 'moonreader-reader-style';
            let style = document.getElementById(styleId);
            if (!style) {
                style = document.createElement('style');
                style.id = styleId;
                (document.head || document.documentElement).appendChild(style);
            }
            style.textContent = \(encodedCSS);
        })();
        """
    }

    static func javascriptStringLiteral(_ value: String) -> String {
        guard
            let data = try? JSONEncoder().encode(value),
            let encoded = String(data: data, encoding: .utf8)
        else {
            return "\"\""
        }
        return encoded
    }
}

struct EPUBLocationSnapshot: Equatable {
    var anchor: String
    var quote: String
    var scrollFraction: Double
}

struct EPUBLocationRestoreTarget: Equatable {
    let id: UUID
    let anchor: String
    let quote: String
    let scrollFraction: Double
    let searchQuery: String?
    let searchOccurrence: Int

    static func position(
        anchor: String,
        quote: String,
        scrollFraction: Double
    ) -> EPUBLocationRestoreTarget {
        EPUBLocationRestoreTarget(
            id: UUID(),
            anchor: anchor,
            quote: quote,
            scrollFraction: scrollFraction,
            searchQuery: nil,
            searchOccurrence: 0
        )
    }

    static func searchHit(query: String, occurrence: Int) -> EPUBLocationRestoreTarget {
        EPUBLocationRestoreTarget(
            id: UUID(),
            anchor: "",
            quote: "",
            scrollFraction: 0,
            searchQuery: query,
            searchOccurrence: occurrence
        )
    }
}

private enum ReaderSidebarTab: String, CaseIterable, Identifiable {
    case contents = "Contents"
    case bookmarks = "Bookmarks"
    case search = "Search"

    var id: String { rawValue }
}

struct EPUBReaderScreen: View {
    let book: BookRecord
    @Environment(\.dismiss) private var dismiss
    @State private var contents: EpubContents?
    @State private var selectedHref: String?
    @State private var errorMessage: String?
    @State private var appearance = EPUBReaderAppearance()
    @State private var showSidebar = true
    @State private var sidebarTab: ReaderSidebarTab = .contents
    @State private var showTypographyPopover = false

    @State private var currentLocation = EPUBLocationSnapshot(
        anchor: "/0",
        quote: "",
        scrollFraction: 0
    )
    @State private var restoreTarget: EPUBLocationRestoreTarget?
    @State private var bookmarks: [ReaderBookmark] = []
    @State private var searchQuery = ""
    @State private var searchResults: [EpubSearchMatch] = []
    @State private var isSearching = false

    private var currentChapterIndex: Int {
        contents?.readingOrder.firstIndex(where: { $0.href == selectedHref }) ?? 0
    }

    private var currentChapterTitle: String {
        guard let href = selectedHref else { return book.title }
        if let nav = contents?.navigation.first(where: { $0.href == href }) {
            return nav.title
        }
        return "Chapter \(currentChapterIndex + 1)"
    }

    var body: some View {
        Group {
            if let contents, let chapterHref = selectedHref {
                VStack(spacing: 0) {
                    readerControls(contents: contents)
                    Divider()
                    HStack(spacing: 0) {
                        if showSidebar {
                            sidebarPanel(contents: contents)
                                .frame(minWidth: 220, idealWidth: 260, maxWidth: 310)
                            Divider()
                        }
                        EPUBWebView(
                            filePath: book.filePath,
                            resourcePath: chapterHref,
                            appearance: appearance,
                            restoreTarget: restoreTarget,
                            onLocationChanged: { snapshot in
                                currentLocation = snapshot
                                persistPosition(chapterHref: chapterHref, snapshot: snapshot)
                            }
                        )
                    }
                }
            } else if let errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "book.closed")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Could Not Open EPUB").font(.title2)
                    Text(errorMessage)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Opening book…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(book.title)
        .frame(minWidth: 820, minHeight: 540)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") {
                    persistCurrentChapterOnExit()
                    dismiss()
                }
            }
        }
        .onAppear(perform: loadPackage)
        .onDisappear(perform: persistCurrentChapterOnExit)
    }

    @ViewBuilder
    private func sidebarPanel(contents: EpubContents) -> some View {
        VStack(spacing: 0) {
            Picker("Sidebar", selection: $sidebarTab) {
                ForEach(ReaderSidebarTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(10)
            Divider()

            switch sidebarTab {
            case .contents:
                if contents.navigation.isEmpty {
                    Text("No table of contents entries.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(contents.navigation, id: \.href) { item in
                        Button {
                            navigateToChapter(item.href, target: nil)
                        } label: {
                            Text(item.title)
                                .fontWeight(item.href == selectedHref ? .semibold : .regular)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            case .bookmarks:
                bookmarksPanel
            case .search:
                searchPanel
            }
        }
    }

    private var bookmarksPanel: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(bookmarks.count) bookmarks")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Add Here") {
                    addBookmarkAtCurrentLocation()
                }
                .controlSize(.small)
            }
            .padding(10)
            Divider()

            if bookmarks.isEmpty {
                Text("Press Add Here or the bookmark button to save your spot.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(bookmarks, id: \.id) { bookmark in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(bookmark.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        if !bookmark.quote.isEmpty {
                            Text(bookmark.quote)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        navigateToChapter(
                            bookmark.chapterHref,
                            target: .position(
                                anchor: bookmark.anchor,
                                quote: bookmark.quote,
                                scrollFraction: bookmark.scrollFraction
                            )
                        )
                    }
                    .contextMenu {
                        Button("Delete Bookmark", role: .destructive) {
                            deleteBookmark(bookmark)
                        }
                    }
                }
            }
        }
    }

    private var searchPanel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                TextField("Search book…", text: $searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(performSearch)
                Button("Go") {
                    performSearch()
                }
                .disabled(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearching)
            }
            .padding([.horizontal, .top], 10)

            if isSearching {
                ProgressView("Searching…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if searchResults.isEmpty {
                Text(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                     ? "Enter a word or phrase to search all chapters."
                     : "No matches found.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(Array(searchResults.enumerated()), id: \.offset) { _, match in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(match.chapterTitle)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(match.snippet)
                            .font(.caption)
                            .lineLimit(3)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        navigateToChapter(
                            match.chapterHref,
                            target: .searchHit(
                                query: searchQuery.trimmingCharacters(in: .whitespacesAndNewlines),
                                occurrence: Int(match.occurrenceIndex)
                            )
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func readerControls(contents: EpubContents) -> some View {
        HStack(spacing: 12) {
            Button {
                showSidebar.toggle()
            } label: {
                Label("Sidebar", systemImage: "sidebar.left")
            }
            .help("Toggle reader sidebar")

            Button {
                moveChapter(by: -1, contents: contents)
            } label: {
                Label("Previous", systemImage: "chevron.left")
            }
            .disabled(currentChapterIndex == 0)

            Text("Chapter \(currentChapterIndex + 1) of \(contents.readingOrder.count)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Button {
                moveChapter(by: 1, contents: contents)
            } label: {
                Label("Next", systemImage: "chevron.right")
            }
            .disabled(currentChapterIndex >= contents.readingOrder.count - 1)

            Spacer()

            Button {
                addBookmarkAtCurrentLocation()
                sidebarTab = .bookmarks
                showSidebar = true
            } label: {
                Label("Bookmark", systemImage: "bookmark")
            }
            .keyboardShortcut("b", modifiers: [.command])
            .help("Bookmark current position (⌘B)")

            Button {
                sidebarTab = .search
                showSidebar = true
            } label: {
                Label("Search", systemImage: "magnifyingglass")
            }
            .keyboardShortcut("f", modifiers: [.command])
            .help("Search in book (⌘F)")

            Picker("Theme", selection: $appearance.theme) {
                ForEach(EPUBReaderTheme.allCases) { theme in
                    Text(theme.rawValue).tag(theme)
                }
            }
            .labelsHidden()
            .frame(width: 125)

            Button {
                appearance.fontScale = max(80, appearance.fontScale - 10)
            } label: {
                Image(systemName: "textformat.size.smaller")
            }
            .help("Decrease text size")
            .disabled(appearance.fontScale <= 80)

            Text("\(appearance.fontScale)%")
                .font(.caption)
                .monospacedDigit()
                .frame(width: 42)

            Button {
                appearance.fontScale = min(200, appearance.fontScale + 10)
            } label: {
                Image(systemName: "textformat.size.larger")
            }
            .help("Increase text size")
            .disabled(appearance.fontScale >= 200)

            Button {
                showTypographyPopover.toggle()
            } label: {
                Label("Typography", systemImage: "textformat")
            }
            .help("Typography and layout settings")
            .popover(isPresented: $showTypographyPopover, arrowEdge: .bottom) {
                typographyPopover
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var typographyPopover: some View {
        Form {
            Picker("Font", selection: $appearance.fontFamily) {
                ForEach(EPUBFontFamily.allCases) { family in
                    Text(family.rawValue).tag(family)
                }
            }
            Picker("Page Width", selection: $appearance.pageWidth) {
                ForEach(EPUBPageWidth.allCases) { width in
                    Text(width.rawValue).tag(width)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Line Spacing")
                    Spacer()
                    Text(String(format: "%.2f", appearance.lineSpacing))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $appearance.lineSpacing, in: 1.2...2.2, step: 0.05)
            }
        }
        .formStyle(.grouped)
        .frame(width: 280)
        .padding(8)
    }

    private func moveChapter(by offset: Int, contents: EpubContents) {
        let nextIndex = currentChapterIndex + offset
        guard contents.readingOrder.indices.contains(nextIndex) else { return }
        navigateToChapter(contents.readingOrder[nextIndex].href, target: nil)
    }

    private func navigateToChapter(_ href: String, target: EPUBLocationRestoreTarget?) {
        selectedHref = href
        restoreTarget = target
        let snapshot = target.map {
            EPUBLocationSnapshot(
                anchor: $0.anchor,
                quote: $0.quote,
                scrollFraction: $0.scrollFraction
            )
        } ?? EPUBLocationSnapshot(anchor: "/0", quote: "", scrollFraction: 0)
        currentLocation = snapshot
        persistPosition(chapterHref: href, snapshot: snapshot)
    }

    private func loadPackage() {
        do {
            let package = try inspectEpub(filePath: book.filePath)
            contents = package
            bookmarks = (try? listReaderBookmarks(bookId: book.id)) ?? []

            if let saved = try? getReadingPosition(bookId: book.id),
               package.readingOrder.contains(where: { $0.href == saved.chapterHref }) {
                selectedHref = saved.chapterHref
                let snapshot = EPUBLocationSnapshot(
                    anchor: saved.anchor,
                    quote: saved.quote,
                    scrollFraction: saved.scrollFraction
                )
                currentLocation = snapshot
                restoreTarget = .position(
                    anchor: saved.anchor,
                    quote: saved.quote,
                    scrollFraction: saved.scrollFraction
                )
            } else {
                selectedHref = package.readingOrder.first?.href
            }

            if selectedHref == nil {
                errorMessage = "This EPUB does not contain a readable chapter."
            }
        } catch {
            errorMessage = String(describing: error)
        }
    }

    private func persistPosition(chapterHref: String, snapshot: EPUBLocationSnapshot) {
        let spineIdx = UInt32(max(0, contents?.readingOrder.firstIndex(where: { $0.href == chapterHref }) ?? 0))
        _ = try? saveReadingPosition(
            bookId: book.id,
            spineIndex: spineIdx,
            chapterHref: chapterHref,
            anchor: snapshot.anchor,
            quote: snapshot.quote,
            scrollFraction: snapshot.scrollFraction
        )
    }

    private func persistCurrentChapterOnExit() {
        guard let href = selectedHref else { return }
        persistPosition(chapterHref: href, snapshot: currentLocation)
    }

    private func addBookmarkAtCurrentLocation() {
        guard let href = selectedHref else { return }
        let spineIdx = UInt32(max(0, currentChapterIndex))
        do {
            let created = try addReaderBookmark(
                bookId: book.id,
                title: currentChapterTitle,
                spineIndex: spineIdx,
                chapterHref: href,
                anchor: currentLocation.anchor,
                quote: currentLocation.quote,
                scrollFraction: currentLocation.scrollFraction
            )
            bookmarks.insert(created, at: 0)
        } catch {
            errorMessage = String(describing: error)
        }
    }

    private func deleteBookmark(_ bookmark: ReaderBookmark) {
        do {
            try deleteReaderBookmark(bookmarkId: bookmark.id)
            bookmarks.removeAll { $0.id == bookmark.id }
        } catch {
            errorMessage = String(describing: error)
        }
    }

    private func performSearch() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        let bookId = book.id
        let filePath = book.filePath
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try searchEpubText(bookId: bookId, filePath: filePath, query: trimmed)
            }
            DispatchQueue.main.async {
                self.isSearching = false
                switch result {
                case .success(let matches):
                    self.searchResults = matches
                case .failure(let error):
                    self.errorMessage = String(describing: error)
                }
            }
        }
    }
}

private struct EPUBWebView: NSViewRepresentable {
    let filePath: String
    let resourcePath: String
    let appearance: EPUBReaderAppearance
    let restoreTarget: EPUBLocationRestoreTarget?
    let onLocationChanged: (EPUBLocationSnapshot) -> Void

    func makeCoordinator() -> NavigationCoordinator {
        NavigationCoordinator(
            appearance: appearance,
            restoreTarget: restoreTarget,
            onLocationChanged: onLocationChanged
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false

        let userScript = WKUserScript(
            source: appearance.styleInjectionScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false,
            in: .defaultClient
        )
        configuration.userContentController.addUserScript(userScript)

        let trackerScript = WKUserScript(
            source: Self.locationTrackerScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: .defaultClient
        )
        configuration.userContentController.addUserScript(trackerScript)
        configuration.userContentController.add(
            WeakScriptMessageHandler(delegate: context.coordinator),
            contentWorld: .defaultClient,
            name: "moonreaderPosition"
        )

        configuration.setURLSchemeHandler(
            EPUBResourceSchemeHandler(filePath: filePath),
            forURLScheme: "moonreader-epub"
        )

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.underPageBackgroundColor = appearance.theme.nsBackgroundColor
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let appearanceChanged = context.coordinator.appearance != appearance
        let targetChanged = context.coordinator.restoreTarget?.id != restoreTarget?.id
        context.coordinator.appearance = appearance
        context.coordinator.restoreTarget = restoreTarget
        context.coordinator.onLocationChanged = onLocationChanged
        webView.underPageBackgroundColor = appearance.theme.nsBackgroundColor

        if let url = Self.resourceURL(resourcePath), webView.url != url {
            webView.load(URLRequest(url: url))
        } else {
            if appearanceChanged {
                context.coordinator.applyAppearance(to: webView)
            }
            if targetChanged, let target = restoreTarget {
                context.coordinator.applyRestoreTarget(target, to: webView)
            }
        }
    }

    private static func resourceURL(_ path: String) -> URL? {
        var components = URLComponents()
        components.scheme = "moonreader-epub"
        components.host = "book"
        components.path = "/" + path
        return components.url
    }

    private static let locationTrackerScript = """
    (() => {
        if (window.__moonreaderLocationInstalled) return;
        window.__moonreaderLocationInstalled = true;

        function computeAnchor(el) {
            const path = [];
            let cur = el;
            while (cur && cur !== document.body && cur.parentElement) {
                const siblings = cur.parentElement.children;
                let idx = 0;
                for (let i = 0; i < siblings.length; i++) {
                    if (siblings[i] === cur) { idx = i; break; }
                }
                path.unshift(idx);
                cur = cur.parentElement;
            }
            return '/' + path.join('/');
        }

        function firstVisibleBlock() {
            const blocks = document.body ? document.body.querySelectorAll('p, h1, h2, h3, h4, h5, h6, li, blockquote, div') : [];
            for (const el of blocks) {
                const rect = el.getBoundingClientRect();
                const text = (el.innerText || '').trim();
                if (text.length > 0 && rect.bottom > 10 && rect.top < window.innerHeight) {
                    return el;
                }
            }
            return document.body;
        }

        let timer = null;
        function report() {
            const maxScroll = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
            const fraction = Math.max(0, Math.min(1, window.scrollY / maxScroll));
            const el = firstVisibleBlock();
            const anchor = el ? computeAnchor(el) : '/0';
            const quote = el ? (el.innerText || '').trim().slice(0, 120) : '';
            window.webkit.messageHandlers.moonreaderPosition.postMessage({
                anchor,
                quote,
                scrollFraction: fraction
            });
        }

        window.addEventListener('scroll', () => {
            clearTimeout(timer);
            timer = setTimeout(report, 350);
        }, { passive: true });
    })();
    """

    final class NavigationCoordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var appearance: EPUBReaderAppearance
        var restoreTarget: EPUBLocationRestoreTarget?
        var onLocationChanged: (EPUBLocationSnapshot) -> Void
        private var lastAppliedTargetID: UUID?

        init(
            appearance: EPUBReaderAppearance,
            restoreTarget: EPUBLocationRestoreTarget?,
            onLocationChanged: @escaping (EPUBLocationSnapshot) -> Void
        ) {
            self.appearance = appearance
            self.restoreTarget = restoreTarget
            self.onLocationChanged = onLocationChanged
        }

        func applyAppearance(to webView: WKWebView) {
            webView.evaluateJavaScript(
                appearance.styleInjectionScript,
                in: nil,
                in: .defaultClient
            ) { _ in }
        }

        func applyRestoreTarget(_ target: EPUBLocationRestoreTarget, to webView: WKWebView) {
            lastAppliedTargetID = target.id
            let anchorLit = EPUBReaderAppearance.javascriptStringLiteral(target.anchor)
            let quoteLit = EPUBReaderAppearance.javascriptStringLiteral(target.quote)
            let queryLit = EPUBReaderAppearance.javascriptStringLiteral(target.searchQuery ?? "")
            let script = """
            (() => {
                const searchQuery = \(queryLit);
                if (searchQuery) {
                    const lowerQuery = searchQuery.toLowerCase();
                    const walker = document.createTreeWalker(document.body || document.documentElement, NodeFilter.SHOW_TEXT);
                    let seen = 0;
                    let node;
                    while ((node = walker.nextNode())) {
                        const text = node.nodeValue || '';
                        const lower = text.toLowerCase();
                        let pos = 0;
                        while (true) {
                            const idx = lower.indexOf(lowerQuery, pos);
                            if (idx === -1) break;
                            if (seen === \(target.searchOccurrence)) {
                                const range = document.createRange();
                                range.setStart(node, idx);
                                range.setEnd(node, idx + searchQuery.length);
                                const sel = window.getSelection();
                                sel.removeAllRanges();
                                sel.addRange(range);
                                if (node.parentElement) {
                                    node.parentElement.scrollIntoView({ block: 'center' });
                                }
                                return;
                            }
                            seen++;
                            pos = idx + lowerQuery.length;
                        }
                    }
                }

                const anchor = \(anchorLit);
                if (anchor && anchor.startsWith('/')) {
                    const parts = anchor.slice(1).split('/').filter(Boolean).map(Number);
                    let cur = document.body;
                    for (const idx of parts) {
                        if (!cur || !cur.children || idx < 0 || idx >= cur.children.length) {
                            cur = null;
                            break;
                        }
                        cur = cur.children[idx];
                    }
                    if (cur) {
                        cur.scrollIntoView({ block: 'start' });
                        return;
                    }
                }

                const quote = \(quoteLit);
                if (quote && quote.length > 6 && document.body) {
                    const snippet = quote.slice(0, 48).toLowerCase();
                    const blocks = document.body.querySelectorAll('p, h1, h2, h3, h4, h5, h6, li, blockquote, div');
                    for (const el of blocks) {
                        if ((el.innerText || '').toLowerCase().includes(snippet)) {
                            el.scrollIntoView({ block: 'start' });
                            return;
                        }
                    }
                }

                const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
                window.scrollTo(0, maxScroll * \(target.scrollFraction));
            })();
            """
            webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            applyAppearance(to: webView)
            if let target = restoreTarget, lastAppliedTargetID != target.id {
                applyRestoreTarget(target, to: webView)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(
                navigationAction.request.url?.scheme == "moonreader-epub" ? .allow : .cancel
            )
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard
                let body = message.body as? [String: Any],
                let anchor = body["anchor"] as? String,
                let quote = body["quote"] as? String,
                let fraction = body["scrollFraction"] as? Double
            else {
                return
            }
            onLocationChanged(
                EPUBLocationSnapshot(
                    anchor: anchor,
                    quote: quote,
                    scrollFraction: fraction
                )
            )
        }
    }
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

private final class EPUBResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    private let filePath: String
    private let taskLock = NSLock()
    private var activeTasks = Set<ObjectIdentifier>()

    init(filePath: String) {
        self.filePath = filePath
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard
            let url = urlSchemeTask.request.url,
            url.host == "book",
            let encodedPath = URLComponents(
                url: url,
                resolvingAgainstBaseURL: false
            )?.percentEncodedPath
        else {
            urlSchemeTask.didFailWithError(EPUBResourceError.invalidURL)
            return
        }

        let taskID = ObjectIdentifier(urlSchemeTask)
        taskLock.lock()
        activeTasks.insert(taskID)
        taskLock.unlock()

        let pathComponents = encodedPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0).removingPercentEncoding ?? "" }
        let memberPath = pathComponents.joined(separator: "/")

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let resource = try readEpubResource(
                    filePath: self.filePath,
                    memberPath: memberPath
                )
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": resource.mediaType,
                        "X-Content-Type-Options": "nosniff",
                        "Content-Security-Policy": "default-src 'none'; img-src moonreader-epub: data:; style-src moonreader-epub: 'unsafe-inline'; font-src moonreader-epub:; script-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'"
                    ]
                )!
                DispatchQueue.main.async {
                    guard self.finishTask(taskID) else { return }
                    urlSchemeTask.didReceive(response)
                    urlSchemeTask.didReceive(Data(resource.bytes))
                    urlSchemeTask.didFinish()
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.finishTask(taskID) else { return }
                    urlSchemeTask.didFailWithError(error)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        taskLock.lock()
        activeTasks.remove(ObjectIdentifier(urlSchemeTask))
        taskLock.unlock()
    }

    private func finishTask(_ taskID: ObjectIdentifier) -> Bool {
        taskLock.lock()
        defer { taskLock.unlock() }
        return activeTasks.remove(taskID) != nil
    }
}

private enum EPUBResourceError: LocalizedError {
    case invalidURL

    var errorDescription: String? {
        "The EPUB resource URL is invalid."
    }
}
