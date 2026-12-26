import AppKit
import MoonReaderCore
import SwiftUI
import WebKit

private enum ReaderSidebarTab: String, CaseIterable, Identifiable {
    case contents = "Contents"
    case bookmarks = "Bookmarks"
    case search = "Search"

    var id: String { rawValue }
}

private final class WebViewControllerBridge: ObservableObject {
    weak var webView: WKWebView?
}

struct EPUBReaderScreen: View {
    let book: BookRecord
    let onBackToLibrary: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("moonreader.defaultReaderTheme") private var defaultThemeRaw = "Light"
    @AppStorage("moonreader.defaultReaderLayout") private var defaultLayoutRaw = "Continuous"
    @AppStorage("moonreader.defaultReaderFontSize") private var defaultFontScale = 100

    @State private var contents: EpubContents?
    @State private var selectedHref: String?
    @State private var errorMessage: String?
    @State private var appearance = EPUBReaderAppearance()
    @State private var showSidebar = true
    @State private var didApplyInitialSizeRule = false
    @State private var sidebarTab: ReaderSidebarTab = .contents
    @State private var showTypographyPopover = false
    @State private var typographyInitialTab = 0
    @State private var showToolsPopover = false
    @State private var hasLoadedPreferences = false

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
    @State private var sessionStartedAt = Date()
    @State private var viewportWidth: CGFloat = 1140
    @State private var pendingChapterAutoSpeak = false

    @StateObject private var webBridge = WebViewControllerBridge()
    @StateObject private var speech = SpeechService()
    @StateObject private var highlightStore: HighlightAppearanceStore

    init(book: BookRecord, onBackToLibrary: @escaping () -> Void) {
        self.book = book
        self.onBackToLibrary = onBackToLibrary
        _highlightStore = StateObject(wrappedValue: HighlightAppearanceStore(bookID: book.id))
    }

    private var sizeClass: ReaderSizeClass {
        ReaderSizeClass(width: viewportWidth)
    }

    private var isCompact: Bool {
        sizeClass == .compact
    }

    private var effectiveAppearance: EPUBReaderAppearance {
        var copy = appearance
        copy.layoutMode = appearance.effectiveLayoutMode(forWidth: viewportWidth)
        copy.isCompactViewport = isCompact
        return copy
    }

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

    private var overallProgressFraction: Double {
        guard let count = contents?.readingOrder.count, count > 0 else { return 0 }
        let chapterBase = Double(currentChapterIndex)
        let chapterSpan = currentLocation.scrollFraction
        return min(1.0, max(0.0, (chapterBase + chapterSpan) / Double(count)))
    }

