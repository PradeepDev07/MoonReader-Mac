import AppKit
import Combine
import MoonReaderCore
import SwiftUI
import WebKit

private enum ReaderSidebarTab: String, CaseIterable, Identifiable {
    case contents = "Contents"
    case bookmarks = "Bookmarks"
    case annotations = "Notes"
    case search = "Search"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .contents: "list.bullet"
        case .bookmarks: "bookmark"
        case .annotations: "highlighter"
        case .search: "magnifyingglass"
        }
    }
}

private final class WebViewControllerBridge: ObservableObject {
    weak var webView: WKWebView?
}

/// Coalesces frequent preference and reading-position SQLite writes off the main thread
/// so zooming, slider dragging, and scrolling never block UI interactions.
private final class EPUBPersistenceController: ObservableObject {
    private let queue = DispatchQueue(label: "com.moonreader.epub-persistence", qos: .utility)
    private let stateLock = NSLock()
    private var pendingPrefWorkItem: DispatchWorkItem?
    private var pendingPositionWorkItem: DispatchWorkItem?
    private var latestPrefs: (core: BookPreferences, extended: BookExtendedPreferences, bookID: String)?
    private var latestPosition: (bookID: String, spineIndex: UInt32, chapterHref: String, snapshot: EPUBLocationSnapshot)?

