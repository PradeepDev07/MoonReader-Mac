import AppKit
import MoonReaderCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

enum PDFReaderDisplayLayout: String, CaseIterable, Identifiable {
    case singleContinuous = "Scroll"
    case singlePage = "Single Page"
    case twoUp = "Two-Page"
    case twoUpContinuous = "Two-Page Scroll"

    var id: String { rawValue }

    var pdfDisplayMode: PDFDisplayMode {
        switch self {
        case .singleContinuous: return .singlePageContinuous
        case .singlePage: return .singlePage
        case .twoUp: return .twoUp
        case .twoUpContinuous: return .twoUpContinuous
        }
    }
}

private enum PDFSidebarTab: String, CaseIterable, Identifiable {
    case thumbnails = "Pages"
    case outline = "Outline"
    case search = "Search"
    case annotations = "Notes"

    var id: String { rawValue }
}

private struct PDFOutlineRow: Identifiable {
    let id = UUID()
    let label: String
    let pageIndex: Int
    let level: Int
    let outline: PDFOutline
}

private struct PDFSearchHit: Identifiable {
    let id = UUID()
    let pageIndex: Int
    let snippet: String
    let selection: PDFSelection
}

private final class PDFViewBridge: ObservableObject {
    weak var pdfView: PDFView?
    var overlayAnnotationsByID: [String: [PDFAnnotation]] = [:]
}

struct PDFReaderScreen: View {
    let book: BookRecord
    let onBackToLibrary: () -> Void

    @State private var document: PDFDocument?
    @State private var errorMessage: String?
    @State private var currentPageIndex = 0
    @State private var pageCount = 1
    @State private var displayLayout: PDFReaderDisplayLayout = .singleContinuous
    @State private var showSidebar = true
    @State private var didApplyInitialSizeRule = false
    @State private var sidebarTab: PDFSidebarTab = .thumbnails
    @State private var outlineRows: [PDFOutlineRow] = []

    @State private var searchQuery = ""
    @State private var searchHits: [PDFSearchHit] = []
    @State private var isSearching = false

    @State private var annotations: [PdfAnnotationRecord] = []
    @State private var isInkMode = false
    @State private var selectedColorHex = "#FFE066"
    @State private var editingAnnotation: PdfAnnotationRecord?
    @State private var editingNoteText = ""
    @State private var isNoteSheetPresented = false
    @State private var showToolsPopover = false
    @State private var showHighlightSettings = false

    @State private var sessionStartedAt = Date()
    @State private var viewportWidth: CGFloat = 1140
    @State private var speechPageIndex = 0

    @StateObject private var bridge = PDFViewBridge()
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

    private let paletteColors: [(name: String, hex: String)] = [
        ("Yellow", "#FFE066"),
        ("Blue", "#7CC4FF"),
        ("Green", "#8CE99A"),
        ("Pink", "#FFA8A8"),
    ]

