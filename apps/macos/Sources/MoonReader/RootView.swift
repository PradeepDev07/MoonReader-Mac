import AppKit
import MoonReaderCore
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
            if book.format == .epub {
                EPUBReaderScreen(book: book, onBackToLibrary: onBackToLibrary)
            } else {
                MoonReaderErrorState(
                    title: "EPUB Format Required",
                    message: "MoonReader Mac focuses exclusively on EPUB books. Your original file on disk has not been modified.",
                    systemImage: "book.closed",
                    retryTitle: "Back to Library",
                    retryAction: onBackToLibrary
                )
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
    @State private var collectionBookCounts: [String: Int] = [:]
    @State private var tags: [TagRecord] = []
    @State private var newTagName = ""
    @State private var tagManagerTarget: TagManagerTarget?
    @State private var selectedBookTagIDs: Set<String> = []
    @State private var collectionBooks: [BookRecord] = []
    @State private var selectedCollection: CollectionRecord?
    @State private var errorMessage: String?

    @State private var searchText = ""
    @State private var sortOption: LibrarySortOption = .recentlyAdded
    @State private var statusFilter: LibraryStatusFilter = .all
    @State private var selectedBookID: String?
    @State private var legacyHiddenBooksCount = 0

    @State private var isImporting = false
    @State private var importCompleted = 0
    @State private var importTotal = 0
    @State private var currentImportDetail = ""
    @State private var importCancellation: ImportCancellation?

    @State private var readingHistory: [ReadingHistoryEntry] = []
    @State private var hydratedProgressByBookID: [String: Double] = [:]
    @State private var refreshGeneration = UUID()
    @State private var hydrationGeneration = UUID()
    @State private var readingStats: ReadingStatistics?
    @State private var advancedStats: AdvancedReadingStats?
    @State private var smartCollections: [SmartCollectionRule] = []
    @State private var smartCollectionCounts: [String: Int] = [:]
    @State private var selectedSmartCollection: SmartCollectionRule?
    @State private var smartCollectionBooks: [BookRecord] = []

    @State private var isDuplicateSheetPresented = false
    @State private var isBulkEditPresented = false
    @State private var isSmartCollectionEditorPresented = false
    @State private var pendingRemovalBook: BookRecord?

    private let collectionOverlay = UserCollectionOverlayStore.shared

    private var preferredAppearance: AppAppearancePreference {
        AppAppearancePreference(rawValue: appAppearanceRaw) ?? .system
    }

    private var viewModeBinding: Binding<LibraryViewMode> {
        Binding(
            get: { LibraryViewMode(rawValue: viewModeRaw) ?? .grid },
            set: { viewModeRaw = $0.rawValue }
        )
    }

    private var activeNav: NavigationItem {
        selection ?? .library
    }

    private var visibleCollections: [CollectionRecord] {
        collectionOverlay.visibleCollections(from: collections)
    }

    private var progressByBookID: [String: Double] {
        var map = hydratedProgressByBookID
        for entry in readingHistory {
            map[entry.book.id] = entry.progressFraction
        }
        return map
    }

    private var finishedCount: Int {
        let fromStats = Int(readingStats?.booksCompleted ?? 0)
        let fromHydrated = readingHistory.filter {
            MoonReaderFormatters.isFinished(progressFraction: progressByBookID[$0.book.id] ?? $0.progressFraction)
        }.count
        return max(fromStats, fromHydrated)
    }

    private var showsViewModeToggle: Bool {
        switch activeNav {
        case .library, .recent, .finished:
            return true
        case .collections:
            return selectedCollection != nil
        case .smartCollections:
            return selectedSmartCollection != nil
        case .catalogs, .statistics, .settings:
            return false
        }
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
        .onReceive(NotificationCenter.default.publisher(for: .moonReaderImportBooksRequested)) { _ in
            if route == .library && !isImporting {
                importBooks()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .moonReaderOpenSelectedRequested)) { _ in
            if route == .library,
               let selectedBookID,
               let book = books.first(where: { $0.id == selectedBookID }) {
                openBook(book)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .moonReaderLibraryDidMutate)) { _ in
            refreshLibrary()
        }
        .onChange(of: selection) { _ in
            selectedBookID = nil
            searchText = ""
        }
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
                collections: visibleCollections,
                onSaved: refreshLibrary
            )
        }
        .sheet(isPresented: $isSmartCollectionEditorPresented) {
            SmartCollectionEditorSheet(
                tags: tags,
                existingNames: smartCollections.map(\.name),
                onCreated: refreshLibrary
            )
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

    @ViewBuilder
    private var libraryWorkspace: some View {
        let split = NavigationSplitView {
            sidebarList
        } detail: {
            detailContent
        }
        .toolbar {
            libraryToolbarItems
        }

        if activeNav.supportsSearch {
            split.searchable(
                text: $searchText,
                placement: .toolbar,
                prompt: activeNav.searchPrompt
            )
        } else {
            split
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
                SidebarNavRow(title: NavigationItem.collections.title, systemImage: NavigationItem.collections.symbol, count: visibleCollections.count)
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
            } header: {
                SidebarSectionHeader(title: "Insights")
            }

            Section {
                SidebarNavRow(title: NavigationItem.settings.title, systemImage: NavigationItem.settings.symbol)
                    .tag(NavigationItem.settings)
            } header: {
                SidebarSectionHeader(title: "Preferences")
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("MoonReader")
    }

    @ViewBuilder
    private var detailContent: some View {
        switch activeNav {
        case .library:
            AllBooksView(
                books: books,
                collections: collections,
                progressByBookID: progressByBookID,
                searchText: $searchText,
                sortOption: $sortOption,
                statusFilter: $statusFilter,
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
                collections: collections,
                progressByBookID: progressByBookID,
                searchText: $searchText,
                viewMode: viewModeBinding,
                selectedBookID: $selectedBookID,
                onOpenBook: openBook,
                onOpenInNewWindow: openInNewWindow,
                onAddToCollection: add,
                onManageTags: openTagManager,
                onRemoveBook: { book in pendingRemovalBook = book },
                onBrowseLibrary: { selection = .library }
            )
        case .finished:
            FinishedBooksView(
                entries: readingHistory,
                collections: collections,
                progressByBookID: progressByBookID,
                searchText: $searchText,
                viewMode: viewModeBinding,
                selectedBookID: $selectedBookID,
                onOpenBook: openBook,
                onOpenInNewWindow: openInNewWindow,
                onAddToCollection: add,
                onManageTags: openTagManager,
                onRemoveBook: { book in pendingRemovalBook = book },
                onBrowseLibrary: { selection = .library }
            )
        case .collections:
            UserCollectionsView(
                collections: collections,
                collectionOverlay: collectionOverlay,
                collectionBookCounts: collectionBookCounts,
                progressByBookID: progressByBookID,
                selectedCollection: $selectedCollection,
                collectionBooks: collectionBooks,
                searchText: $searchText,
                viewMode: viewModeBinding,
                selectedBookID: $selectedBookID,
                onCreateCollection: createCollection(named:),
                onRenameCollection: renameCollection(_:to:),
                onDeleteCollection: deleteCollection(_:),
                onSelectCollection: { col in
                    selectedCollection = col
                    refreshSelectedCollection()
                },
                onBackToList: {
                    selectedCollection = nil
                    collectionBooks = []
                },
                onOpenBook: openBook,
                onOpenInNewWindow: openInNewWindow,
                onAddToCollection: add,
                onRemoveFromCollection: removeFromCollection,
                onManageTags: openTagManager,
                onRemoveBook: { book in pendingRemovalBook = book }
            )
        case .smartCollections:
            SmartCollectionsView(
                smartCollections: smartCollections,
                smartCollectionCounts: smartCollectionCounts,
                collections: collections,
                progressByBookID: progressByBookID,
                selectedRule: $selectedSmartCollection,
                matchingBooks: smartCollectionBooks,
                searchText: $searchText,
                viewMode: viewModeBinding,
                selectedBookID: $selectedBookID,
                onNewRule: { isSmartCollectionEditorPresented = true },
                onSelectRule: { rule in
                    selectedSmartCollection = rule
                    smartCollectionBooks = ((try? evaluateSmartCollection(collectionId: rule.id)) ?? [])
                        .filter { $0.format == .epub }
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
                onOpenBook: openBook,
                onOpenInNewWindow: openInNewWindow,
                onAddToCollection: add,
                onManageTags: openTagManager,
                onRemoveBook: { book in pendingRemovalBook = book }
            )
        case .catalogs:
            CatalogBrowserView(onImported: refreshLibrary)
        case .statistics:
            ReadingStatisticsView(
                totalBooksCount: books.count,
                finishedBooksCount: finishedCount,
                summary: readingStats,
                advanced: advancedStats
            )
        case .settings:
            SettingsView(
                info: coreInfo,
                legacyHiddenBooksCount: legacyHiddenBooksCount,
                onLibraryMutated: refreshLibrary
            )
        }
    }

    @ToolbarContentBuilder
    private var libraryToolbarItems: some ToolbarContent {
        if showsViewModeToggle {
            ToolbarItem(placement: .automatic) {
                Picker("View Mode", selection: viewModeBinding) {
                    ForEach(LibraryViewMode.allCases) { mode in
                        Label(mode.rawValue, systemImage: mode.symbol).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .help("Switch between Grid and List views")
            }
        }

        if activeNav == .library {
            ToolbarItem(placement: .automatic) {
                Menu {
                    Picker("Sort By", selection: $sortOption) {
                        ForEach(LibrarySortOption.allCases) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    Divider()
                    Picker("Reading Status", selection: $statusFilter) {
                        ForEach(LibraryStatusFilter.allCases) { status in
                            Text(status.rawValue).tag(status)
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

        if activeNav.showsImportButton {
            ToolbarItem(placement: .primaryAction) {
                Button(action: importBooks) {
                    Label("Import", systemImage: "plus")
                }
                .help("Import books into library (⌘I)")
            }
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
        _ = SecurityScopedBookmarkStore.shared.ensureAccess(for: book)
        route = .reader(
            ReaderSession(
                id: "\(book.id)-\(UUID().uuidString)",
                book: book
            )
        )
    }

    private func openInNewWindow(_ book: BookRecord) {
        selectedBookID = book.id
        _ = SecurityScopedBookmarkStore.shared.ensureAccess(for: book)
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
            errorMessage = "Could not load tags: \(MoonReaderErrorFormatter.message(for: error))"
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
            errorMessage = "Could not update book tags: \(MoonReaderErrorFormatter.message(for: error))"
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
            errorMessage = "Could not create tag: \(MoonReaderErrorFormatter.message(for: error))"
        }
    }

    private func add(_ book: BookRecord, to collection: CollectionRecord) {
        do {
            try addBookToCollection(bookId: book.id, collectionId: collection.id)
            collectionBookCounts[collection.id] = (try? listBooksInCollection(collectionId: collection.id).filter { $0.format == .epub }.count) ?? collectionBookCounts[collection.id]
            if selectedCollection?.id == collection.id {
                refreshSelectedCollection()
            }
        } catch {
            errorMessage = "Could not add book to collection: \(MoonReaderErrorFormatter.message(for: error))"
        }
    }

    private func removeFromCollection(_ book: BookRecord, from collection: CollectionRecord) {
        do {
            try removeBookFromCollection(bookId: book.id, collectionId: collection.id)
            collectionBookCounts[collection.id] = (try? listBooksInCollection(collectionId: collection.id).filter { $0.format == .epub }.count) ?? collectionBookCounts[collection.id]
            refreshSelectedCollection()
        } catch {
            errorMessage = "Could not remove book from collection: \(MoonReaderErrorFormatter.message(for: error))"
        }
    }

    private func createCollection(named rawName: String) -> String? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "Enter a collection name." }

        if visibleCollections.contains(where: { collectionOverlay.displayName(for: $0).caseInsensitiveCompare(name) == .orderedSame }) {
            return "A collection named “\(name)” already exists."
        }

        // Reuse a previously deleted empty collection row if its SQLite name matches.
        if let hiddenMatch = collections.first(where: {
            collectionOverlay.hiddenIDs.contains($0.id) && $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) {
            collectionOverlay.unhide(collectionID: hiddenMatch.id, displayName: name)
            refreshLibrary()
            selectedCollection = hiddenMatch
            refreshSelectedCollection()
            return nil
        }

        do {
            let created = try MoonReaderCore.createCollection(name: name)
            collections = try listCollections()
            selectedCollection = created
            refreshSelectedCollection()
            return nil
        } catch {
            return MoonReaderErrorFormatter.message(for: error)
        }
    }

    private func renameCollection(_ collection: CollectionRecord, to rawName: String) -> String? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "Enter a collection name." }
        if visibleCollections.contains(where: {
            $0.id != collection.id && collectionOverlay.displayName(for: $0).caseInsensitiveCompare(name) == .orderedSame
        }) {
            return "Another collection is already named “\(name)”."
        }
        collectionOverlay.rename(collectionID: collection.id, to: name)
        refreshLibrary()
        return nil
    }

    private func deleteCollection(_ collection: CollectionRecord) {
        do {
            let members = try listBooksInCollection(collectionId: collection.id)
            for member in members {
                try removeBookFromCollection(bookId: member.id, collectionId: collection.id)
            }
            collectionOverlay.hide(collectionID: collection.id)
            if selectedCollection?.id == collection.id {
                selectedCollection = nil
                collectionBooks = []
            }
            refreshLibrary()
        } catch {
            errorMessage = MoonReaderErrorFormatter.message(for: error)
        }
    }

    private func refreshSelectedCollection() {
        guard let selectedCollection else {
            collectionBooks = []
            return
        }
        do {
            collectionBooks = try listBooksInCollection(collectionId: selectedCollection.id)
                .filter { $0.format == .epub }
        } catch {
            errorMessage = "Could not load collection: \(MoonReaderErrorFormatter.message(for: error))"
        }
    }

    private func importBooks() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.epub]
        panel.message = "Choose EPUB books (.epub) to import."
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
                    failures.append("\(url.lastPathComponent): \(MoonReaderErrorFormatter.message(for: error))")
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
        let generation = UUID()
        refreshGeneration = generation
        let selectedCollectionID = selectedCollection?.id
        let selectedSmartID = selectedSmartCollection?.id
        let overlay = collectionOverlay

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let allBooks = try listBooks()
                let epubBooks = allBooks.filter { $0.format == .epub }
                let legacyHidden = max(0, allBooks.count - epubBooks.count)
                let loadedCollections = try listCollections()
                let loadedSmart = (try? listSmartCollections()) ?? []
                let loadedTags = try listTags()
                let loadedHistory = ((try? listRecentReadingHistory(limit: 200)) ?? [])
                    .filter { $0.book.format == .epub }
                let loadedStats = try? getReadingStatistics()
                let loadedAdvanced = try? getAdvancedReadingStatistics()

                var colCounts: [String: Int] = [:]
                for col in overlay.visibleCollections(from: loadedCollections) {
                    colCounts[col.id] = (try? listBooksInCollection(collectionId: col.id).filter { $0.format == .epub }.count) ?? 0
                }

                var smartCounts: [String: Int] = [:]
                for rule in loadedSmart {
                    smartCounts[rule.id] = (try? evaluateSmartCollection(collectionId: rule.id).filter { $0.format == .epub }.count) ?? 0
                }

                let loadedCollectionBooks: [BookRecord]
                if let selectedCollectionID {
                    loadedCollectionBooks = ((try? listBooksInCollection(collectionId: selectedCollectionID)) ?? [])
                        .filter { $0.format == .epub }
                } else {
                    loadedCollectionBooks = []
                }

                let loadedSmartBooks: [BookRecord]
                if let selectedSmartID {
                    loadedSmartBooks = ((try? evaluateSmartCollection(collectionId: selectedSmartID)) ?? [])
                        .filter { $0.format == .epub }
                } else {
                    loadedSmartBooks = []
                }

                DispatchQueue.main.async {
                    guard self.refreshGeneration == generation else { return }
                    self.books = epubBooks
                    self.legacyHiddenBooksCount = legacyHidden
                    self.collections = loadedCollections
                    self.smartCollections = loadedSmart
                    self.tags = loadedTags
                    self.readingHistory = loadedHistory
                    self.readingStats = loadedStats
                    self.advancedStats = loadedAdvanced
                    self.collectionBookCounts = colCounts
                    self.smartCollectionCounts = smartCounts
                    if selectedCollectionID == self.selectedCollection?.id {
                        self.collectionBooks = loadedCollectionBooks
                    }
                    if selectedSmartID == self.selectedSmartCollection?.id {
                        self.smartCollectionBooks = loadedSmartBooks
                    }
                    self.restoreSecurityScopedAccess(for: epubBooks)
                    self.hydrateRemainingReadingProgress(books: epubBooks, initialHistory: loadedHistory)
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.refreshGeneration == generation else { return }
                    self.errorMessage = MoonReaderErrorFormatter.message(for: error)
                }
            }
        }
    }

    /// Hydrates progress and extra reading-history entries for any books beyond
    /// Rust's 200-row `list_recent_reading_history` page without capping the library.
    private func hydrateRemainingReadingProgress(books: [BookRecord], initialHistory: [ReadingHistoryEntry]) {
        let knownIDs = Set(initialHistory.map(\.book.id))
        let remaining = books.filter { !knownIDs.contains($0.id) }
        guard !remaining.isEmpty else {
            hydratedProgressByBookID = [:]
            return
        }

        let generation = UUID()
        hydrationGeneration = generation
        DispatchQueue.global(qos: .utility).async {
            var discoveredProgress: [String: Double] = [:]
            var extraEntries: [ReadingHistoryEntry] = []

            for book in remaining {
                if let pos = try? getReadingPosition(bookId: book.id), pos.scrollFraction > 0 {
                    discoveredProgress[book.id] = pos.scrollFraction
                    extraEntries.append(
                        ReadingHistoryEntry(
                            book: book,
                            lastReadAt: pos.updatedAt,
                            totalSeconds: 0,
                            sessionCount: 1,
                            progressFraction: pos.scrollFraction,
                            chapterHref: pos.chapterHref,
                            spineIndex: pos.spineIndex
                        )
                    )
                }
            }

            let sortedExtras = extraEntries.sorted { $0.lastReadAt > $1.lastReadAt }
            DispatchQueue.main.async {
                guard self.hydrationGeneration == generation else { return }
                self.hydratedProgressByBookID = discoveredProgress
                if !sortedExtras.isEmpty {
                    let existing = Set(self.readingHistory.map(\.book.id))
                    let merged = self.readingHistory + sortedExtras.filter { !existing.contains($0.book.id) }
                    self.readingHistory = merged.sorted { $0.lastReadAt > $1.lastReadAt }
                }
            }
        }
    }

    /// Resolve persisted bookmarks on launch and refresh stale bookmark data.
    private func restoreSecurityScopedAccess(for books: [BookRecord]) {
        let warnings = SecurityScopedBookmarkStore.shared.restoreAccess(for: books)
        if let firstWarning = warnings.first {
            errorMessage = firstWarning
        }
    }

    private func removeBook(_ book: BookRecord) {
        do {
            SecurityScopedBookmarkStore.shared.releaseAccess(forBookID: book.id)
            try MoonReaderCore.removeBook(bookId: book.id)
            if selectedBookID == book.id { selectedBookID = nil }
            refreshLibrary()
        } catch {
            errorMessage = MoonReaderErrorFormatter.message(for: error)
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
        case .collections: "Collections"
        case .smartCollections: "Smart Collections"
        case .catalogs: "Online Catalogs"
        case .statistics: "Statistics"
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

    var supportsSearch: Bool {
        switch self {
        case .library, .recent, .finished, .collections, .smartCollections:
            return true
        case .catalogs, .statistics, .settings:
            return false
        }
    }

    var showsImportButton: Bool {
        switch self {
        case .library, .recent, .finished, .collections, .smartCollections:
            return true
        case .catalogs, .statistics, .settings:
            return false
        }
    }

    var searchPrompt: String {
        switch self {
        case .collections:
            return "Filter collections or books"
        case .smartCollections:
            return "Filter smart rules or books"
        default:
            return "Search books or authors"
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