    func schedulePreferenceSave(
        bookID: String,
        corePreferences: BookPreferences,
        extendedPreferences: BookExtendedPreferences
    ) {
        stateLock.lock()
        latestPrefs = (corePreferences, extendedPreferences, bookID)
        pendingPrefWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.writeLatestPreferences()
        }
        pendingPrefWorkItem = item
        stateLock.unlock()
        queue.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    func schedulePositionSave(
        bookID: String,
        spineIndex: UInt32,
        chapterHref: String,
        snapshot: EPUBLocationSnapshot
    ) {
        stateLock.lock()
        latestPosition = (bookID, spineIndex, chapterHref, snapshot)
        pendingPositionWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.writeLatestPosition()
        }
        pendingPositionWorkItem = item
        stateLock.unlock()
        queue.asyncAfter(deadline: .now() + 0.45, execute: item)
    }

    func flushAll() {
        stateLock.lock()
        pendingPrefWorkItem?.cancel()
        pendingPrefWorkItem = nil
        pendingPositionWorkItem?.cancel()
        pendingPositionWorkItem = nil

        let prefsToWrite = latestPrefs
        let posToWrite = latestPosition
        latestPrefs = nil
        latestPosition = nil
        stateLock.unlock()

        guard prefsToWrite != nil || posToWrite != nil else { return }
        queue.async {
            if let prefsToWrite {
                _ = try? saveBookPreferences(prefs: prefsToWrite.core)
                BookExtendedPreferencesStore.shared.save(prefsToWrite.extended, bookID: prefsToWrite.bookID)
            }
            if let posToWrite {
                _ = try? saveReadingPosition(
                    bookId: posToWrite.bookID,
                    spineIndex: posToWrite.spineIndex,
                    chapterHref: posToWrite.chapterHref,
                    anchor: posToWrite.snapshot.anchor,
                    quote: posToWrite.snapshot.quote,
                    scrollFraction: posToWrite.snapshot.scrollFraction
                )
            }
        }
    }

    private func writeLatestPreferences() {
        stateLock.lock()
        let pending = latestPrefs
        latestPrefs = nil
        stateLock.unlock()
        guard let pending else { return }
        _ = try? saveBookPreferences(prefs: pending.core)
        BookExtendedPreferencesStore.shared.save(pending.extended, bookID: pending.bookID)
    }

    private func writeLatestPosition() {
        stateLock.lock()
        let pending = latestPosition
        latestPosition = nil
        stateLock.unlock()
        guard let pending else { return }
        _ = try? saveReadingPosition(
            bookId: pending.bookID,
            spineIndex: pending.spineIndex,
            chapterHref: pending.chapterHref,
            anchor: pending.snapshot.anchor,
            quote: pending.snapshot.quote,
            scrollFraction: pending.snapshot.scrollFraction
        )
    }

    deinit {
        stateLock.lock()
        pendingPrefWorkItem?.cancel()
        pendingPositionWorkItem?.cancel()
        stateLock.unlock()
    }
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
    @State private var isDistractionFree = false
    @State private var isHoveringDistractionFreeReveal = false

    @State private var currentLocation = EPUBLocationSnapshot(
        anchor: "/0",
        quote: "",
        scrollFraction: 0
    )
    @State private var restoreTarget: EPUBLocationRestoreTarget?
    @State private var bookmarks: [ReaderBookmark] = []
    @State private var annotations: [EPUBAnnotation] = []
    @State private var annotationFilterColor: EPUBHighlightColor?
    @State private var editingAnnotation: EPUBAnnotation?
    @State private var hasTextSelection = false
    @State private var searchQuery = ""
    @State private var searchResults: [EpubSearchMatch] = []
    @State private var isSearching = false
    @State private var sessionStartedAt = Date()
    @State private var sizeClass: ReaderSizeClass = .wide
    @State private var lastRenderedTheme: EPUBReaderTheme = .light
    @State private var pendingChapterAutoSpeak = false

    @StateObject private var webBridge = WebViewControllerBridge()
    @StateObject private var speech = SpeechService()
    @StateObject private var highlightStore: HighlightAppearanceStore
    @StateObject private var persistenceController = EPUBPersistenceController()

    private let checkpointTimer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    init(book: BookRecord, onBackToLibrary: @escaping () -> Void) {
        self.book = book
        self.onBackToLibrary = onBackToLibrary
        _highlightStore = StateObject(wrappedValue: HighlightAppearanceStore(bookID: book.id))
    }

    private var isCompact: Bool {
        sizeClass == .compact
    }

    private var effectiveAppearance: EPUBReaderAppearance {
        var copy = appearance
        if copy.layoutMode == .twoPage && !sizeClass.allowsTwoPage {
            copy.layoutMode = .paginated
        }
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
                        if !isDistractionFree {
                            readerControls(contents: contents)
                            Divider()
                        }

                        HStack(spacing: 0) {
                            if showSidebar && !isDistractionFree {
                                sidebarPanel(contents: contents)
                                    .frame(
                                        minWidth: isCompact ? 200 : MoonReaderMetrics.readerSidebarMinWidth,
                                        idealWidth: isCompact ? 220 : MoonReaderMetrics.readerSidebarIdealWidth,
                                        maxWidth: isCompact ? 250 : MoonReaderMetrics.readerSidebarMaxWidth
                                    )
                                    .background(MoonReaderColors.sidebarSurface)
                                Divider()
                            }

                            ZStack(alignment: .top) {
                                EPUBWebView(
                                    filePath: book.filePath,
                                    resourcePath: chapterHref,
                                    appearance: effectiveAppearance,
                                    restoreTarget: restoreTarget,
                                    bridge: webBridge,
                                    onLocationChanged: { snapshot in
                                        if currentLocation != snapshot {
                                            currentLocation = snapshot
                                        }
                                        persistPosition(chapterHref: chapterHref, snapshot: snapshot)
                                    },
                                    onSelectionChanged: { selected in
                                        guard hasTextSelection != selected else { return }
                                        if let anim = MoonReaderMotion.quickTransition(reduceMotion: reduceMotion) {
                                            withAnimation(anim) { hasTextSelection = selected }
                                        } else {
                                            hasTextSelection = selected
                                        }
                                    },
                                    onPageBoundary: { delta in
                                        moveChapter(by: delta, contents: contents, enterFromEnd: delta < 0)
                                    },
                                    onPinchZoom: { delta in
                                        let nextScale = max(80, min(200, appearance.fontScale + delta * 10))
                                        if nextScale != appearance.fontScale {
                                            appearance.fontScale = nextScale
                                        }
                                    },
                                    onChapterLoaded: {
                                        syncChapterAnnotations()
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

                                if isDistractionFree {
                                    distractionFreeTopRevealOverlay
                                }

                                if hasTextSelection && !isDistractionFree {
                                    selectionAnnotationBar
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
                                    if isDistractionFree {
                                        setDistractionFree(false)
                                    }
                                    typographyInitialTab = 1
                                    showTypographyPopover = true
                                },
                                onStopAndClear: stopReadAloud
                            )
                        }

                        if !isDistractionFree {
                            Divider()
                            readerStatusBar(contents: contents)
                        }
                    }
                    .background(
                        EPUBReaderKeyboardMonitor(
                            isEnabled: true,
                            onStepPage: { delta in
                                stepPageOrChapter(delta: delta, contents: contents)
                            },
                            onToggleDistractionFree: {
                                setDistractionFree(!isDistractionFree)
                            },
                            onEscape: {
                                handleEscapeKey()
                            }
                        )
                    )
                } else if let errorMessage {
                    VStack(spacing: 0) {
                        minimalBackToolbar
                        Divider()
                        MoonReaderErrorState(
                            title: "Could Not Open EPUB",
                            message: errorMessage,
                            systemImage: "book.closed",
                            retryTitle: "Back",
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
                let measured = ReaderSizeClass(width: proxy.size.width)
                sizeClass = measured
                if !didApplyInitialSizeRule {
                    didApplyInitialSizeRule = true
                    if measured == .compact {
                        showSidebar = false
                    }
                }
            }
            .onChange(of: proxy.size.width) { newWidth in
                let nextClass = ReaderSizeClass(width: newWidth)
                if nextClass != sizeClass {
                    sizeClass = nextClass
                }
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
        .onReceive(checkpointTimer) { _ in
            guard contents != nil else { return }
            finishReadingSession()
        }
        .onReceive(NotificationCenter.default.publisher(for: .moonReaderToggleDistractionFreeRequested)) { _ in
            guard contents != nil else { return }
            setDistractionFree(!isDistractionFree)
        }
        .onChange(of: appearance) { newValue in
            guard hasLoadedPreferences else { return }
            persistenceController.schedulePreferenceSave(
                bookID: book.id,
                corePreferences: newValue.toCorePreferences(bookId: book.id),
                extendedPreferences: newValue.toExtendedPreferences()
            )
            if newValue.theme != lastRenderedTheme {
                lastRenderedTheme = newValue.theme
                syncHighlightStyleOnly()
                updateAnnotationColorsOnly()
            }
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
        .sheet(item: $editingAnnotation) { annotation in
            EPUBAnnotationNoteSheet(
                annotation: annotation,
                onSave: { updatedNote, updatedColor in
                    updateAnnotation(annotation, note: updatedNote, color: updatedColor)
                },
                onDelete: {
                    deleteAnnotation(annotation)
                }
            )
        }
        .moonReaderErrorAlert(title: "Reader Error", message: $errorMessage)
    }

    private var distractionFreeTopRevealOverlay: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                Color.clear
                    .frame(height: 52)
                    .contentShape(Rectangle())

                if isHoveringDistractionFreeReveal {
                    HStack(spacing: MoonReaderSpacing.sm) {
                        ReaderBackButton(isCompact: false, action: exitReader)
                        Divider().frame(height: 16)
                        Text(currentChapterTitle)
                            .font(MoonReaderTypography.captionMeta)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(maxWidth: 220)
                        Divider().frame(height: 16)
                        Button("Show Controls") {
                            setDistractionFree(false)
                        }
                        .buttonStyle(.borderless)
                        .font(MoonReaderTypography.captionMeta.weight(.medium))
                        .help("Show toolbar and status bar (⇧⌘F or Esc)")
                    }
                    .padding(.horizontal, MoonReaderSpacing.md)
                    .padding(.vertical, MoonReaderSpacing.xs)
                    .moonReaderFloatingChrome(cornerRadius: MoonReaderMetrics.cornerLarge)
                    .padding(.top, MoonReaderSpacing.md)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .onHover { hovering in
                if let anim = MoonReaderMotion.quickTransition(reduceMotion: reduceMotion) {
                    withAnimation(anim) {
                        isHoveringDistractionFreeReveal = hovering
                    }
                } else {
                    isHoveringDistractionFreeReveal = hovering
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var minimalBackToolbar: some View {
        ReaderToolbarBar {
            ReaderBackButton(isCompact: isCompact, action: exitReader)
        } center: {
            Text(book.title)
                .font(MoonReaderTypography.listTitle)
                .lineLimit(1)
        } trailing: {
            EmptyView()
        }
    }

    private func readerStatusBar(contents: EpubContents) -> some View {
        var details: [String] = []
        if effectiveAppearance.layoutMode.isPaged {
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
                    Image(systemName: tab.symbol)
                        .help(tab.rawValue)
                        .accessibilityLabel(tab.rawValue)
                        .tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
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
            case .annotations:
                annotationsPanel
            case .search:
                searchPanel
            }
        }
    }

    private var selectionAnnotationBar: some View {
        VStack {
            Spacer()
            HStack(spacing: MoonReaderSpacing.sm) {
                ForEach(EPUBHighlightColor.allCases) { color in
                    Button {
                        createAnnotationFromSelection(color: color, openNoteEditor: false)
                    } label: {
                        Circle()
                            .fill(color.swatchColor)
                            .frame(width: 18, height: 18)
                            .overlay(
                                Circle().stroke(Color.primary.opacity(0.22), lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Highlight in \(color.rawValue)")
                    .accessibilityLabel("Highlight selection in \(color.rawValue)")
                }

                Divider().frame(height: 16)

                Button {
                    createAnnotationFromSelection(color: .amber, openNoteEditor: true)
                } label: {
                    Label("Add Note", systemImage: "note.text.badge.plus")
                        .font(MoonReaderTypography.captionMeta.weight(.medium))
                }
                .buttonStyle(.borderless)
                .help("Highlight and attach a note")

                Button {
                    showToolsPopover = true
                } label: {
                    Label("Define", systemImage: "character.book.closed")
                        .font(MoonReaderTypography.captionMeta.weight(.medium))
                }
                .buttonStyle(.borderless)
                .help("Look up in offline dictionary")
            }
            .padding(.horizontal, MoonReaderSpacing.md)
            .padding(.vertical, MoonReaderSpacing.xs)
            .moonReaderFloatingChrome(cornerRadius: MoonReaderMetrics.cornerLarge)
            .padding(.bottom, MoonReaderSpacing.lg)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    private var filteredAnnotations: [EPUBAnnotation] {
        guard let annotationFilterColor else { return annotations }
        return annotations.filter { $0.color == annotationFilterColor }
    }

    private var annotationsPanel: some View {
        VStack(spacing: 0) {
            VStack(spacing: MoonReaderSpacing.xs) {
                HStack {
                    Text("\(annotations.count) \(annotations.count == 1 ? "note" : "notes")")
                        .font(MoonReaderTypography.numericCaption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if hasTextSelection {
                        Button("Highlight Selection") {
                            createAnnotationFromSelection(color: .amber, openNoteEditor: false)
                        }
                        .controlSize(.small)
                    }
                }

                HStack(spacing: MoonReaderSpacing.xs) {
                    Button {
                        annotationFilterColor = nil
                    } label: {
                        Text("All")
                            .font(MoonReaderTypography.badgeMeta)
                            .padding(.horizontal, MoonReaderSpacing.xs)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(
                                    annotationFilterColor == nil
                                        ? MoonReaderColors.selectedFill
                                        : MoonReaderColors.badgeSurface
                                )
                            )
                    }
                    .buttonStyle(.plain)

                    ForEach(EPUBHighlightColor.allCases) { color in
                        Button {
                            annotationFilterColor = (annotationFilterColor == color) ? nil : color
                        } label: {
                            Circle()
                                .fill(color.swatchColor)
                                .frame(width: 14, height: 14)
                                .overlay(
                                    Circle().stroke(
                                        annotationFilterColor == color ? Color.accentColor : Color.clear,
                                        lineWidth: 2
                                    )
                                    .padding(-2)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Filter by \(color.rawValue)")
                        .accessibilityLabel("Filter annotations by \(color.rawValue)")
                    }
                    Spacer()
                }
            }
            .padding(.horizontal, MoonReaderSpacing.md)
            .padding(.vertical, MoonReaderSpacing.sm)
            Divider()

            if annotations.isEmpty {
                MoonReaderEmptyState(
                    title: "No Highlights or Notes",
                    systemImage: "highlighter",
                    message: "Select text in any chapter to highlight passages in four colors or attach notes."
                )
            } else if filteredAnnotations.isEmpty {
                MoonReaderEmptyState(
                    title: "No Matching Notes",
                    systemImage: "line.3.horizontal.decrease.circle",
                    message: "No annotations in the selected highlight color.",
                    actionTitle: "Show All",
                    action: { annotationFilterColor = nil }
                )
            } else {
                List(filteredAnnotations, id: \.id) { item in
                    VStack(alignment: .leading, spacing: MoonReaderSpacing.xxs) {
                        HStack(spacing: MoonReaderSpacing.xs) {
                            Circle()
                                .fill(item.color.swatchColor)
                                .frame(width: 8, height: 8)
                            Text(item.chapterTitle)
                                .font(MoonReaderTypography.badgeMeta)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Text("“\(item.quote)”")
                            .font(MoonReaderTypography.captionMeta)
                            .lineLimit(3)
                        if !item.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(item.note)
                                .font(MoonReaderTypography.captionMeta.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        navigateToChapter(item.chapterHref, target: .annotation(item))
                    }
                    .contextMenu {
                        Button("Jump to Passage") {
                            navigateToChapter(item.chapterHref, target: .annotation(item))
                        }
                        Button("Edit Note…") {
                            editingAnnotation = item
                        }
                        Menu("Highlight Color") {
                            ForEach(EPUBHighlightColor.allCases) { color in
                                Button(color.rawValue) {
                                    updateAnnotation(item, note: item.note, color: color)
                                }
                            }
                        }
                        Divider()
                        Button("Delete Annotation", role: .destructive) {
                            deleteAnnotation(item)
                        }
                    }
                }
                .listStyle(.sidebar)
            }
        }
    }

    private var bookmarksPanel: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(bookmarks.count) \(bookmarks.count == 1 ? "bookmark" : "bookmarks")")
                    .font(MoonReaderTypography.numericCaption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Add Here") {
                    addBookmarkAtCurrentLocation()
                }
                .controlSize(.small)
            }
            .padding(.horizontal, MoonReaderSpacing.md)
            .padding(.vertical, MoonReaderSpacing.sm)
            Divider()

            if bookmarks.isEmpty {
                MoonReaderEmptyState(
                    title: "No Bookmarks Yet",
                    systemImage: "bookmark",
                    message: "Press Add Here or ⌘B to bookmark the current passage."
                )
            } else {
                List(bookmarks, id: \.id) { bookmark in
                    VStack(alignment: .leading, spacing: MoonReaderSpacing.xxs) {
                        Text(bookmark.title)
                            .font(MoonReaderTypography.cardTitle)
                            .lineLimit(1)
                        if !bookmark.quote.isEmpty {
                            Text(bookmark.quote)
                                .font(MoonReaderTypography.captionMeta)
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
                .listStyle(.sidebar)
            }
        }
    }

    private var searchPanel: some View {
        VStack(spacing: MoonReaderSpacing.sm) {
            HStack(spacing: MoonReaderSpacing.xs) {
                TextField("Search book…", text: $searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(performSearch)
                Button("Go") {
                    performSearch()
                }
                .disabled(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearching)
            }
            .padding([.horizontal, .top], MoonReaderSpacing.md)

            if isSearching {
                MoonReaderLoadingState(message: "Searching chapters…")
            } else if searchResults.isEmpty {
                let isEmptyQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                MoonReaderEmptyState(
                    title: isEmptyQuery ? "Search Full Text" : "No Matches",
                    systemImage: "magnifyingglass",
                    message: isEmptyQuery
                        ? "Enter a word or phrase to search across every chapter."
                        : "Try a shorter phrase or different spelling."
                )
            } else {
                HStack {
                    Text("\(searchResults.count) \(searchResults.count == 1 ? "match" : "matches")")
                        .font(MoonReaderTypography.numericCaption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, MoonReaderSpacing.md)

                List(Array(searchResults.enumerated()), id: \.offset) { _, match in
                    VStack(alignment: .leading, spacing: MoonReaderSpacing.xxs) {
                        Text(match.chapterTitle)
                            .font(MoonReaderTypography.sectionHeader)
                            .foregroundStyle(.secondary)
                        Text(match.snippet)
                            .font(MoonReaderTypography.captionMeta)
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
                .listStyle(.sidebar)
            }
        }
    }

    @ViewBuilder
    private func readerControls(contents: EpubContents) -> some View {
        ReaderToolbarBar {
            ReaderBackButton(isCompact: isCompact, action: exitReader)

            ToolbarIconButton(
                title: "Toggle Sidebar",
                systemImage: "sidebar.left",
                isActive: showSidebar,
                helpText: "Show or hide contents, bookmarks, and search"
            ) {
                if let anim = MoonReaderMotion.layoutTransition(reduceMotion: reduceMotion) {
                    withAnimation(anim) { showSidebar.toggle() }
                } else {
                    showSidebar.toggle()
                }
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

            ToolbarIconButton(
                title: "Next",
                systemImage: "chevron.right",
                isDisabled: currentChapterIndex >= contents.readingOrder.count - 1
                    && (!effectiveAppearance.layoutMode.isPaged || currentLocation.pageIndex >= max(0, currentLocation.pageCount - 1)),
                helpText: "Next page or chapter (→)"
            ) {
                stepPageOrChapter(delta: 1, contents: contents)
            }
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
                helpText: "Themes, font, text size, spacing, brightness, and highlight settings"
            ) {
                typographyInitialTab = 0
                showTypographyPopover.toggle()
            }
            .popover(isPresented: $showTypographyPopover, arrowEdge: .bottom) {
                typographyPopover
            }

            Menu {
                Button("Distraction-Free Reading") {
                    setDistractionFree(!isDistractionFree)
                }

                Divider()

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

                Button("Reset Text Size (⌘0)") {
                    appearance.fontScale = 100
                }
                .keyboardShortcut("0", modifiers: [.command])
                .disabled(appearance.fontScale == 100)

                Divider()

                Toggle("Restore Publisher Formatting", isOn: $appearance.usePublisherFormatting)

                Button("Table of Contents") {
                    sidebarTab = .contents
                    showSidebar = true
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(MoonReaderTypography.toolbarControl)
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

    private func setDistractionFree(_ enabled: Bool) {
        isHoveringDistractionFreeReveal = false
        if let anim = MoonReaderMotion.layoutTransition(reduceMotion: reduceMotion) {
            withAnimation(anim) {
                isDistractionFree = enabled
            }
        } else {
            isDistractionFree = enabled
        }
    }

    private func handleEscapeKey() {
        if showTypographyPopover {
            showTypographyPopover = false
            return
        }
        if showToolsPopover {
            showToolsPopover = false
            return
        }
        if isDistractionFree {
            setDistractionFree(false)
            return
        }
        exitReader()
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
        let extended = BookExtendedPreferencesStore.shared.load(bookID: bookID)
        let savedAnnotations = EPUBAnnotationsStore.shared.load(bookID: bookID)

        if let prefs = try? getBookPreferences(bookId: bookID) {
            appearance = EPUBReaderAppearance(corePreferences: prefs, extendedPreferences: extended)
        } else {
            var base = EPUBReaderAppearance(
                defaultThemeRaw: defaultThemeRaw,
                defaultLayoutRaw: defaultLayoutRaw,
                defaultFontScale: defaultFontScale
            )
            base.applyExtendedPreferences(extended)
            appearance = base
        }
        lastRenderedTheme = appearance.theme
        annotations = savedAnnotations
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
                    errorMessage = MoonReaderErrorFormatter.message(for: error)
                }
            }
        }
    }

    private func persistPosition(chapterHref: String, snapshot: EPUBLocationSnapshot) {
        let spineIdx = UInt32(max(0, contents?.readingOrder.firstIndex(where: { $0.href == chapterHref }) ?? 0))
        persistenceController.schedulePositionSave(
            bookID: book.id,
            spineIndex: spineIdx,
            chapterHref: chapterHref,
            snapshot: snapshot
        )
    }

    private func finishReadingSession() {
        if let href = selectedHref {
            persistPosition(chapterHref: href, snapshot: currentLocation)
        }
        persistenceController.flushAll()
        let ended = Date()
        let startTs = Int64(sessionStartedAt.timeIntervalSince1970)
        let endTs = Int64(ended.timeIntervalSince1970)
        let bookID = book.id
        let progress = overallProgressFraction
        if endTs >= startTs {
            sessionStartedAt = ended
            DispatchQueue.global(qos: .utility).async {
                try? recordReadingSession(
                    bookId: bookID,
                    startedAt: startTs,
                    endedAt: endTs,
                    progressFraction: progress
                )
            }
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
            errorMessage = MoonReaderErrorFormatter.message(for: error)
        }
    }

    private func deleteBookmark(_ bookmark: ReaderBookmark) {
        do {
            try deleteReaderBookmark(bookmarkId: bookmark.id)
            bookmarks.removeAll { $0.id == bookmark.id }
        } catch {
            errorMessage = MoonReaderErrorFormatter.message(for: error)
        }
    }

    private func createAnnotationFromSelection(color: EPUBHighlightColor, openNoteEditor: Bool) {
        guard let webView = webBridge.webView, let chapterHref = selectedHref else { return }
        let chapterTitle = currentChapterTitle
        let spineIdx = UInt32(max(0, currentChapterIndex))
        let bookID = book.id

        webView.evaluateJavaScript(EPUBAnnotationScripts.extractSelectionScript, in: nil, in: .defaultClient) { result in
            guard case .success(let value) = result,
                  let dict = value as? [String: Any],
                  let quote = dict["quote"] as? String,
                  !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                return
            }

            let prefix = (dict["prefixContext"] as? String) ?? ""
            let suffix = (dict["suffixContext"] as? String) ?? ""
            let anchor = (dict["anchor"] as? String) ?? currentLocation.anchor
            let fraction = (dict["scrollFraction"] as? Double) ?? currentLocation.scrollFraction
            let now = Int64(Date().timeIntervalSince1970)
            let created = EPUBAnnotation(
                id: UUID().uuidString,
                bookId: bookID,
                chapterHref: chapterHref,
                chapterTitle: chapterTitle,
                spineIndex: spineIdx,
                quote: quote,
                prefixContext: prefix,
                suffixContext: suffix,
                anchor: anchor,
                scrollFraction: fraction,
                color: color,
                note: "",
                createdAt: now,
                updatedAt: now
            )

            DispatchQueue.main.async {
                annotations.insert(created, at: 0)
                do {
                    try EPUBAnnotationsStore.shared.save(annotations, bookID: bookID)
                    syncChapterAnnotations()
                    webView.evaluateJavaScript("window.getSelection()?.removeAllRanges();", in: nil, in: .defaultClient) { _ in }
                    hasTextSelection = false
                    if openNoteEditor {
                        editingAnnotation = created
                    } else {
                        sidebarTab = .annotations
                        showSidebar = true
                    }
                } catch {
                    errorMessage = MoonReaderErrorFormatter.message(for: error)
                }
            }
        }
    }

    private func updateAnnotation(_ annotation: EPUBAnnotation, note: String, color: EPUBHighlightColor) {
        guard let idx = annotations.firstIndex(where: { $0.id == annotation.id }) else { return }
        annotations[idx].note = note
        annotations[idx].color = color
        annotations[idx].updatedAt = Int64(Date().timeIntervalSince1970)
        do {
            try EPUBAnnotationsStore.shared.save(annotations, bookID: book.id)
            syncChapterAnnotations()
        } catch {
            errorMessage = MoonReaderErrorFormatter.message(for: error)
        }
    }

    private func deleteAnnotation(_ annotation: EPUBAnnotation) {
        annotations.removeAll { $0.id == annotation.id }
        do {
            try EPUBAnnotationsStore.shared.save(annotations, bookID: book.id)
            syncChapterAnnotations()
        } catch {
            errorMessage = MoonReaderErrorFormatter.message(for: error)
        }
    }

    private func syncChapterAnnotations() {
        guard let webView = webBridge.webView, let href = selectedHref else { return }
        let chapterItems = annotations.filter { $0.chapterHref == href }
        let script = EPUBAnnotationScripts.renderHighlightsScript(
            annotations: chapterItems,
            theme: appearance.theme
        )
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in }
    }

    private func updateAnnotationColorsOnly() {
        guard let webView = webBridge.webView, let href = selectedHref else { return }
        let chapterItems = annotations.filter { $0.chapterHref == href }
        guard !chapterItems.isEmpty else { return }
        let script = EPUBAnnotationScripts.updateHighlightColorsScript(
            annotations: chapterItems,
            theme: appearance.theme
        )
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in }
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
                    self.errorMessage = MoonReaderErrorFormatter.message(for: error)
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

private struct EPUBAnnotationNoteSheet: View {
    let annotation: EPUBAnnotation
    let onSave: (String, EPUBHighlightColor) -> Void
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var noteText: String
    @State private var selectedColor: EPUBHighlightColor

    init(
        annotation: EPUBAnnotation,
        onSave: @escaping (String, EPUBHighlightColor) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.annotation = annotation
        self.onSave = onSave
        self.onDelete = onDelete
        _noteText = State(initialValue: annotation.note)
        _selectedColor = State(initialValue: annotation.color)
    }

    var body: some View {
        MoonReaderSheetContainer(
            title: "Passage Note",
            subtitle: annotation.chapterTitle,
            minWidth: 440,
            minHeight: 340
        ) {
            VStack(alignment: .leading, spacing: MoonReaderSpacing.md) {
                Text("“\(annotation.quote)”")
                    .font(MoonReaderTypography.captionMeta)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .padding(MoonReaderSpacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerSmall)
                            .fill(MoonReaderColors.subtleFill)
                    )

                HStack(spacing: MoonReaderSpacing.sm) {
                    Text("Highlight")
                        .font(MoonReaderTypography.captionMeta)
                        .foregroundStyle(.secondary)
                    ForEach(EPUBHighlightColor.allCases) { color in
                        Button {
                            selectedColor = color
                        } label: {
                            Circle()
                                .fill(color.swatchColor)
                                .frame(width: 18, height: 18)
                                .overlay(
                                    Circle().stroke(
                                        selectedColor == color ? Color.accentColor : Color.clear,
                                        lineWidth: 2
                                    )
                                    .padding(-2)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(color.rawValue)
                    }
                }

                TextEditor(text: $noteText)
                    .font(.body)
                    .padding(MoonReaderSpacing.xs)
                    .overlay(
                        RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerSmall)
                            .stroke(MoonReaderColors.hairlineBorder, lineWidth: 0.75)
                    )
            }
            .padding(MoonReaderSpacing.lg)
        } footer: {
            Button("Delete", role: .destructive) {
                onDelete()
                dismiss()
            }
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Save") {
                onSave(noteText.trimmingCharacters(in: .whitespacesAndNewlines), selectedColor)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }
}

/// Scoped local keyboard monitor preventing reader shortcuts from colliding with
/// active search inputs, text fields, or modal sheets.
private struct EPUBReaderKeyboardMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let onStepPage: (Int) -> Void
    let onToggleDistractionFree: () -> Void
    let onEscape: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isEnabled: isEnabled,
            onStepPage: onStepPage,
            onToggleDistractionFree: onToggleDistractionFree,
            onEscape: onEscape
        )
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onStepPage = onStepPage
        context.coordinator.onToggleDistractionFree = onToggleDistractionFree
        context.coordinator.onEscape = onEscape
        context.coordinator.hostView = nsView
    }

    final class Coordinator {
        var isEnabled: Bool
        var onStepPage: (Int) -> Void
        var onToggleDistractionFree: () -> Void
        var onEscape: () -> Void
        weak var hostView: NSView?
        private var monitor: Any?

        init(
            isEnabled: Bool,
            onStepPage: @escaping (Int) -> Void,
            onToggleDistractionFree: @escaping () -> Void,
            onEscape: @escaping () -> Void
        ) {
            self.isEnabled = isEnabled
            self.onStepPage = onStepPage
            self.onToggleDistractionFree = onToggleDistractionFree
            self.onEscape = onEscape
        }

        func attach(to view: NSView) {
            hostView = view
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.shouldHandle(event: event) else { return event }
                let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])

                // ⇧⌘F toggles distraction-free reading even if WebView is focused.
                if mods == [.command, .shift],
                   event.charactersIgnoringModifiers?.lowercased() == "f" {
                    self.onToggleDistractionFree()
                    return nil
                }

                // Never hijack navigation keys while typing in search or text inputs.
                if self.isEditingTextInput() {
                    return event
                }

                if mods.isEmpty {
                    switch event.keyCode {
                    case 53: // Escape
                        self.onEscape()
                        return nil
                    case 123, 116: // Left arrow, Page Up
                        self.onStepPage(-1)
                        return nil
                    case 124, 121: // Right arrow, Page Down
                        self.onStepPage(1)
                        return nil
                    case 49: // Space
                        self.onStepPage(1)
                        return nil
                    default:
                        break
                    }
                } else if mods == [.shift], event.keyCode == 49 { // Shift+Space
                    self.onStepPage(-1)
                    return nil
                }

                return event
            }
        }

        private func shouldHandle(event: NSEvent) -> Bool {
            guard isEnabled,
                  let window = hostView?.window,
                  window.isKeyWindow,
                  window.attachedSheet == nil,
                  event.window === window
            else { return false }
            return true
        }

        private func isEditingTextInput() -> Bool {
            guard let responder = hostView?.window?.firstResponder else { return false }
            if responder is NSText || responder is NSTextView {
                return true
            }
            if let view = responder as? NSView {
                var cursor: NSView? = view
                while let current = cursor {
                    if current is NSSearchField || current is NSTextField {
                        return true
                    }
                    cursor = current.superview
                }
            }
            return false
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }
}

private final class ReaderWKWebView: WKWebView {
    var isPagedMode = false
    var onSwipePageTurn: ((Int) -> Void)?
    var onPinchZoom: ((Int) -> Void)?
    private var lastSwipeAt = Date.distantPast
    private var accumulatedDeltaX: CGFloat = 0
    private var accumulatedMagnification: CGFloat = 0
    private var lastPinchStepAt = Date.distantPast

    override func magnify(with event: NSEvent) {
        if event.phase == .ended || event.phase == .cancelled {
            accumulatedMagnification = 0
            return
        }
        accumulatedMagnification += event.magnification
        let now = Date()
        if abs(accumulatedMagnification) >= 0.08 && now.timeIntervalSince(lastPinchStepAt) >= 0.14 {
            let step = accumulatedMagnification > 0 ? 1 : -1
            accumulatedMagnification = 0
            lastPinchStepAt = now
            onPinchZoom?(step)
        }
    }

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
}

private struct EPUBWebView: NSViewRepresentable {
    let filePath: String
    let resourcePath: String
    let appearance: EPUBReaderAppearance
    let restoreTarget: EPUBLocationRestoreTarget?
    let bridge: WebViewControllerBridge
    let onLocationChanged: (EPUBLocationSnapshot) -> Void
    let onSelectionChanged: (Bool) -> Void
    let onPageBoundary: (Int) -> Void
    let onPinchZoom: (Int) -> Void
    var onChapterLoaded: (() -> Void)? = nil

    func makeCoordinator() -> NavigationCoordinator {
        NavigationCoordinator(
            appearance: appearance,
            restoreTarget: restoreTarget,
            onLocationChanged: onLocationChanged,
            onSelectionChanged: onSelectionChanged,
            onPageBoundary: onPageBoundary,
            onChapterLoaded: onChapterLoaded
        )
    }

    func makeNSView(context: Context) -> ReaderWKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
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
        configuration.userContentController.add(
            WeakScriptMessageHandler(delegate: context.coordinator),
            contentWorld: .defaultClient,
            name: "moonreaderSelection"
        )

        configuration.setURLSchemeHandler(
            EPUBResourceSchemeHandler(filePath: filePath),
            forURLScheme: "moonreader-epub"
        )

        let webView = ReaderWKWebView(frame: .zero, configuration: configuration)
        webView.allowsMagnification = false
        webView.navigationDelegate = context.coordinator
        webView.underPageBackgroundColor = appearance.theme.nsBackgroundColor
        webView.isPagedMode = appearance.layoutMode.isPaged
        webView.onSwipePageTurn = { [weak webView, weak coordinator = context.coordinator] delta in
            guard let webView, let coordinator else { return }
            coordinator.turnPage(delta: delta, in: webView)
        }
        webView.onPinchZoom = onPinchZoom
        bridge.webView = webView
        return webView
    }

    func updateNSView(_ webView: ReaderWKWebView, context: Context) {
        let cssAppearanceChanged = context.coordinator.appearance.affectsWebKitCSS(comparedTo: appearance)
        let themeChanged = context.coordinator.appearance.theme != appearance.theme
        let targetChanged = context.coordinator.restoreTarget?.id != restoreTarget?.id
        context.coordinator.appearance = appearance
        context.coordinator.restoreTarget = restoreTarget
        context.coordinator.onLocationChanged = onLocationChanged
        context.coordinator.onSelectionChanged = onSelectionChanged
        context.coordinator.onPageBoundary = onPageBoundary
        context.coordinator.onChapterLoaded = onChapterLoaded
        webView.isPagedMode = appearance.layoutMode.isPaged
        webView.onPinchZoom = onPinchZoom
        if themeChanged {
            webView.underPageBackgroundColor = appearance.theme.nsBackgroundColor
        }
        bridge.webView = webView

        if let url = Self.resourceURL(resourcePath), webView.url != url {
            webView.load(URLRequest(url: url))
        } else {
            if cssAppearanceChanged {
                context.coordinator.applyAppearance(to: webView)
            }
            if targetChanged, let target = restoreTarget {
                context.coordinator.applyRestoreTarget(target, to: webView)
            }
        }
    }

    static func dismantleNSView(_ webView: ReaderWKWebView, coordinator: NavigationCoordinator) {
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.onSwipePageTurn = nil
        webView.onPinchZoom = nil
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        controller.removeScriptMessageHandler(forName: "moonreaderPosition", contentWorld: .defaultClient)
        controller.removeScriptMessageHandler(forName: "moonreaderSelection", contentWorld: .defaultClient)
        webView.loadHTMLString("", baseURL: nil)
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
            const blocks = document.body ? document.body.querySelectorAll('p, h1, h2, h3, h4, h5, h6, li, blockquote') : [];
            const vw = window.innerWidth;
            const vh = window.innerHeight;
            for (const el of blocks) {
                const rect = el.getBoundingClientRect();
                if (rect.right <= 0 || rect.left >= vw || rect.bottom <= 10 || rect.top >= vh) continue;
                const text = (el.textContent || '').trim();
                if (text.length > 0) {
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
            const quote = el ? (el.textContent || '').trim().slice(0, 120) : '';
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
        let selTimer = null;
        document.addEventListener('selectionchange', () => {
            clearTimeout(selTimer);
            selTimer = setTimeout(() => {
                const sel = window.getSelection ? window.getSelection() : null;
                const hasText = Boolean(sel && !sel.isCollapsed && (sel.toString() || '').trim().length > 0);
                window.webkit.messageHandlers.moonreaderSelection.postMessage({ hasSelection: hasText });
            }, 90);
        });
    })();
    """

    final class NavigationCoordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var appearance: EPUBReaderAppearance
        var restoreTarget: EPUBLocationRestoreTarget?
        var onLocationChanged: (EPUBLocationSnapshot) -> Void
        var onSelectionChanged: (Bool) -> Void
        var onPageBoundary: (Int) -> Void
        var onChapterLoaded: (() -> Void)?
        private var lastAppliedTargetID: UUID?

        init(
            appearance: EPUBReaderAppearance,
            restoreTarget: EPUBLocationRestoreTarget?,
            onLocationChanged: @escaping (EPUBLocationSnapshot) -> Void,
            onSelectionChanged: @escaping (Bool) -> Void,
            onPageBoundary: @escaping (Int) -> Void,
            onChapterLoaded: (() -> Void)?
        ) {
            self.appearance = appearance
            self.restoreTarget = restoreTarget
            self.onLocationChanged = onLocationChanged
            self.onSelectionChanged = onSelectionChanged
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
            let annotationLit = EPUBReaderAppearance.javascriptStringLiteral(target.annotationID ?? "")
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

                const annotationId = \(annotationLit);
                if (annotationId) {
                    const safeId = annotationId.replace(/["\\\\]/g, '');
                    const mark = document.querySelector('mark[data-moonreader-annotation="' + safeId + '"]');
                    if (mark) {
                        mark.scrollIntoView({ block: 'center', inline: 'start' });
                        if (window.__moonreaderReportState) window.__moonreaderReportState();
                        return;
                    }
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
                    const blocks = document.body.querySelectorAll('p, h1, h2, h3, h4, h5, h6, li, blockquote');
                    for (const el of blocks) {
                        if ((el.textContent || '').toLowerCase().includes(snippet)) {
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
            onChapterLoaded?()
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
            if message.name == "moonreaderSelection",
               let body = message.body as? [String: Any],
               let hasSelection = body["hasSelection"] as? Bool {
                onSelectionChanged(hasSelection)
                return
            }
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