    var body: some View {
        GeometryReader { proxy in
            Group {
                if let document {
                    readerWorkspace(document: document)
                } else if let errorMessage {
                    errorWorkspace(message: errorMessage)
                } else {
                    MoonReaderLoadingState(message: "Opening PDF…")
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
        .sheet(isPresented: $isNoteSheetPresented) {
            noteEditorSheet
        }
        .onAppear {
            sessionStartedAt = Date()
            speech.onChapterCompleted = {
                advancePdfSpeechPage()
            }
            loadDocument()
        }
        .onDisappear {
            stopPdfReadAloud()
            finishReadingSession()
        }
        .onChange(of: speech.activeHighlight) { newHighlight in
            if let newHighlight {
                highlightPdfSpeechRange(newHighlight)
            } else if highlightStore.activeAppearance.clearHighlightOnStop {
                bridge.pdfView?.highlightedSelections = nil
            }
        }
        .onChange(of: highlightStore.globalAppearance) { _ in
            if let current = speech.activeHighlight {
                highlightPdfSpeechRange(current)
            }
        }
        .onChange(of: highlightStore.bookOverride) { _ in
            if let current = speech.activeHighlight {
                highlightPdfSpeechRange(current)
            }
        }
    }

    @ViewBuilder
    private func readerWorkspace(document: PDFDocument) -> some View {
        VStack(spacing: 0) {
            toolbarControls(document: document)
            Divider()
            HStack(spacing: 0) {
                if showSidebar {
                    sidebar(document: document)
                        .frame(
                            minWidth: isCompact ? 190 : MoonReaderMetrics.readerSidebarMinWidth,
                            idealWidth: isCompact ? 210 : MoonReaderMetrics.readerSidebarIdealWidth,
                            maxWidth: isCompact ? 240 : MoonReaderMetrics.readerSidebarMaxWidth
                        )
                        .background(MoonReaderColors.sidebarSurface)
                    Divider()
                }
                PDFKitContainerView(
                    document: document,
                    displayLayout: displayLayout,
                    isInkMode: isInkMode,
                    inkColorHex: selectedColorHex,
                    bridge: bridge,
                    onPageChanged: { pageIdx in
                        currentPageIndex = pageIdx
                        persistReadingPosition(pageIndex: pageIdx)
                    },
                    onInkStrokeFinished: { pageIdx, bounds, stroke in
                        saveInkAnnotation(pageIndex: pageIdx, bounds: bounds, stroke: stroke)
                    }
                )
            }

            if speech.isSpeaking {
                AudioPlaybackBar(
                    speech: speech,
                    chapterTitle: "Page \(speechPageIndex + 1) of \(max(1, pageCount))",
                    isCompact: isCompact,
                    activeHighlightHex: highlightStore.activeAppearance.highlightHex,
                    onOpenHighlightSettings: { showHighlightSettings = true },
                    onStopAndClear: stopPdfReadAloud
                )
                .popover(isPresented: $showHighlightSettings, arrowEdge: .top) {
                    ScrollView {
                        HighlightAppearanceEditor(store: highlightStore, theme: .dark)
                            .padding(MoonReaderSpacing.lg)
                    }
                    .frame(maxHeight: 460)
                    .frame(width: 332)
                }
            }

            Divider()
            statusBar
        }
    }

    @ViewBuilder
    private func errorWorkspace(message: String) -> some View {
        VStack(spacing: 0) {
            ReaderToolbarBar {
                ToolbarPillButton("Library", systemImage: "chevron.left", helpText: "Back to Library (Esc)") {
                    exitReader()
                }
                .keyboardShortcut(.escape, modifiers: [])
            } center: {
                Text(book.title).font(.headline).lineLimit(1)
            } trailing: {
                EmptyView()
            }
            Divider()
            MoonReaderErrorState(
                title: "Could Not Open PDF",
                message: message,
                systemImage: "doc.richtext",
                retryTitle: "Back to Library",
                retryAction: exitReader
            )
        }
    }

    @ViewBuilder
    private func toolbarControls(document: PDFDocument) -> some View {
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
                ToolbarPillButton("Library", systemImage: "chevron.left", helpText: "Back to Library (Esc)") {
                    exitReader()
                }
                .keyboardShortcut(.escape, modifiers: [])
            }

            ToolbarIconButton(
                title: "Toggle Sidebar",
                systemImage: "sidebar.left",
                isActive: showSidebar,
                helpText: "Show or hide pages, outline, search, and notes"
            ) {
                showSidebar.toggle()
            }

            Divider()
                .frame(height: 16)
                .padding(.horizontal, MoonReaderSpacing.xxs)

            ToolbarIconButton(
                title: "Previous Page",
                systemImage: "chevron.left",
                isDisabled: currentPageIndex <= 0,
                helpText: "Previous page (←)"
            ) {
                bridge.pdfView?.goToPreviousPage(nil)
            }
            .keyboardShortcut(.leftArrow, modifiers: [])

            Text("\(currentPageIndex + 1) / \(max(1, pageCount))")
                .font(MoonReaderTypography.numericCaption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, MoonReaderSpacing.xxs)
                .fixedSize()

            ToolbarIconButton(
                title: "Next Page",
                systemImage: "chevron.right",
                isDisabled: currentPageIndex >= pageCount - 1,
                helpText: "Next page (→)"
            ) {
                bridge.pdfView?.goToNextPage(nil)
            }
            .keyboardShortcut(.rightArrow, modifiers: [])
        } center: {
            ToolbarIconButton(
                title: "Highlight",
                systemImage: "highlighter",
                helpText: "Highlight selected text"
            ) {
                annotateCurrentSelection(kind: .highlight)
            }

            ToolbarIconButton(
                title: "Underline",
                systemImage: "underline",
                helpText: "Underline selected text"
            ) {
                annotateCurrentSelection(kind: .underline)
            }

            ToolbarIconButton(
                title: "Add Note",
                systemImage: "note.text.badge.plus",
                helpText: "Add note to selection or current page"
            ) {
                annotateCurrentSelection(kind: .note)
            }

            ToolbarIconButton(
                title: "Draw Ink",
                systemImage: "pencil.tip",
                isActive: isInkMode,
                helpText: "Toggle freehand ink markup"
            ) {
                isInkMode.toggle()
            }

            Menu {
                ForEach(paletteColors, id: \.hex) { entry in
                    Button {
                        selectedColorHex = entry.hex
                    } label: {
                        HStack {
                            Text(entry.name)
                            if selectedColorHex == entry.hex {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Circle()
                    .fill(Color(nsColor: NSColor(moonHex: selectedColorHex)))
                    .frame(width: 14, height: 14)
                    .overlay(Circle().stroke(MoonReaderColors.hairlineBorder, lineWidth: 1))
                    .frame(minWidth: MoonReaderMetrics.controlMinHitSize, minHeight: MoonReaderMetrics.controlMinHitSize)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Annotation ink & highlight color")
            .accessibilityLabel("Annotation color")
        } trailing: {
            ToolbarIconButton(
                title: "Search PDF",
                systemImage: "magnifyingglass",
                isActive: showSidebar && sidebarTab == .search,
                helpText: "Search PDF text (⌘F)"
            ) {
                sidebarTab = .search
                showSidebar = true
            }
            .keyboardShortcut("f", modifiers: [.command])

            ToolbarIconButton(
                title: "Zoom Out",
                systemImage: "minus.magnifyingglass",
                helpText: "Zoom out (⌘-)"
            ) {
                bridge.pdfView?.zoomOut(nil)
            }
            .keyboardShortcut("-", modifiers: [.command])

            ToolbarIconButton(
                title: "Zoom to Fit",
                systemImage: "arrow.up.left.and.arrow.down.right",
                helpText: "Fit page to window"
            ) {
                bridge.pdfView?.autoScales = true
            }

            ToolbarIconButton(
                title: "Zoom In",
                systemImage: "plus.magnifyingglass",
                helpText: "Zoom in (⌘=)"
            ) {
                bridge.pdfView?.zoomIn(nil)
            }
            .keyboardShortcut("=", modifiers: [.command])

            ToolbarIconButton(
                title: speech.isSpeaking ? (speech.isPaused ? "Resume Read Aloud" : "Pause Read Aloud") : "Read Aloud",
                systemImage: speech.isSpeaking ? "speaker.wave.2.fill" : "speaker.wave.2",
                isActive: speech.isSpeaking,
                helpText: "Synchronized PDF Read Aloud"
            ) {
                if speech.isSpeaking {
                    speech.togglePause()
                } else {
                    startPdfReadAloud(atPage: currentPageIndex)
                }
            }

            ToolbarIconButton(
                title: "Reading Tools",
                systemImage: "character.book.closed",
                isActive: showToolsPopover,
                helpText: "Offline dictionary and translation"
            ) {
                showToolsPopover.toggle()
            }
            .popover(isPresented: $showToolsPopover, arrowEdge: .bottom) {
                ReadingToolsPopover(
                    fetchVisibleText: { completion in
                        completion(bridge.pdfView?.currentPage?.string ?? "")
                    },
                    fetchSelection: { completion in
                        completion(bridge.pdfView?.currentSelection?.string ?? "")
                    },
                    onStartSynchronizedReadAloud: {
                        showToolsPopover = false
                        startPdfReadAloud(atPage: currentPageIndex)
                    }
                )
            }

            Menu {
                Picker("Display Mode", selection: $displayLayout) {
                    ForEach(PDFReaderDisplayLayout.allCases) { layout in
                        Text(layout.rawValue).tag(layout)
                    }
                }
                Divider()
                Menu("Export Annotations") {
                    Button("Markdown (.md)…") {
                        exportAnnotations(format: .markdown)
                    }
                    Button("JSON (.json)…") {
                        exportAnnotations(format: .json)
                    }
                    Button("Annotated PDF Copy…") {
                        exportAnnotatedPdfCopy(document: document)
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 13, weight: .medium))
                    .frame(minWidth: MoonReaderMetrics.controlMinHitSize, minHeight: MoonReaderMetrics.controlMinHitSize)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Display layout and export options")
            .accessibilityLabel("More PDF options")
        }
    }

    @ViewBuilder
    private func sidebar(document: PDFDocument) -> some View {
        VStack(spacing: 0) {
            Picker("Sidebar", selection: $sidebarTab) {
                ForEach(PDFSidebarTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(8)
            Divider()

            switch sidebarTab {
            case .thumbnails:
                PDFThumbnailRepresentable(pdfViewProvider: { bridge.pdfView })
            case .outline:
                if outlineRows.isEmpty {
                    Text("This PDF has no outline.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(outlineRows) { row in
                        Button {
                            if let dest = row.outline.destination {
                                bridge.pdfView?.go(to: dest)
                            } else if let page = document.page(at: row.pageIndex) {
                                bridge.pdfView?.go(to: page)
                            }
                        } label: {
                            Text(row.label)
                                .padding(.leading, CGFloat(row.level * 12))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            case .search:
                searchSidebar(document: document)
            case .annotations:
                annotationsSidebar(document: document)
            }
        }
    }

    private func searchSidebar(document: PDFDocument) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                TextField("Search PDF…", text: $searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { performSearch(in: document) }
                Button("Go") {
                    performSearch(in: document)
                }
                .disabled(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearching)
            }
            .padding([.horizontal, .top], 8)

            if isSearching {
                ProgressView("Searching…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if searchHits.isEmpty {
                Text(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                     ? "Search across all PDF pages."
                     : "No matches found.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(searchHits) { hit in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Page \(hit.pageIndex + 1)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(hit.snippet)
                            .font(.caption)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        bridge.pdfView?.setCurrentSelection(hit.selection, animate: true)
                        bridge.pdfView?.scrollSelectionToVisible(nil)
                    }
                }
            }
        }
    }

    private func annotationsSidebar(document: PDFDocument) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("\(annotations.count) annotations")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Menu("Export") {
                    Button("Markdown (.md)…") {
                        exportAnnotations(format: .markdown)
                    }
                    Button("JSON (.json)…") {
                        exportAnnotations(format: .json)
                    }
                    Button("Annotated PDF Copy…") {
                        exportAnnotatedPdfCopy(document: document)
                    }
                }
                .controlSize(.small)
            }
            .padding(8)
            Divider()

            if annotations.isEmpty {
                Text("Select text to Highlight, Underline, or add a Note, or toggle Draw for ink markup.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(annotations, id: \.id) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Circle()
                                .fill(Color(nsColor: NSColor(moonHex: item.colorHex)))
                                .frame(width: 8, height: 8)
                            Text("Page \(item.pageIndex + 1) · \(item.kind.displayName)")
                                .font(.caption.weight(.semibold))
                        }
                        if !item.contents.isEmpty {
                            Text(item.contents)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        } else if !item.inkStrokes.isEmpty {
                            Text("\(item.inkStrokes.count) ink stroke(s)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let page = document.page(at: Int(item.pageIndex)) {
                            bridge.pdfView?.go(to: page)
                        }
                    }
                    .contextMenu {
                        Button("Edit Note…") {
                            editingAnnotation = item
                            editingNoteText = item.contents
                            isNoteSheetPresented = true
                        }
                        Button("Delete", role: .destructive) {
                            deleteAnnotation(item, in: document)
                        }
                    }
                }
            }
        }
    }

    private var noteEditorSheet: some View {
        MoonReaderSheetContainer(
            title: "Annotation Note",
            minWidth: 380,
            minHeight: 240
        ) {
            TextEditor(text: $editingNoteText)
                .font(.body)
                .padding(MoonReaderSpacing.sm)
        } footer: {
            Button("Cancel", role: .cancel) {
                isNoteSheetPresented = false
            }
            Spacer()
            Button("Save") {
                saveEditedNote()
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var statusBar: some View {
        let progress = pageCount > 1 ? Double(currentPageIndex) / Double(pageCount - 1) : 1.0
        var details: [String] = []
        if isInkMode {
            details.append("Ink Markup Active")
        }
        details.append("\(Int((progress * 100).rounded()))% complete")
        details.append("Page \(currentPageIndex + 1) of \(max(1, pageCount))")
        return ReaderFooterBar(leadingText: book.title, detailItems: details)
    }

    private func loadDocument() {
        let url = URL(fileURLWithPath: book.filePath)
        guard let pdf = PDFDocument(url: url) else {
            errorMessage = "The PDF file could not be loaded."
            return
        }
        document = pdf
        pageCount = max(1, pdf.pageCount)
        outlineRows = Self.flattenOutline(root: pdf.outlineRoot, document: pdf)

        let savedAnnotations = (try? listPdfAnnotations(bookId: book.id)) ?? []
        annotations = savedAnnotations
        for item in savedAnnotations {
            applyOverlayAnnotation(item, to: pdf)
        }

        if let saved = try? getReadingPosition(bookId: book.id) {
            let idx = min(max(0, Int(saved.spineIndex)), pdf.pageCount - 1)
            currentPageIndex = idx
            DispatchQueue.main.async {
                if let page = pdf.page(at: idx) {
                    bridge.pdfView?.go(to: page)
                }
            }
        }
    }

    private func persistReadingPosition(pageIndex: Int) {
        let fraction = pageCount > 1 ? Double(pageIndex) / Double(pageCount - 1) : 0.0
        _ = try? saveReadingPosition(
            bookId: book.id,
            spineIndex: UInt32(max(0, pageIndex)),
            chapterHref: "page-\(pageIndex + 1)",
            anchor: "page-\(pageIndex)",
            quote: "",
            scrollFraction: fraction
        )
    }

    private func finishReadingSession() {
        persistReadingPosition(pageIndex: currentPageIndex)
        let ended = Date()
        let startTs = Int64(sessionStartedAt.timeIntervalSince1970)
        let endTs = Int64(ended.timeIntervalSince1970)
        let fraction = pageCount > 1 ? Double(currentPageIndex) / Double(pageCount - 1) : 1.0
        if endTs >= startTs {
            try? recordReadingSession(
                bookId: book.id,
                startedAt: startTs,
                endedAt: endTs,
                progressFraction: fraction
            )
            sessionStartedAt = ended
        }
    }

    private func annotateCurrentSelection(kind: PdfAnnotationKind) {
        guard let document, let pdfView = bridge.pdfView else { return }

        if let selection = pdfView.currentSelection,
           let page = selection.pages.first {
            let pageIdx = document.index(for: page)
            guard pageIdx != NSNotFound else { return }
            let lineSelections = selection.selectionsByLine()
            let rects = (lineSelections.isEmpty ? [selection] : lineSelections).map { line -> PdfRect in
                let bounds = line.bounds(for: page)
                return PdfRect(
                    x: bounds.origin.x,
                    y: bounds.origin.y,
                    width: max(1, bounds.width),
                    height: max(1, bounds.height)
                )
            }
            let quote = selection.string ?? ""
            do {
                let record = try savePdfAnnotation(
                    input: NewPdfAnnotation(
                        bookId: book.id,
                        pageIndex: UInt32(pageIdx),
                        kind: kind,
                        rects: rects,
                        colorHex: selectedColorHex,
                        contents: quote,
                        inkStrokes: []
                    )
                )
                annotations.append(record)
                applyOverlayAnnotation(record, to: document)
                pdfView.clearSelection()
                if kind == .note {
                    editingAnnotation = record
                    editingNoteText = quote
                    isNoteSheetPresented = true
                }
            } catch {
                errorMessage = String(describing: error)
            }
        } else if kind == .note, let page = pdfView.currentPage {
            let pageIdx = document.index(for: page)
            guard pageIdx != NSNotFound else { return }
            let pageBounds = page.bounds(for: .mediaBox)
            let noteRect = PdfRect(
                x: pageBounds.midX - 12,
                y: pageBounds.midY - 12,
                width: 24,
                height: 24
            )
            do {
                let record = try savePdfAnnotation(
                    input: NewPdfAnnotation(
                        bookId: book.id,
                        pageIndex: UInt32(pageIdx),
                        kind: .note,
                        rects: [noteRect],
                        colorHex: selectedColorHex,
                        contents: "Page \(pageIdx + 1) note",
                        inkStrokes: []
                    )
                )
                annotations.append(record)
                applyOverlayAnnotation(record, to: document)
                editingAnnotation = record
                editingNoteText = record.contents
                isNoteSheetPresented = true
            } catch {
                errorMessage = String(describing: error)
            }
        }
    }

    private func saveInkAnnotation(pageIndex: Int, bounds: PdfRect, stroke: PdfInkStroke) {
        guard let document else { return }
        do {
            let record = try savePdfAnnotation(
                input: NewPdfAnnotation(
                    bookId: book.id,
                    pageIndex: UInt32(max(0, pageIndex)),
                    kind: .ink,
                    rects: [bounds],
                    colorHex: selectedColorHex,
                    contents: "",
                    inkStrokes: [stroke]
                )
            )
            annotations.append(record)
            applyOverlayAnnotation(record, to: document)
        } catch {
            errorMessage = String(describing: error)
        }
    }

    private func saveEditedNote() {
        guard let editingAnnotation, let document else { return }
        do {
            let updated = try updatePdfAnnotationNote(
                annotationId: editingAnnotation.id,
                contents: editingNoteText,
                colorHex: nil
            )
            if let idx = annotations.firstIndex(where: { $0.id == updated.id }) {
                annotations[idx] = updated
            }
            if let existingOverlays = bridge.overlayAnnotationsByID[updated.id] {
                for overlay in existingOverlays {
                    overlay.contents = updated.contents
                }
            }
            _ = document
            isNoteSheetPresented = false
        } catch {
            errorMessage = String(describing: error)
        }
    }

    private func deleteAnnotation(_ record: PdfAnnotationRecord, in document: PDFDocument) {
        do {
            try deletePdfAnnotation(annotationId: record.id)
            annotations.removeAll { $0.id == record.id }
            if let overlays = bridge.overlayAnnotationsByID.removeValue(forKey: record.id),
               let page = document.page(at: Int(record.pageIndex)) {
                for overlay in overlays {
                    page.removeAnnotation(overlay)
                }
            }
        } catch {
            errorMessage = String(describing: error)
        }
    }

    private func applyOverlayAnnotation(_ record: PdfAnnotationRecord, to document: PDFDocument) {
        guard let page = document.page(at: Int(record.pageIndex)) else { return }
        let baseColor = NSColor(moonHex: record.colorHex)
        var created: [PDFAnnotation] = []

        switch record.kind {
        case .highlight, .underline:
            let subtype: PDFAnnotationSubtype = record.kind == .highlight ? .highlight : .underline
            for rect in record.rects {
                let bounds = CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
                let ann = PDFAnnotation(bounds: bounds, forType: subtype, withProperties: nil)
                ann.color = record.kind == .highlight ? baseColor.withAlphaComponent(0.45) : baseColor
                ann.contents = record.contents
                page.addAnnotation(ann)
                created.append(ann)
            }
        case .note:
            if let first = record.rects.first {
                let bounds = CGRect(x: first.x, y: first.y, width: max(18, first.width), height: max(18, first.height))
                let ann = PDFAnnotation(bounds: bounds, forType: .text, withProperties: nil)
                ann.color = baseColor
                ann.contents = record.contents
                page.addAnnotation(ann)
                created.append(ann)
            }
        case .ink:
            if let first = record.rects.first {
                let bounds = CGRect(x: first.x, y: first.y, width: max(4, first.width), height: max(4, first.height))
                let ann = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
                ann.color = baseColor
                let border = PDFBorder()
                border.lineWidth = 2.5
                ann.border = border
                for stroke in record.inkStrokes where !stroke.points.isEmpty {
                    let path = NSBezierPath()
                    path.move(to: CGPoint(x: stroke.points[0].x, y: stroke.points[0].y))
                    for pt in stroke.points.dropFirst() {
                        path.line(to: CGPoint(x: pt.x, y: pt.y))
                    }
                    ann.add(path)
                }
                page.addAnnotation(ann)
                created.append(ann)
            }
        }

        bridge.overlayAnnotationsByID[record.id] = created
    }

    private func performSearch(in document: PDFDocument) {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        isSearching = true
        let fileURL = document.documentURL
        DispatchQueue.global(qos: .userInitiated).async {
            let searchDoc = fileURL.flatMap { PDFDocument(url: $0) }
            let rawMatches = (searchDoc ?? document).findString(query, withOptions: [.caseInsensitive])
            let mapped: [PDFSearchHit] = rawMatches.prefix(200).compactMap { sel in
                guard let page = sel.pages.first else { return nil }
                let pageIdx = (searchDoc ?? document).index(for: page)
                guard pageIdx != NSNotFound else { return nil }
                // Rebind selection against the active document when copied.
                let targetSel = sel.copy() as? PDFSelection ?? sel
                let lineText = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let snippet = sel.string ?? String(lineText.prefix(80))
                return PDFSearchHit(pageIndex: pageIdx, snippet: snippet, selection: targetSel)
            }
            DispatchQueue.main.async {
                self.isSearching = false
                self.searchHits = mapped
                self.bridge.pdfView?.highlightedSelections = mapped.map(\.selection)
            }
        }
    }

    private func exportAnnotations(format: PdfAnnotationExportFormat) {
        do {
            let payload = try exportPdfAnnotations(bookId: book.id, format: format)
            let panel = NSSavePanel()
            panel.title = "Export Annotations"
            panel.nameFieldStringValue = "\(book.title)-annotations.\(format == .markdown ? "md" : "json")"
            panel.allowedContentTypes = [format == .markdown ? .plainText : .json]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try payload.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            errorMessage = String(describing: error)
        }
    }

    private func exportAnnotatedPdfCopy(document: PDFDocument) {
        let panel = NSSavePanel()
        panel.title = "Export Annotated PDF Copy"
        panel.nameFieldStringValue = "\(book.title)-annotated.pdf"
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.standardizedFileURL != URL(fileURLWithPath: book.filePath).standardizedFileURL else {
            errorMessage = "Please save the annotated export to a new file so the original PDF stays unchanged."
            return
        }
        if !document.write(to: url) {
            errorMessage = "Could not write annotated PDF copy."
        }
    }

    private func exitReader() {
        stopPdfReadAloud()
        finishReadingSession()
        onBackToLibrary()
    }

    private func startPdfReadAloud(atPage pageIndex: Int) {
        guard let document else { return }
        var targetPage = max(0, min(document.pageCount - 1, pageIndex))
        while targetPage < document.pageCount {
            if let page = document.page(at: targetPage),
               let text = page.string,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let segments = SpeechService.buildSentenceSegments(from: text)
                if !segments.isEmpty {
                    speechPageIndex = targetPage
                    if let pdfPage = document.page(at: targetPage) {
                        bridge.pdfView?.go(to: pdfPage)
                    }
                    speech.speak(segments: segments, startIndex: 0)
                    return
                }
            }
            targetPage += 1
        }
        stopPdfReadAloud()
    }

    private func advancePdfSpeechPage() {
        guard let document else {
            stopPdfReadAloud()
            return
        }
        let nextPage = speechPageIndex + 1
        if nextPage < document.pageCount {
            startPdfReadAloud(atPage: nextPage)
        } else {
            stopPdfReadAloud()
        }
    }

    private func stopPdfReadAloud() {
        let clearOnStop = highlightStore.activeAppearance.clearHighlightOnStop
        speech.stop()
        if clearOnStop {
            bridge.pdfView?.highlightedSelections = nil
        }
    }

    private func highlightPdfSpeechRange(_ highlight: SpeechHighlightRange) {
        guard let document,
              let pdfView = bridge.pdfView,
              let page = document.page(at: speechPageIndex)
        else { return }
        let pageLen = (page.string as NSString?)?.length ?? 0
        let safeStart = max(0, min(pageLen, highlight.startOffset))
        let safeLen = max(0, min(pageLen - safeStart, highlight.endOffset - safeStart))
        guard safeLen > 0,
              let selection = page.selection(for: NSRange(location: safeStart, length: safeLen))
        else { return }

        let hl = highlightStore.activeAppearance
        selection.color = hl.highlightRGBA.nsColor.withAlphaComponent(hl.effectiveAlpha)
        pdfView.highlightedSelections = [selection]
        if highlight.scrollIntoView {
            pdfView.go(to: selection)
        }
    }

    private static func flattenOutline(root: PDFOutline?, document: PDFDocument, level: Int = 0) -> [PDFOutlineRow] {
        guard let root else { return [] }
        var rows: [PDFOutlineRow] = []
        for idx in 0..<root.numberOfChildren {
            guard let child = root.child(at: idx) else { continue }
            let label = child.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !label.isEmpty {
                let pageIndex: Int
                if let page = child.destination?.page {
                    let resolved = document.index(for: page)
                    pageIndex = resolved == NSNotFound ? 0 : resolved
                } else {
                    pageIndex = 0
                }
                rows.append(PDFOutlineRow(label: label, pageIndex: pageIndex, level: level, outline: child))
            }
            rows.append(contentsOf: flattenOutline(root: child, document: document, level: level + 1))
        }
        return rows
    }
}

private struct PDFKitContainerView: NSViewRepresentable {
    let document: PDFDocument
    let displayLayout: PDFReaderDisplayLayout
    let isInkMode: Bool
    let inkColorHex: String
    let bridge: PDFViewBridge
    let onPageChanged: (Int) -> Void
    let onInkStrokeFinished: (Int, PdfRect, PdfInkStroke) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPageChanged: onPageChanged)
    }

    func makeNSView(context: Context) -> PDFHostNSView {
        let host = PDFHostNSView()
        let pdfView = host.pdfView
        pdfView.autoScales = true
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        pdfView.displayMode = displayLayout.pdfDisplayMode
        pdfView.document = document

        host.inkOverlay.isHidden = !isInkMode
        host.inkOverlay.strokeColor = NSColor(moonHex: inkColorHex)
        host.inkOverlay.onCommitStroke = { viewPoints in
            commitInkStroke(viewPoints: viewPoints, in: host)
        }

        bridge.pdfView = pdfView
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.handlePageChange(_:)),
            name: .PDFViewPageChanged,
            object: pdfView
        )
        return host
    }

    func updateNSView(_ host: PDFHostNSView, context: Context) {
        context.coordinator.onPageChanged = onPageChanged
        if host.pdfView.document !== document {
            host.pdfView.document = document
        }
        if host.pdfView.displayMode != displayLayout.pdfDisplayMode {
            host.pdfView.displayMode = displayLayout.pdfDisplayMode
        }
        host.inkOverlay.isHidden = !isInkMode
        host.inkOverlay.strokeColor = NSColor(moonHex: inkColorHex)
        host.inkOverlay.onCommitStroke = { viewPoints in
            commitInkStroke(viewPoints: viewPoints, in: host)
        }
        bridge.pdfView = host.pdfView
    }

    private func commitInkStroke(viewPoints: [CGPoint], in host: PDFHostNSView) {
        guard let first = viewPoints.first,
              let page = host.pdfView.page(for: first, nearest: true),
              let document = host.pdfView.document
        else {
            return
        }
        let pageIndex = document.index(for: page)
        guard pageIndex != NSNotFound else { return }
        let pagePoints = viewPoints.map { pt -> PdfPoint in
            let converted = host.pdfView.convert(pt, to: page)
            return PdfPoint(x: converted.x, y: converted.y)
        }
        guard let bounds = PDFGeometryHelpers.boundingRect(for: pagePoints) else { return }
        onInkStrokeFinished(pageIndex, bounds, PdfInkStroke(points: pagePoints))
    }

    final class Coordinator: NSObject {
        var onPageChanged: (Int) -> Void

        init(onPageChanged: @escaping (Int) -> Void) {
            self.onPageChanged = onPageChanged
        }

        @objc func handlePageChange(_ notification: Notification) {
            guard let pdfView = notification.object as? PDFView,
                  let page = pdfView.currentPage,
                  let document = pdfView.document
            else {
                return
            }
            let idx = document.index(for: page)
            if idx != NSNotFound {
                onPageChanged(idx)
            }
        }
    }
}

private final class PDFHostNSView: NSView {
    let pdfView = PDFView()
    let inkOverlay = PDFInkOverlayView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pdfView.translatesAutoresizingMaskIntoConstraints = false
        inkOverlay.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pdfView)
        addSubview(inkOverlay)
        NSLayoutConstraint.activate([
            pdfView.leadingAnchor.constraint(equalTo: leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: trailingAnchor),
            pdfView.topAnchor.constraint(equalTo: topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: bottomAnchor),
            inkOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            inkOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            inkOverlay.topAnchor.constraint(equalTo: topAnchor),
            inkOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class PDFInkOverlayView: NSView {
    var strokeColor: NSColor = .systemYellow
    var onCommitStroke: (([CGPoint]) -> Void)?
    private var activePoints: [CGPoint] = []

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        activePoints = [pt]
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        activePoints.append(pt)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        activePoints.append(pt)
        let captured = activePoints
        activePoints = []
        needsDisplay = true
        if captured.count >= 2 {
            onCommitStroke?(captured)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard activePoints.count >= 2 else { return }
        strokeColor.setStroke()
        let path = NSBezierPath()
        path.lineWidth = 2.5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: activePoints[0])
        for pt in activePoints.dropFirst() {
            path.line(to: pt)
        }
        path.stroke()
    }
}

private struct PDFThumbnailRepresentable: NSViewRepresentable {
    let pdfViewProvider: () -> PDFView?

    func makeNSView(context: Context) -> PDFThumbnailView {
        let view = PDFThumbnailView()
        view.thumbnailSize = CGSize(width: 110, height: 148)
        view.pdfView = pdfViewProvider()
        return view
    }

    func updateNSView(_ nsView: PDFThumbnailView, context: Context) {
        if nsView.pdfView !== pdfViewProvider() {
            nsView.pdfView = pdfViewProvider()
        }
    }
}

enum PDFGeometryHelpers {
    static func boundingRect(for points: [PdfPoint]) -> PdfRect? {
        guard let first = points.first else { return nil }
        var minX = first.x
        var maxX = first.x
        var minY = first.y
        var maxY = first.y
        for pt in points.dropFirst() {
            minX = min(minX, pt.x)
            maxX = max(maxX, pt.x)
            minY = min(minY, pt.y)
            maxY = max(maxY, pt.y)
        }
        return PdfRect(
            x: minX - 2,
            y: minY - 2,
            width: max(4, maxX - minX + 4),
            height: max(4, maxY - minY + 4)
        )
    }
}

private extension PdfAnnotationKind {
    var displayName: String {
        switch self {
        case .highlight: return "Highlight"
        case .underline: return "Underline"
        case .note: return "Note"
        case .ink: return "Handwriting"
        }
    }
}

private extension NSColor {
    convenience init(moonHex: String) {
        let cleaned = moonHex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        self.init(calibratedRed: r, green: g, blue: b, alpha: 1.0)
    }
}