    var body: some View {
        GeometryReader { proxy in
            Group {
                if let contents, let chapterHref = selectedHref {
                    VStack(spacing: 0) {
                        readerControls(contents: contents)
                        Divider()
                        HStack(spacing: 0) {
                            if showSidebar {
                                sidebarPanel(contents: contents)
                                    .frame(
                                        minWidth: isCompact ? 200 : MoonReaderMetrics.readerSidebarMinWidth,
                                        idealWidth: isCompact ? 220 : MoonReaderMetrics.readerSidebarIdealWidth,
                                        maxWidth: isCompact ? 250 : MoonReaderMetrics.readerSidebarMaxWidth
                                    )
                                    .background(MoonReaderColors.sidebarSurface)
                                Divider()
                            }
                            ZStack {
                                EPUBWebView(
                                    filePath: book.filePath,
                                    resourcePath: chapterHref,
                                    appearance: effectiveAppearance,
                                    restoreTarget: restoreTarget,
                                    bridge: webBridge,
                                    onLocationChanged: { snapshot in
                                        currentLocation = snapshot
                                        persistPosition(chapterHref: chapterHref, snapshot: snapshot)
                                    },
                                    onPageBoundary: { delta in
                                        moveChapter(by: delta, contents: contents, enterFromEnd: delta < 0)
                                    },
                                    onChapterLoaded: {
                                        if pendingChapterAutoSpeak {
                                            pendingChapterAutoSpeak = false
                                            startReadAloudFromChapter(fromTop: true)
                                        }
                                    }
                                )

                                if appearance.brightness < 0.999 {
                                    Color.black
                                        .opacity(max(0, min(0.55, 1.0 - appearance.brightness)))
                                        .allowsHitTesting(false)
                                }
                            }
                        }

                        if speech.isSpeaking {
                            AudioPlaybackBar(
                                speech: speech,
                                chapterTitle: currentChapterTitle,
                                isCompact: isCompact,
                                activeHighlightHex: highlightStore.activeAppearance.highlightHex,
                                onOpenHighlightSettings: {
                                    typographyInitialTab = 1
                                    showTypographyPopover = true
                                },
                                onStopAndClear: stopReadAloud
                            )
                        }

                        Divider()
                        readerStatusBar(contents: contents)
                    }
                } else if let errorMessage {
                    VStack(spacing: 0) {
                        minimalBackToolbar
                        Divider()
                        MoonReaderErrorState(
                            title: "Could Not Open EPUB",
                            message: errorMessage,
                            systemImage: "book.closed",
                            retryTitle: "Back to Library",
                            retryAction: exitReader
                        )
                    }
                } else {
                    VStack(spacing: 0) {
                        minimalBackToolbar
                        Divider()
                        MoonReaderLoadingState(message: "Opening book…")
                    }
                }
            }
            .onAppear {
                viewportWidth = proxy.size.width
                if !didApplyInitialSizeRule {
                    didApplyInitialSizeRule = true
                    if ReaderSizeClass(width: proxy.size.width) == .compact {
                        showSidebar = false
                    }
                }
            }
            .onChange(of: proxy.size.width) { newWidth in
                viewportWidth = newWidth
            }
        }
        .navigationTitle(book.title)
        .onAppear {
            sessionStartedAt = Date()
            speech.onChapterCompleted = {
                handleSpeechChapterCompleted()
            }
            loadPackage()
        }
        .onDisappear {
            stopReadAloud()
            finishReadingSession()
        }
        .onChange(of: appearance) { newValue in
            guard hasLoadedPreferences else { return }
            _ = try? saveBookPreferences(prefs: newValue.toCorePreferences(bookId: book.id))
            syncHighlightStyleOnly()
        }
        .onChange(of: speech.activeHighlight) { newHighlight in
            if let newHighlight {
                applySpeechHighlight(newHighlight)
            } else if highlightStore.activeAppearance.clearHighlightOnStop {
                clearSpeechHighlight()
            }
        }
        .onChange(of: highlightStore.globalAppearance) { _ in
            syncHighlightStyleOnly()
        }
        .onChange(of: highlightStore.bookOverride) { _ in
            syncHighlightStyleOnly()
        }
    }

    private var minimalBackToolbar: some View {
        ReaderToolbarBar {
            ToolbarPillButton("Library", systemImage: "chevron.left", helpText: "Back to Library (Esc)") {
                exitReader()
            }
            .keyboardShortcut(.escape, modifiers: [])
        } center: {
            Text(book.title)
                .font(.headline)
                .lineLimit(1)
        } trailing: {
            EmptyView()
        }
    }

