import AppKit
import MoonReaderCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct ReaderSession: Identifiable, Equatable {
    let id: String
    let book: BookRecord
}

enum AppRoute: Equatable {
    case library
    case reader(ReaderSession)
}

private struct TagManagerTarget: Identifiable {
    let id: String
    let book: BookRecord
}

struct ReaderWorkspaceSwitchView: View {
    let book: BookRecord
    let onBackToLibrary: () -> Void

    var body: some View {
        Group {
            switch book.format {
            case .epub:
                EPUBReaderScreen(book: book, onBackToLibrary: onBackToLibrary)
            case .pdf:
                PDFReaderScreen(book: book, onBackToLibrary: onBackToLibrary)
            case .cbz:
                CBZReaderScreen(book: book, onBackToLibrary: onBackToLibrary)
            case .text, .markdown, .html, .fb2, .rtf, .docx, .odt:
                DocumentReaderScreen(book: book, onBackToLibrary: onBackToLibrary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct RootView: View {
    @AppStorage("moonreader.appAppearance") private var appAppearanceRaw = AppAppearancePreference.system.rawValue
    @AppStorage("moonreader.libraryViewMode") private var viewModeRaw = LibraryViewMode.grid.rawValue
    @Environment(\.openWindow) private var openWindow

    @State private var route: AppRoute = .library
    @State private var selection: NavigationItem? = .library
    @State private var coreInfo = appInfo()
    @State private var books: [BookRecord] = []
    @State private var collections: [CollectionRecord] = []
    @State private var tags: [TagRecord] = []
    @State private var newTagName = ""
    @State private var tagManagerTarget: TagManagerTarget?
    @State private var selectedBookTagIDs: Set<String> = []
    @State private var collectionBooks: [BookRecord] = []
    @State private var selectedCollection: CollectionRecord?
    @State private var newCollectionName = ""
    @State private var scopedURLs: [String: URL] = [:]
    @State private var errorMessage: String?

    @State private var searchText = ""
    @State private var sortOption: LibrarySortOption = .recentlyAdded
    @State private var formatFilter = "All Formats"
    @State private var selectedBookID: String?

    @State private var isImporting = false
    @State private var importCompleted = 0
    @State private var importTotal = 0
    @State private var currentImportDetail = ""
    @State private var importCancellation: ImportCancellation?

    @State private var readingHistory: [ReadingHistoryEntry] = []
    @State private var readingStats: ReadingStatistics?
    @State private var advancedStats: AdvancedReadingStats?
    @State private var smartCollections: [SmartCollectionRule] = []
    @State private var selectedSmartCollection: SmartCollectionRule?
    @State private var smartCollectionBooks: [BookRecord] = []

    @State private var isDuplicateSheetPresented = false
    @State private var isBulkEditPresented = false
    @State private var isSmartCollectionEditorPresented = false
    @State private var pendingRemovalBook: BookRecord?

    private var preferredAppearance: AppAppearancePreference {
        AppAppearancePreference(rawValue: appAppearanceRaw) ?? .system
    }

    private var viewModeBinding: Binding<LibraryViewMode> {
        Binding(
            get: { LibraryViewMode(rawValue: viewModeRaw) ?? .grid },
            set: { viewModeRaw = $0.rawValue }
        )
    }

    private var progressByBookID: [String: Double] {
        var map: [String: Double] = [:]
        for entry in readingHistory {
            map[entry.book.id] = entry.progressFraction
        }
        return map
    }

    private var finishedCount: Int {
        readingHistory.filter { $0.progressFraction >= 0.99 }.count
    }

    var body: some View {
        Group {
            switch route {
            case .library:
                libraryWorkspace
            case .reader(let session):
                ReaderWorkspaceSwitchView(book: session.book, onBackToLibrary: closeReader)
                    .id(session.id)
            }
        }
        .preferredColorScheme(preferredAppearance.preferredColorScheme)
        .onAppear(perform: refreshLibrary)
        .moonReaderErrorAlert(title: "Library Error", message: $errorMessage)
        .sheet(item: $tagManagerTarget) { target in
            TagManagerSheet(
                book: target.book,
                tags: $tags,
                assignedTagIDs: $selectedBookTagIDs,
                newTagName: $newTagName,
                onToggleTag: { isOn, tag in updateTagAssignment(isOn, book: target.book, tag: tag) },
                onCreateTag: createTagFromInput
            )
        }
        .sheet(isPresented: $isDuplicateSheetPresented) {
            DuplicateManagerSheet(onMerged: refreshLibrary)
        }
        .sheet(isPresented: $isBulkEditPresented) {
            BulkEditMetadataSheet(
                books: books,
                tags: tags,
                collections: collections,
                onSaved: refreshLibrary
            )
        }
        .sheet(isPresented: $isSmartCollectionEditorPresented) {
            SmartCollectionEditorSheet(tags: tags, onCreated: refreshLibrary)
        }
        .confirmationDialog(
            "Remove Book from Library?",
            isPresented: Binding(
                get: { pendingRemovalBook != nil },
                set: { if !$0 { pendingRemovalBook = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove from Library", role: .destructive) {
                if let book = pendingRemovalBook {
                    removeBook(book)
                }
                pendingRemovalBook = nil
            }
            Button("Cancel", role: .cancel) {
                pendingRemovalBook = nil
            }
        } message: {
            Text("“\(pendingRemovalBook?.title ?? "This book")” will be removed from MoonReader's library. Your original file on disk will not be deleted.")
        }
        .safeAreaInset(edge: .bottom) {
            if isImporting && route == .library {
                importProgressView
            }
        }
    }

    private var libraryWorkspace: some View {
        NavigationSplitView {
            sidebarList
        } detail: {
            detailContent
        }
        .searchable(
            text: $searchText,
            placement: .toolbar,
            prompt: "Search books or authors"
        )
        .toolbar {
            libraryToolbarItems
        }
    }

    private var sidebarList: some View {
        List(selection: $selection) {
            Section {
                SidebarNavRow(title: NavigationItem.library.title, systemImage: NavigationItem.library.symbol, count: books.count)
                    .tag(NavigationItem.library)
                SidebarNavRow(title: NavigationItem.recent.title, systemImage: NavigationItem.recent.symbol, count: readingHistory.count)
                    .tag(NavigationItem.recent)
                SidebarNavRow(title: NavigationItem.finished.title, systemImage: NavigationItem.finished.symbol, count: finishedCount)
                    .tag(NavigationItem.finished)
            } header: {
                SidebarSectionHeader(title: "Library")
            }

            Section {
                SidebarNavRow(title: NavigationItem.collections.title, systemImage: NavigationItem.collections.symbol, count: collections.count)
                    .tag(NavigationItem.collections)
                SidebarNavRow(title: NavigationItem.smartCollections.title, systemImage: NavigationItem.smartCollections.symbol, count: smartCollections.count)
                    .tag(NavigationItem.smartCollections)
            } header: {
                SidebarSectionHeader(title: "Collections")
            }

            Section {
                SidebarNavRow(title: NavigationItem.catalogs.title, systemImage: NavigationItem.catalogs.symbol)
                    .tag(NavigationItem.catalogs)
            } header: {
                SidebarSectionHeader(title: "Discover")
            }

            Section {
                SidebarNavRow(title: NavigationItem.statistics.title, systemImage: NavigationItem.statistics.symbol)
                    .tag(NavigationItem.statistics)
                SidebarNavRow(title: NavigationItem.settings.title, systemImage: NavigationItem.settings.symbol)
                    .tag(NavigationItem.settings)
            } header: {
                SidebarSectionHeader(title: "System")
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("MoonReader")
    }

    @ViewBuilder
    private var detailContent: some View {
        switch selection ?? .library {
        case .library:
            AllBooksView(
                books: books,
                collections: collections,
                progressByBookID: progressByBookID,
                searchText: $searchText,
                sortOption: $sortOption,
                formatFilter: $formatFilter,
                viewMode: viewModeBinding,
                selectedBookID: $selectedBookID,
                onImport: importBooks,
                onOpenBook: openBook,
                onOpenInNewWindow: openInNewWindow,
                onAddToCollection: add,
                onManageTags: openTagManager,
                onRemoveBook: { book in pendingRemovalBook = book }
            )
        case .recent:
            RecentlyReadView(
                entries: readingHistory,
                selectedBookID: $selectedBookID,
                onOpenBook: openBook
            )
        case .finished:
            FinishedBooksView(
                entries: readingHistory,
                selectedBookID: $selectedBookID,
                onOpenBook: openBook,
                onBrowseLibrary: { selection = .library }
            )
        case .collections:
            UserCollectionsView(
                collections: collections,
                progressByBookID: progressByBookID,
                selectedCollection: $selectedCollection,
                collectionBooks: collectionBooks,
                newCollectionName: $newCollectionName,
                selectedBookID: $selectedBookID,
                onCreateCollection: createCollectionFromInput,
                onSelectCollection: { col in
                    selectedCollection = col
                    refreshSelectedCollection()
                },
                onBackToList: {
                    selectedCollection = nil
                    collectionBooks = []
                },
                onOpenBook: openBook,
                onRemoveFromCollection: removeFromCollection
            )
        case .smartCollections:
            SmartCollectionsView(
                smartCollections: smartCollections,
                progressByBookID: progressByBookID,
                selectedRule: $selectedSmartCollection,
                matchingBooks: smartCollectionBooks,
                selectedBookID: $selectedBookID,
                onNewRule: { isSmartCollectionEditorPresented = true },
                onSelectRule: { rule in
                    selectedSmartCollection = rule
                    smartCollectionBooks = (try? evaluateSmartCollection(collectionId: rule.id)) ?? []
                },
                onDeleteRule: { rule in
                    try? deleteSmartCollection(collectionId: rule.id)
                    if selectedSmartCollection?.id == rule.id {
                        selectedSmartCollection = nil
                        smartCollectionBooks = []
                    }
                    refreshLibrary()
                },
                onBackToList: {
                    selectedSmartCollection = nil
                    smartCollectionBooks = []
                },
                onOpenBook: openBook
            )
        case .catalogs:
            CatalogBrowserView(onImported: refreshLibrary)
        case .statistics:
            ReadingStatisticsView(summary: readingStats, advanced: advancedStats)
        case .settings:
            SettingsView(info: coreInfo, onLibraryMutated: refreshLibrary)
        }
    }

    @ToolbarContentBuilder
    private var libraryToolbarItems: some ToolbarContent {
        if (selection ?? .library) == .library {
            ToolbarItem(placement: .automatic) {
                Picker("View Mode", selection: viewModeBinding) {
                    ForEach(LibraryViewMode.allCases) { mode in
                        Label(mode.rawValue, systemImage: mode.symbol).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .help("Switch between Grid and List views")
            }

            ToolbarItem(placement: .automatic) {
                Menu {
                    Picker("Sort By", selection: $sortOption) {
                        ForEach(LibrarySortOption.allCases) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    Divider()
                    Picker("Format", selection: $formatFilter) {
                        Text("All Formats").tag("All Formats")
                        ForEach(["EPUB", "PDF", "TXT", "Markdown", "HTML", "CBZ", "FB2", "RTF", "DOCX", "ODT"], id: \.self) { fmt in
                            Text(fmt).tag(fmt)
                        }
                    }
                } label: {
                    Label("Filter & Sort", systemImage: "line.3.horizontal.decrease.circle")
                }
                .help("Sort and filter library")
            }

            ToolbarItem(placement: .automatic) {
                Menu {
                    if let selectedID = selectedBookID,
                       let book = books.first(where: { $0.id == selectedID }) {
                        Button("Open “\(book.title)”") {
                            openBook(book)
                        }
                        .keyboardShortcut("o", modifiers: [.command])
                        Button("Open in New Window") {
                            openInNewWindow(book)
                        }
                        Divider()
                    }
                    Button("Find Duplicates…") {
                        isDuplicateSheetPresented = true
                    }
                    Button("Bulk Edit Metadata…") {
                        isBulkEditPresented = true
                    }
                    .disabled(books.isEmpty)
                } label: {
                    Label("Library Actions", systemImage: "ellipsis.circle")
                }
                .help("Library management tools")
            }
        }

        ToolbarItem(placement: .primaryAction) {
            Button(action: importBooks) {
                Label("Import", systemImage: "plus")
            }
            .keyboardShortcut("i", modifiers: [.command])
            .help("Import books into library (⌘I)")
        }
    }

    private var importProgressView: some View {
        MoonReaderNoticeBanner(
            systemImage: "arrow.down.doc",
            message: "Importing \(importCompleted) of \(importTotal) · \(currentImportDetail)",
            tone: .info
        ) {
            ProgressView(value: Double(importCompleted), total: Double(max(importTotal, 1)))
                .frame(width: 140)
            Button("Cancel", role: .cancel) {
                importCancellation?.cancel()
            }
            .controlSize(.small)
        }
        .padding(.horizontal, MoonReaderSpacing.lg)
        .padding(.vertical, MoonReaderSpacing.sm)
        .background(.bar)
    }

    private func openBook(_ book: BookRecord) {
        selectedBookID = book.id
        route = .reader(
            ReaderSession(
                id: "\(book.id)-\(UUID().uuidString)",
                book: book
            )
        )
    }

    private func openInNewWindow(_ book: BookRecord) {
        selectedBookID = book.id
        openWindow(id: "reader-window", value: book.id)
    }

    private func closeReader() {
        route = .library
        refreshLibrary()
    }

    private func openTagManager(for book: BookRecord) {
        do {
            tags = try listTags()
            selectedBookTagIDs = Set(try listTagsForBook(bookId: book.id).map(\.id))
            tagManagerTarget = TagManagerTarget(id: book.id, book: book)
        } catch {
            errorMessage = "Could not load tags: \(error.localizedDescription)"
        }
    }

    private func updateTagAssignment(_ isAssigned: Bool, book: BookRecord, tag: TagRecord) {
        do {
            if isAssigned {
                try addTagToBook(bookId: book.id, tagId: tag.id)
                selectedBookTagIDs.insert(tag.id)
            } else {
                try removeTagFromBook(bookId: book.id, tagId: tag.id)
                selectedBookTagIDs.remove(tag.id)
            }
        } catch {
            errorMessage = "Could not update book tags: \(error.localizedDescription)"
        }
    }

    private func createTagFromInput() {
        let name = newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do {
            _ = try createTag(name: name)
            newTagName = ""
            tags = try listTags()
        } catch {
            errorMessage = "Could not create tag: \(error.localizedDescription)"
        }
    }

    private func add(_ book: BookRecord, to collection: CollectionRecord) {
        do {
            try addBookToCollection(bookId: book.id, collectionId: collection.id)
            if selectedCollection?.id == collection.id {
                refreshSelectedCollection()
            }
        } catch {
            errorMessage = "Could not add book to collection: \(error.localizedDescription)"
        }
    }

    private func removeFromCollection(_ book: BookRecord, from collection: CollectionRecord) {
        do {
            try removeBookFromCollection(bookId: book.id, collectionId: collection.id)
            refreshSelectedCollection()
        } catch {
            errorMessage = "Could not remove book from collection: \(error.localizedDescription)"
        }
    }

    private func createCollectionFromInput() {
        let name = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do {
            let created = try createCollection(name: name)
            newCollectionName = ""
            collections = try listCollections()
            selectedCollection = created
            refreshSelectedCollection()
        } catch {
            errorMessage = "Could not create collection: \(error.localizedDescription)"
        }
    }

    private func refreshSelectedCollection() {
        guard let selectedCollection else {
            collectionBooks = []
            return
        }
        do {
            collectionBooks = try listBooksInCollection(collectionId: selectedCollection.id)
        } catch {
            errorMessage = "Could not load collection: \(error.localizedDescription)"
        }
    }

    private func importBooks() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        var contentTypes: [UTType] = [.epub, .pdf, .plainText, .html]
        for ext in ["md", "markdown", "cbz", "fb2", "rtf", "docx", "odt"] {
            if let ut = UTType(filenameExtension: ext) {
                contentTypes.append(ut)
            }
        }
        panel.allowedContentTypes = contentTypes
        panel.message = "Choose EPUB, PDF, CBZ, FB2, RTF, DOCX, ODT, TXT, Markdown or HTML files to import."
        guard panel.runModal() == .OK else { return }

        let urls = panel.urls
        guard !urls.isEmpty else { return }

        let cancellation = ImportCancellation()
        importCancellation = cancellation
        isImporting = true
        importCompleted = 0
        importTotal = urls.count
        currentImportDetail = "Preparing import…"

        DispatchQueue.global(qos: .userInitiated).async {
            var failures: [String] = []
            var completed = 0
            var wasCancelled = false

            for url in urls {
                if cancellation.isCancelled {
                    wasCancelled = true
                    break
                }
                let hasSecurityScope = url.startAccessingSecurityScopedResource()
                defer {
                    if hasSecurityScope {
                        url.stopAccessingSecurityScopedResource()
                    }
                }

                let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let sizeLabel = ByteCountFormatter.string(
                    fromByteCount: Int64(fileSize),
                    countStyle: .file
                )
                let detail = fileSize >= 100 * 1024 * 1024
                    ? "\(url.lastPathComponent) · \(sizeLabel) · large file"
                    : "\(url.lastPathComponent) · \(sizeLabel)"
                DispatchQueue.main.async {
                    self.currentImportDetail = detail
                }

                do {
                    let book = try importBook(filePath: url.path)
                    if book.format == .pdf, let document = PDFDocument(url: url),
                       let attributes = document.documentAttributes {
                        let title = attributes[PDFDocumentAttribute.titleAttribute] as? String
                        let author = attributes[PDFDocumentAttribute.authorAttribute] as? String
                        let description = attributes[PDFDocumentAttribute.subjectAttribute] as? String
                        if title != nil || author != nil || description != nil {
                            try updateBookMetadata(
                                bookId: book.id,
                                title: title,
                                author: author,
                                publisher: nil,
                                description: description
                            )
                        }
                    }
                    let bookmark = try url.bookmarkData(
                        options: [.withSecurityScope],
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    )
                    try storeBookmark(
                        bookId: book.id,
                        bookmarkData: bookmark.base64EncodedString()
                    )
                } catch {
                    failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }

                completed += 1
                let completedSnapshot = completed
                DispatchQueue.main.async {
                    self.importCompleted = completedSnapshot
                }
            }

            DispatchQueue.main.async {
                self.isImporting = false
                self.importCancellation = nil
                self.currentImportDetail = ""
                self.refreshLibrary()

                var messages = failures
                if wasCancelled || cancellation.isCancelled {
                    messages.insert(
                        "Import cancelled after \(completed) of \(urls.count) files. The current file was allowed to finish.",
                        at: 0
                    )
                }
                if !messages.isEmpty {
                    self.errorMessage = messages.joined(separator: "\n")
                }
            }
        }
    }

    private func refreshLibrary() {
        do {
            books = try listBooks()
            collections = try listCollections()
            smartCollections = (try? listSmartCollections()) ?? []
            tags = try listTags()
            readingHistory = (try? listRecentReadingHistory(limit: 50)) ?? []
            readingStats = try? getReadingStatistics()
            advancedStats = try? getAdvancedReadingStatistics()
            restoreSecurityScopedAccess(for: books)
            refreshSelectedCollection()
            if let rule = selectedSmartCollection {
                smartCollectionBooks = (try? evaluateSmartCollection(collectionId: rule.id)) ?? []
            }
        } catch {
            errorMessage = String(describing: error)
        }
    }

    /// Resolve persisted bookmarks on launch and refresh stale bookmark data.
    private func restoreSecurityScopedAccess(for books: [BookRecord]) {
        for book in books where scopedURLs[book.id] == nil {
            do {
                guard
                    let encoded = try getBookmark(bookId: book.id),
                    let data = Data(base64Encoded: encoded)
                else { continue }

                var isStale = false
                let url = try URL(
                    resolvingBookmarkData: data,
                    options: [.withSecurityScope],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                guard url.startAccessingSecurityScopedResource() else {
                    continue
                }
                scopedURLs[book.id] = url

                if isStale {
                    let refreshed = try url.bookmarkData(
                        options: [.withSecurityScope],
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    )
                    try storeBookmark(
                        bookId: book.id,
                        bookmarkData: refreshed.base64EncodedString()
                    )
                }
            } catch {
                errorMessage = "Could not restore access to \(book.title): \(error.localizedDescription)"
            }
        }
    }

    private func removeBook(_ book: BookRecord) {
        do {
            if let url = scopedURLs.removeValue(forKey: book.id) {
                url.stopAccessingSecurityScopedResource()
            }
            try MoonReaderCore.removeBook(bookId: book.id)
            if selectedBookID == book.id { selectedBookID = nil }
            refreshLibrary()
        } catch {
            errorMessage = String(describing: error)
        }
    }
}

enum NavigationItem: String, CaseIterable {
    case library
    case recent
    case finished
    case collections
    case smartCollections
    case catalogs
    case statistics
    case settings

    var title: String {
        switch self {
        case .library: "All Books"
        case .recent: "Recently Read"
        case .finished: "Finished"
        case .collections: "User Collections"
        case .smartCollections: "Smart Collections"
        case .catalogs: "Online Catalogs"
        case .statistics: "Reading Statistics"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .library: "books.vertical"
        case .recent: "clock"
        case .finished: "checkmark.circle"
        case .collections: "folder"
        case .smartCollections: "sparkles"
        case .catalogs: "globe"
        case .statistics: "chart.bar.xaxis"
        case .settings: "gearshape"
        }
    }
}

/// Thread-safe cancellation flag shared by the import worker and the UI.
private final class ImportCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}