    private func readerStatusBar(contents: EpubContents) -> some View {
        var details: [String] = []
        if appearance.layoutMode.isPaged {
            details.append("Page \(currentLocation.pageIndex + 1) of \(max(1, currentLocation.pageCount))")
        }
        details.append("\(Int((overallProgressFraction * 100).rounded()))% complete")
        details.append("Chapter \(currentChapterIndex + 1)/\(contents.readingOrder.count)")
        return ReaderFooterBar(leadingText: currentChapterTitle, detailItems: details)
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
            .padding(MoonReaderSpacing.sm)
            Divider()

            switch sidebarTab {
            case .contents:
                if contents.navigation.isEmpty {
                    MoonReaderEmptyState(
                        title: "No Table of Contents",
                        systemImage: "list.bullet",
                        message: "This book has \(contents.readingOrder.count) readable chapters."
                    )
                } else {
                    List(Array(contents.navigation.enumerated()), id: \.offset) { _, item in
                        Button {
                            navigateToChapter(item.href, target: nil)
                        } label: {
                            HStack(spacing: MoonReaderSpacing.xs) {
                                Text(item.title)
                                    .font(.subheadline)
                                    .fontWeight(item.href == selectedHref ? .semibold : .regular)
                                    .foregroundStyle(item.href == selectedHref ? Color.accentColor : Color.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.sidebar)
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
                Text("Press Add Here or ⌘B to bookmark this spot.")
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
        ReaderToolbarBar {
            if isCompact {
                ToolbarIconButton(
                    title: "Back to Library",
                    systemImage: "chevron.left",
                    helpText: "Back to Library (Esc)"
                ) {
                    exitReader()
                }
                .keyboardShortcut(.escape, modifiers: [])
            } else {
                ToolbarPillButton("Library", systemImage: "chevron.left", helpText: "Back to Library (Esc / ⌘[)") {
                    exitReader()
                }
                .keyboardShortcut(.escape, modifiers: [])
            }

            ToolbarIconButton(
                title: "Toggle Sidebar",
                systemImage: "sidebar.left",
                isActive: showSidebar,
                helpText: "Show or hide contents, bookmarks, and search"
            ) {
                showSidebar.toggle()
            }

            Divider()
                .frame(height: 16)
                .padding(.horizontal, MoonReaderSpacing.xxs)

            ToolbarIconButton(
                title: "Previous",
                systemImage: "chevron.left",
                isDisabled: currentChapterIndex == 0 && (!effectiveAppearance.layoutMode.isPaged || currentLocation.pageIndex == 0),
                helpText: "Previous page or chapter (←)"
            ) {
                stepPageOrChapter(delta: -1, contents: contents)
            }
            .keyboardShortcut(.leftArrow, modifiers: [])

            ToolbarIconButton(
                title: "Next",
                systemImage: "chevron.right",
                isDisabled: currentChapterIndex >= contents.readingOrder.count - 1
                    && (!effectiveAppearance.layoutMode.isPaged || currentLocation.pageIndex >= max(0, currentLocation.pageCount - 1)),
                helpText: "Next page or chapter (→)"
            ) {
                stepPageOrChapter(delta: 1, contents: contents)
            }
            .keyboardShortcut(.rightArrow, modifiers: [])
        } center: {
            Picker("Layout Mode", selection: $appearance.layoutMode) {
                ForEach(EPUBLayoutMode.allCases) { mode in
                    if mode != .twoPage || sizeClass.allowsTwoPage {
                        Image(systemName: mode.symbol)
                            .help(mode.rawValue)
                            .accessibilityLabel(mode.rawValue)
                            .tag(mode)
                    }
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: sizeClass.allowsTwoPage ? 118 : 82)
            .help(sizeClass.allowsTwoPage
                  ? "Reading layout: Scroll, Single Page, or Two-Page Spread"
                  : "Reading layout: Scroll or Single Page (widen window for Two-Page Spread)")
        } trailing: {
            ToolbarIconButton(
                title: speech.isSpeaking ? (speech.isPaused ? "Resume Read Aloud" : "Pause Read Aloud") : "Read Aloud",
                systemImage: speech.isSpeaking ? "speaker.wave.2.fill" : "speaker.wave.2",
                isActive: speech.isSpeaking,
                helpText: "Synchronized Read Aloud"
            ) {
                if speech.isSpeaking {
                    speech.togglePause()
                } else {
                    startReadAloudFromChapter(fromTop: false)
                }
            }

            if !isCompact {
                ToolbarIconButton(
                    title: "Add Bookmark",
                    systemImage: "bookmark",
                    helpText: "Bookmark current location (⌘B)"
                ) {
                    addBookmarkAtCurrentLocation()
                    sidebarTab = .bookmarks
                    showSidebar = true
                }
                .keyboardShortcut("b", modifiers: [.command])

                ToolbarIconButton(
                    title: "Search in Book",
                    systemImage: "magnifyingglass",
                    isActive: showSidebar && sidebarTab == .search,
                    helpText: "Search book text (⌘F)"
                ) {
                    sidebarTab = .search
                    showSidebar = true
                }
                .keyboardShortcut("f", modifiers: [.command])
            }

            ToolbarPillButton(
                "Aa",
                isActive: showTypographyPopover,
                helpText: "Themes, font, text size, spacing, and highlight settings"
            ) {
                typographyInitialTab = 0
                showTypographyPopover.toggle()
            }
            .popover(isPresented: $showTypographyPopover, arrowEdge: .bottom) {
                typographyPopover
            }

            Menu {
                if isCompact {
                    Button("Bookmark Current Spot (⌘B)") {
                        addBookmarkAtCurrentLocation()
                        sidebarTab = .bookmarks
                        showSidebar = true
                    }
                    .keyboardShortcut("b", modifiers: [.command])

                    Button("Search in Book (⌘F)") {
                        sidebarTab = .search
                        showSidebar = true
                    }
                    .keyboardShortcut("f", modifiers: [.command])
                    Divider()
                }

                Button("Dictionary & Translation…") {
                    showToolsPopover = true
                }

                Button("Highlight Appearance…") {
                    typographyInitialTab = 1
                    showTypographyPopover = true
                }

                Divider()

                Button("Smaller Text (⌘-)") {
                    appearance.fontScale = max(80, appearance.fontScale - 10)
                }
                .keyboardShortcut("-", modifiers: [.command])
                .disabled(appearance.fontScale <= 80)

                Button("Larger Text (⌘=)") {
                    appearance.fontScale = min(200, appearance.fontScale + 10)
                }
                .keyboardShortcut("=", modifiers: [.command])
                .disabled(appearance.fontScale >= 200)

                Divider()

                Toggle("Restore Publisher Formatting", isOn: $appearance.usePublisherFormatting)

                Button("Table of Contents") {
                    sidebarTab = .contents
                    showSidebar = true
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 13, weight: .medium))
                    .frame(minWidth: MoonReaderMetrics.controlMinHitSize, minHeight: MoonReaderMetrics.controlMinHitSize)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("More reading options")
            .accessibilityLabel("More reading options")
            .popover(isPresented: $showToolsPopover, arrowEdge: .bottom) {
                ReadingToolsPopover(
                    fetchVisibleText: { completion in
                        webBridge.webView?.extractText(
                            script: "document.body ? document.body.innerText : ''",
                            completion: completion
                        )
                    },
                    fetchSelection: { completion in
                        webBridge.webView?.extractText(
                            script: "window.getSelection ? window.getSelection().toString() : ''",
                            completion: completion
                        )
                    },
                    onStartSynchronizedReadAloud: {
                        showToolsPopover = false
                        startReadAloudFromChapter(fromTop: false)
                    }
                )
            }
        }
    }

    private var typographyPopover: some View {
        ReaderAppearancePopover(
            appearance: $appearance,
            showPublisherToggle: true,
            highlightStore: highlightStore,
            initialTab: typographyInitialTab
        )
    }

    private func exitReader() {
        stopReadAloud()
        finishReadingSession()
        onBackToLibrary()
    }

    private func stepPageOrChapter(delta: Int, contents: EpubContents) {
        if effectiveAppearance.layoutMode.isPaged, let webView = webBridge.webView {
            EPUBWebView.evaluatePageTurn(delta: delta, in: webView) { boundaryDelta in
                moveChapter(by: boundaryDelta, contents: contents, enterFromEnd: boundaryDelta < 0)
            }
        } else {
            moveChapter(by: delta, contents: contents, enterFromEnd: false)
        }
    }

    private func moveChapter(by offset: Int, contents: EpubContents, enterFromEnd: Bool) {
        let nextIndex = currentChapterIndex + offset
        guard contents.readingOrder.indices.contains(nextIndex) else { return }
        if !pendingChapterAutoSpeak {
            stopReadAloud()
        }
        navigateToChapter(
            contents.readingOrder[nextIndex].href,
            target: enterFromEnd && effectiveAppearance.layoutMode.isPaged ? .chapterEnd() : nil
        )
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
        let bookID = book.id
        let filePath = book.filePath

        if let prefs = try? getBookPreferences(bookId: bookID) {
            appearance = EPUBReaderAppearance(corePreferences: prefs)
        } else {
            appearance = EPUBReaderAppearance(
                defaultThemeRaw: defaultThemeRaw,
                defaultLayoutRaw: defaultLayoutRaw,
                defaultFontScale: defaultFontScale
            )
        }
        hasLoadedPreferences = true

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let package = try inspectEpub(filePath: filePath)
                let savedBookmarks = (try? listReaderBookmarks(bookId: bookID)) ?? []
                let savedPosition = try? getReadingPosition(bookId: bookID)

                DispatchQueue.main.async {
                    contents = package
                    bookmarks = savedBookmarks

                    if let saved = savedPosition,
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
                }
            } catch {
                DispatchQueue.main.async {
                    errorMessage = String(describing: error)
                }
            }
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

    private func finishReadingSession() {
        if let href = selectedHref {
            persistPosition(chapterHref: href, snapshot: currentLocation)
        }
        let ended = Date()
        let startTs = Int64(sessionStartedAt.timeIntervalSince1970)
        let endTs = Int64(ended.timeIntervalSince1970)
        if endTs >= startTs {
            try? recordReadingSession(
                bookId: book.id,
                startedAt: startTs,
                endedAt: endTs,
                progressFraction: overallProgressFraction
            )
            sessionStartedAt = ended
        }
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

    private func startReadAloudFromChapter(fromTop: Bool) {
        guard let webView = webBridge.webView else { return }
        webView.evaluateJavaScript(
            EPUBSpeechScripts.extractChapterTextScript,
            in: nil,
            in: .defaultClient
        ) { result in
            guard case .success(let value) = result,
                  let dict = value as? [String: Any],
                  let text = dict["text"] as? String
            else {
                return
            }
            let visibleOffset = fromTop ? 0 : ((dict["visibleOffset"] as? Int) ?? 0)
            let segments = SpeechService.buildSentenceSegments(from: text)
            let startIdx = segments.firstIndex(where: { $0.endOffset > visibleOffset }) ?? 0
            DispatchQueue.main.async {
                self.speech.speak(segments: segments, startIndex: startIdx)
            }
        }
    }

    private func handleSpeechChapterCompleted() {
        guard let contents else {
            stopReadAloud()
            return
        }
        let nextIndex = currentChapterIndex + 1
        guard contents.readingOrder.indices.contains(nextIndex) else {
            stopReadAloud()
            return
        }
        pendingChapterAutoSpeak = true
        navigateToChapter(contents.readingOrder[nextIndex].href, target: nil)
    }

    private func stopReadAloud() {
        pendingChapterAutoSpeak = false
        let clearOnStop = highlightStore.activeAppearance.clearHighlightOnStop
        speech.stop()
        if clearOnStop {
            clearSpeechHighlight()
        }
    }

    private func applySpeechHighlight(_ highlight: SpeechHighlightRange) {
        guard let webView = webBridge.webView else { return }
        let hl = highlightStore.activeAppearance
        let bgCSS = hl.effectiveBackgroundCSS()
        let fgCSS = hl.resolvedForegroundHex(themeBackgroundHex: appearance.theme.colors.background)
        let script = EPUBSpeechScripts.applyHighlightScript(
            startOffset: highlight.startOffset,
            endOffset: highlight.endOffset,
            backgroundCSS: bgCSS,
            foregroundCSS: fgCSS,
            scrollIntoView: highlight.scrollIntoView,
            smoothScroll: !reduceMotion
        )
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in }
    }

    private func syncHighlightStyleOnly() {
        guard let webView = webBridge.webView else { return }
        let hl = highlightStore.activeAppearance
        let bgCSS = hl.effectiveBackgroundCSS()
        let fgCSS = hl.resolvedForegroundHex(themeBackgroundHex: appearance.theme.colors.background)
        let script = EPUBSpeechScripts.updateHighlightStyleScript(
            backgroundCSS: bgCSS,
            foregroundCSS: fgCSS
        )
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in }
    }

    private func clearSpeechHighlight() {
        webBridge.webView?.evaluateJavaScript(
            EPUBSpeechScripts.clearHighlightScript,
            in: nil,
            in: .defaultClient
        ) { _ in }
    }
}

private final class ReaderWKWebView: WKWebView {
    var isPagedMode = false
    var onSwipePageTurn: ((Int) -> Void)?
    private var lastSwipeAt = Date.distantPast
    private var accumulatedDeltaX: CGFloat = 0

    override func scrollWheel(with event: NSEvent) {
        guard isPagedMode else {
            super.scrollWheel(with: event)
            return
        }

        if event.phase == .ended || event.phase == .cancelled {
            accumulatedDeltaX = 0
            return
        }

        let deltaX = event.scrollingDeltaX
        let deltaY = event.scrollingDeltaY
        let primaryDelta = abs(deltaX) > abs(deltaY) ? deltaX : deltaY
        accumulatedDeltaX += primaryDelta

        let now = Date()
        if abs(accumulatedDeltaX) >= 24 && now.timeIntervalSince(lastSwipeAt) >= 0.25 {
            lastSwipeAt = now
            let direction = accumulatedDeltaX < 0 ? 1 : -1
            accumulatedDeltaX = 0
            onSwipePageTurn?(direction)
        }
    }

    override func keyDown(with event: NSEvent) {
        if isPagedMode {
            switch event.keyCode {
            case 123, 116: // Left arrow, Page Up
                onSwipePageTurn?(-1)
                return
            case 124, 121: // Right arrow, Page Down
                onSwipePageTurn?(1)
                return
            case 49: // Space / Shift+Space
                let backward = event.modifierFlags.contains(.shift)
                onSwipePageTurn?(backward ? -1 : 1)
                return
            default:
                break
            }
        }
        super.keyDown(with: event)
    }
}

private struct EPUBWebView: NSViewRepresentable {
    let filePath: String
    let resourcePath: String
    let appearance: EPUBReaderAppearance
    let restoreTarget: EPUBLocationRestoreTarget?
    let bridge: WebViewControllerBridge
    let onLocationChanged: (EPUBLocationSnapshot) -> Void
    let onPageBoundary: (Int) -> Void
    var onChapterLoaded: (() -> Void)? = nil

    func makeCoordinator() -> NavigationCoordinator {
        NavigationCoordinator(
            appearance: appearance,
            restoreTarget: restoreTarget,
            onLocationChanged: onLocationChanged,
            onPageBoundary: onPageBoundary,
            onChapterLoaded: onChapterLoaded
        )
    }

    func makeNSView(context: Context) -> ReaderWKWebView {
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

        let webView = ReaderWKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.underPageBackgroundColor = appearance.theme.nsBackgroundColor
        webView.isPagedMode = appearance.layoutMode.isPaged
        webView.onSwipePageTurn = { [weak webView, weak coordinator = context.coordinator] delta in
            guard let webView, let coordinator else { return }
            coordinator.turnPage(delta: delta, in: webView)
        }
        bridge.webView = webView
        return webView
    }

    func updateNSView(_ webView: ReaderWKWebView, context: Context) {
        let appearanceChanged = context.coordinator.appearance != appearance
        let targetChanged = context.coordinator.restoreTarget?.id != restoreTarget?.id
        context.coordinator.appearance = appearance
        context.coordinator.restoreTarget = restoreTarget
        context.coordinator.onLocationChanged = onLocationChanged
        context.coordinator.onPageBoundary = onPageBoundary
        context.coordinator.onChapterLoaded = onChapterLoaded
        webView.isPagedMode = appearance.layoutMode.isPaged
        webView.underPageBackgroundColor = appearance.theme.nsBackgroundColor
        bridge.webView = webView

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

    static func evaluatePageTurn(
        delta: Int,
        in webView: WKWebView,
        onBoundary: @escaping (Int) -> Void
    ) {
        let script = "window.__moonreaderTurnPage ? window.__moonreaderTurnPage(\(delta)) : { boundary: \(delta > 0 ? "'next'" : "'prev'") };"
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
            guard case .success(let value) = result,
                  let dict = value as? [String: Any],
                  let boundary = dict["boundary"] as? String
            else {
                return
            }
            onBoundary(boundary == "next" ? 1 : -1)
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
                if (text.length > 0 && rect.right > 0 && rect.left < window.innerWidth && rect.bottom > 10 && rect.top < window.innerHeight) {
                    return el;
                }
            }
            return document.body;
        }

        function getPageMetrics() {
            const root = document.documentElement;
            const stride = Math.max(1, window.innerWidth);
            const totalScroll = Math.max(stride, root.scrollWidth);
            const pageCount = Math.max(1, Math.ceil((totalScroll - 4) / stride));
            const pageIndex = Math.max(0, Math.min(pageCount - 1, Math.round(root.scrollLeft / stride)));
            return { pageIndex, pageCount, stride };
        }

        function report() {
            let fraction = 0;
            let pageIndex = 0;
            let pageCount = 1;
            if (window.__moonreaderIsPaged) {
                const metrics = getPageMetrics();
                pageIndex = metrics.pageIndex;
                pageCount = metrics.pageCount;
                fraction = pageCount > 1 ? pageIndex / (pageCount - 1) : 0;
            } else {
                const maxScroll = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
                fraction = Math.max(0, Math.min(1, window.scrollY / maxScroll));
            }
            const el = firstVisibleBlock();
            const anchor = el ? computeAnchor(el) : '/0';
            const quote = el ? (el.innerText || '').trim().slice(0, 120) : '';
            window.webkit.messageHandlers.moonreaderPosition.postMessage({
                anchor,
                quote,
                scrollFraction: fraction,
                pageIndex,
                pageCount
            });
        }

        window.__moonreaderReportState = report;

        window.__moonreaderTurnPage = (delta) => {
            if (!window.__moonreaderIsPaged) {
                return { boundary: delta > 0 ? 'next' : 'prev' };
            }
            const metrics = getPageMetrics();
            const nextPage = metrics.pageIndex + delta;
            if (nextPage < 0) {
                return { boundary: 'prev' };
            }
            if (nextPage >= metrics.pageCount) {
                return { boundary: 'next' };
            }
            document.documentElement.scrollLeft = nextPage * metrics.stride;
            report();
            return { turned: true, pageIndex: nextPage, pageCount: metrics.pageCount };
        };

        let timer = null;
        window.addEventListener('scroll', () => {
            clearTimeout(timer);
            timer = setTimeout(report, 300);
        }, { passive: true });
        window.addEventListener('resize', () => {
            clearTimeout(timer);
            timer = setTimeout(report, 150);
        });
    })();
    """

    final class NavigationCoordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var appearance: EPUBReaderAppearance
        var restoreTarget: EPUBLocationRestoreTarget?
        var onLocationChanged: (EPUBLocationSnapshot) -> Void
        var onPageBoundary: (Int) -> Void
        var onChapterLoaded: (() -> Void)?
        private var lastAppliedTargetID: UUID?

        init(
            appearance: EPUBReaderAppearance,
            restoreTarget: EPUBLocationRestoreTarget?,
            onLocationChanged: @escaping (EPUBLocationSnapshot) -> Void,
            onPageBoundary: @escaping (Int) -> Void,
            onChapterLoaded: (() -> Void)?
        ) {
            self.appearance = appearance
            self.restoreTarget = restoreTarget
            self.onLocationChanged = onLocationChanged
            self.onPageBoundary = onPageBoundary
            self.onChapterLoaded = onChapterLoaded
        }

        func applyAppearance(to webView: WKWebView) {
            webView.evaluateJavaScript(
                appearance.styleInjectionScript,
                in: nil,
                in: .defaultClient
            ) { _ in }
        }

        func turnPage(delta: Int, in webView: WKWebView) {
            EPUBWebView.evaluatePageTurn(delta: delta, in: webView) { [weak self] direction in
                self?.onPageBoundary(direction)
            }
        }

        func applyRestoreTarget(_ target: EPUBLocationRestoreTarget, to webView: WKWebView) {
            lastAppliedTargetID = target.id
            let anchorLit = EPUBReaderAppearance.javascriptStringLiteral(target.anchor)
            let quoteLit = EPUBReaderAppearance.javascriptStringLiteral(target.quote)
            let queryLit = EPUBReaderAppearance.javascriptStringLiteral(target.searchQuery ?? "")
            let startAtLastPage = target.startAtLastPage ? "true" : "false"
            let script = """
            (() => {
                if (\(startAtLastPage) && window.__moonreaderIsPaged) {
                    const stride = Math.max(1, window.innerWidth);
                    const pageCount = Math.max(1, Math.ceil((document.documentElement.scrollWidth - 4) / stride));
                    document.documentElement.scrollLeft = (pageCount - 1) * stride;
                    if (window.__moonreaderReportState) window.__moonreaderReportState();
                    return;
                }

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
                                    node.parentElement.scrollIntoView({ block: 'center', inline: 'start' });
                                }
                                if (window.__moonreaderReportState) window.__moonreaderReportState();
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
                        cur.scrollIntoView({ block: 'start', inline: 'start' });
                        if (window.__moonreaderReportState) window.__moonreaderReportState();
                        return;
                    }
                }

                const quote = \(quoteLit);
                if (quote && quote.length > 6 && document.body) {
                    const snippet = quote.slice(0, 48).toLowerCase();
                    const blocks = document.body.querySelectorAll('p, h1, h2, h3, h4, h5, h6, li, blockquote, div');
                    for (const el of blocks) {
                        if ((el.innerText || '').toLowerCase().includes(snippet)) {
                            el.scrollIntoView({ block: 'start', inline: 'start' });
                            if (window.__moonreaderReportState) window.__moonreaderReportState();
                            return;
                        }
                    }
                }

                if (window.__moonreaderIsPaged) {
                    const stride = Math.max(1, window.innerWidth);
                    const pageCount = Math.max(1, Math.ceil((document.documentElement.scrollWidth - 4) / stride));
                    const targetPage = Math.round((pageCount - 1) * \(target.scrollFraction));
                    document.documentElement.scrollLeft = targetPage * stride;
                } else {
                    const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
                    window.scrollTo(0, maxScroll * \(target.scrollFraction));
                }
                if (window.__moonreaderReportState) window.__moonreaderReportState();
            })();
            """
            webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            applyAppearance(to: webView)
            if let target = restoreTarget, lastAppliedTargetID != target.id {
                applyRestoreTarget(target, to: webView)
            }
            onChapterLoaded?()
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
            let pageIndex = (body["pageIndex"] as? Int) ?? 0
            let pageCount = max(1, (body["pageCount"] as? Int) ?? 1)
            onLocationChanged(
                EPUBLocationSnapshot(
                    anchor: anchor,
                    quote: quote,
                    scrollFraction: fraction,
                    pageIndex: pageIndex,
                    pageCount: pageCount
                )
            )
        }
    }
}

final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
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
