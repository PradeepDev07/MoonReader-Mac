import AppKit
import MoonReaderCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct ReaderSession: Identifiable {
    let id: String
    let book: BookRecord
}

struct RootView: View {
    @State private var selection: NavigationItem? = .library
    @State private var coreInfo = appInfo()
    @State private var books: [BookRecord] = []
    @State private var collections: [CollectionRecord] = []
    @State private var tags: [TagRecord] = []
    @State private var newTagName = ""
    @State private var selectedBookForTags: BookRecord?
    @State private var selectedBookTagIDs: Set<String> = []
    @State private var isTagSheetPresented = false
    @State private var collectionBooks: [BookRecord] = []
    @State private var selectedCollection: CollectionRecord?
    @State private var newCollectionName = ""
    @State private var scopedURLs: [String: URL] = [:]
    @State private var errorMessage: String?
    @State private var sortOption = "Recently Added"
    @State private var formatFilter = "All Formats"
    @State private var isImporting = false
    @State private var importCompleted = 0
    @State private var importTotal = 0
    @State private var currentImportDetail = ""
    @State private var importCancellation: ImportCancellation?
    @State private var activeReaderSession: ReaderSession?
    @State private var readingHistory: [ReadingHistoryEntry] = []
    @State private var readingStats: ReadingStatistics?
    @State private var advancedStats: AdvancedReadingStats?
    @State private var smartCollections: [SmartCollectionRule] = []
    @State private var selectedSmartCollection: SmartCollectionRule?
    @State private var smartCollectionBooks: [BookRecord] = []
    @State private var isDuplicateSheetPresented = false
    @State private var isBulkEditPresented = false
    @State private var isSmartCollectionEditorPresented = false

    var body: some View {
        NavigationSplitView {
            List(NavigationItem.allCases, id: \.self, selection: $selection) { item in
                Label(item.title, systemImage: item.symbol)
                    .tag(item)
            }
            .navigationTitle("MoonReader")
        } detail: {
            switch selection ?? .library {
            case .library:
                libraryContent
            case .recent:
                recentReadingContent
            case .collections:
                collectionsContent
            case .catalogs:
                CatalogBrowserView(onImported: refreshLibrary)
            case .settings:
                CoreInfoView(info: coreInfo, onLibraryMutated: refreshLibrary)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: importBooks) {
                    Label("Import Books", systemImage: "plus")
                }
                .help("Import EPUB, PDF, TXT, Markdown or HTML files.")
            }
        }
        .onAppear(perform: refreshLibrary)
        .alert("Library Error", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "An unknown error occurred.")
        }
        .sheet(isPresented: $isTagSheetPresented) {
            tagManagementSheet
        }
        .sheet(isPresented: $isDuplicateSheetPresented) {
            DuplicateManagerSheet(onMerged: refreshLibrary)
        }
        .sheet(isPresented: $isBulkEditPresented) {
            BulkEditMetadataSheet(
                books: displayedBooks,
                tags: tags,
                collections: collections,
                onSaved: refreshLibrary
            )
        }
        .sheet(isPresented: $isSmartCollectionEditorPresented) {
            SmartCollectionEditorSheet(tags: tags, onCreated: refreshLibrary)
        }
        .sheet(item: $activeReaderSession, onDismiss: refreshLibrary) { session in
            let book = session.book
            NavigationStack {
                switch book.format {
                case .epub:
                    EPUBReaderScreen(book: book)
                case .pdf:
                    PDFReaderScreen(book: book)
                case .cbz:
                    CBZReaderScreen(book: book)
                case .text, .markdown, .html, .fb2, .rtf, .docx, .odt:
                    DocumentReaderScreen(book: book)
                }
            }
            .frame(minWidth: 920, idealWidth: 1120, minHeight: 620, idealHeight: 760)
        }
        .safeAreaInset(edge: .bottom) {
            if isImporting {
                importProgressView
            }
        }
    }

    @ViewBuilder
    private var libraryContent: some View {
        if books.isEmpty {
            EmptyStateView(
                title: "Your library is empty",
                systemImage: "books.vertical",
                message: "Import EPUB, PDF, TXT, Markdown or HTML books to get started."
            )
        } else {
            VStack(spacing: 0) {
                HStack {
                    Picker("Sort", selection: $sortOption) {
                        Text("Recently Added").tag("Recently Added")
                        Text("Title").tag("Title")
                        Text("File Size").tag("File Size")
                    }
                    .frame(maxWidth: 190)
                    Picker("Format", selection: $formatFilter) {
                        Text("All Formats").tag("All Formats")
                        ForEach(["EPUB", "PDF", "TXT", "Markdown", "HTML", "CBZ", "FB2", "RTF", "DOCX", "ODT"], id: \.self) { format in
                            Text(format).tag(format)
                        }
                    }
                    .frame(maxWidth: 160)
                    Button("Duplicates…") {
                        isDuplicateSheetPresented = true
                    }
                    .controlSize(.small)
                    Button("Bulk Edit…") {
                        isBulkEditPresented = true
                    }
                    .controlSize(.small)
                    Spacer()
                    Text("\(displayedBooks.count) books")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding([.horizontal, .top])
                if displayedBooks.isEmpty {
                    EmptyStateView(
                        title: "No matching books",
                        systemImage: "line.3.horizontal.decrease",
                        message: "Try changing the format filter."
                    )
                } else {
                    List(displayedBooks, id: \.id) { book in
                        HStack(spacing: 12) {
                            BookCoverView(
                                path: book.coverPath,
                                fallbackSymbol: symbol(for: book.format)
                            )

                            VStack(alignment: .leading, spacing: 4) {
                                Text(book.title)
                                    .font(.headline)
                                Text("\(book.author.map { $0 + " · " } ?? "")\(book.format.displayName) · \(ByteCountFormatter.string(fromByteCount: Int64(book.fileSize), countStyle: .file))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Read") {
                                openBook(book)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(book.title), \(book.format.displayName)")
                        .accessibilityHint("Double-click or press Read to open reader, or open context menu for actions.")
                        .onTapGesture(count: 2) {
                            openBook(book)
                        }
                        .contextMenu {
                            Button("Read") {
                                openBook(book)
                            }
                            Menu("Add to Collection") {
                                if collections.isEmpty {
                                    Text("Create a collection first")
                                } else {
                                    ForEach(collections, id: \.id) { collection in
                                        Button(collection.name) {
                                            add(book, to: collection)
                                        }
                                    }
                                }
                            }
                            Button("Manage Tags…") {
                                openTagManager(for: book)
                            }
                            Button("Remove from Library", role: .destructive) {
                                removeBook(book)
                            }
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .navigationTitle("Library (\(books.count))")
        }
    }

    @ViewBuilder
    private var recentReadingContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let stats = readingStats {
                HStack(spacing: 12) {
                    StatCardView(
                        title: "Total Reading",
                        value: MoonReaderFormatters.readingDuration(seconds: stats.totalReadingSeconds),
                        symbol: "clock"
                    )
                    StatCardView(
                        title: "Today",
                        value: MoonReaderFormatters.readingDuration(seconds: stats.todayReadingSeconds),
                        symbol: "sun.max"
                    )
                    StatCardView(
                        title: "Streak",
                        value: "\(stats.activeDaysStreak)d",
                        symbol: "flame"
                    )
                    StatCardView(
                        title: "Books Started",
                        value: "\(stats.booksStarted)",
                        symbol: "book.closed"
                    )
                }
                .padding(.horizontal)
                .padding(.top)
            }

            if let advancedStats {
                AdvancedStatsPanel(stats: advancedStats)
                    .padding(.horizontal)
            }

            if readingHistory.isEmpty {
                EmptyStateView(
                    title: "No recent books",
                    systemImage: "clock",
                    message: "Open a book from your library to track reading progress and history."
                )
            } else {
                List(readingHistory, id: \.book.id) { entry in
                    HStack(spacing: 12) {
                        BookCoverView(
                            path: entry.book.coverPath,
                            fallbackSymbol: symbol(for: entry.book.format)
                        )
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.book.title)
                                .font(.headline)
                            HStack(spacing: 8) {
                                ProgressView(value: entry.progressFraction)
                                    .frame(width: 110)
                                Text("\(Int((entry.progressFraction * 100).rounded()))%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text("· \(MoonReaderFormatters.readingDuration(seconds: entry.totalSeconds))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Continue") {
                            openBook(entry.book)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Recently Read")
    }

    private var displayedBooks: [BookRecord] {
        var result = books.filter { book in
            formatFilter == "All Formats" || book.format.displayName == formatFilter
        }
        switch sortOption {
        case "Title":
            result.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case "File Size":
            result.sort { $0.fileSize > $1.fileSize }
        default:
            result.sort { $0.importedAt > $1.importedAt }
        }
        return result
    }

    private var tagManagementSheet: some View {
        NavigationStack {
            Form {
                Section("Tags for \(selectedBookForTags?.title ?? "Book")") {
                    if tags.isEmpty {
                        Text("Create a tag below to get started.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(tags, id: \.id) { tag in
                            Toggle(tag.name, isOn: Binding(
                                get: { selectedBookTagIDs.contains(tag.id) },
                                set: { updateTagAssignment($0, tag: tag) }
                            ))
                        }
                    }
                }
                Section("Create Tag") {
                    HStack {
                        TextField("Tag name", text: $newTagName)
                        Button("Add") {
                            createTagFromInput()
                        }
                        .disabled(newTagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .navigationTitle("Manage Tags")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { isTagSheetPresented = false }
                }
            }
        }
        .frame(minWidth: 360, minHeight: 420)
    }

    private func openTagManager(for book: BookRecord) {
        do {
            selectedBookForTags = book
            tags = try listTags()
            selectedBookTagIDs = Set(try listTagsForBook(bookId: book.id).map(\.id))
            isTagSheetPresented = true
        } catch {
            errorMessage = "Could not load tags: \(error)"
        }
    }

    private func updateTagAssignment(_ isAssigned: Bool, tag: TagRecord) {
        guard let book = selectedBookForTags else { return }
        do {
            if isAssigned {
                try addTagToBook(bookId: book.id, tagId: tag.id)
                selectedBookTagIDs.insert(tag.id)
            } else {
                try removeTagFromBook(bookId: book.id, tagId: tag.id)
                selectedBookTagIDs.remove(tag.id)
            }
        } catch {
            errorMessage = "Could not update book tags: \(error)"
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
            errorMessage = "Could not create tag: \(error)"
        }
    }

    private var collectionsContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                if selectedCollection != nil {
                    Button {
                        selectedCollection = nil
                        collectionBooks = []
                    } label: {
                        Label("All Collections", systemImage: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                }
                TextField("New collection name", text: $newCollectionName)
                    .textFieldStyle(.roundedBorder)
                Button("Create") {
                    createCollectionFromInput()
                }
                .disabled(newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("New Smart Rule…") {
                    isSmartCollectionEditorPresented = true
                }
            }
            if let selectedSmart = selectedSmartCollection {
                HStack {
                    Button {
                        selectedSmartCollection = nil
                        smartCollectionBooks = []
                    } label: {
                        Label("All Collections", systemImage: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                    Button("Delete Smart Rule", role: .destructive) {
                        try? deleteSmartCollection(collectionId: selectedSmart.id)
                        selectedSmartCollection = nil
                        refreshLibrary()
                    }
                    .controlSize(.small)
                }
                if smartCollectionBooks.isEmpty {
                    EmptyStateView(
                        title: "No books match this rule",
                        systemImage: "sparkles",
                        message: "Adjust the smart collection criteria or import matching books."
                    )
                } else {
                    List(smartCollectionBooks, id: \.id) { book in
                        HStack {
                            Image(systemName: symbol(for: book.format))
                                .foregroundStyle(.secondary)
                            Text(book.title).font(.headline)
                            Spacer()
                            Text(book.format.displayName).font(.caption).foregroundStyle(.secondary)
                            Button("Read") {
                                openBook(book)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) {
                            openBook(book)
                        }
                    }
                    .listStyle(.inset)
                }
            } else if let selectedCollection {
                if collectionBooks.isEmpty {
                    EmptyStateView(
                        title: "This collection is empty",
                        systemImage: "books.vertical",
                        message: "Add books from the Library using each book's context menu."
                    )
                } else {
                    List(collectionBooks, id: \.id) { book in
                        HStack {
                            Image(systemName: symbol(for: book.format))
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading) {
                                Text(book.title).font(.headline)
                                Text(book.format.displayName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Read") {
                                openBook(book)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) {
                            openBook(book)
                        }
                        .contextMenu {
                            Button("Read") {
                                openBook(book)
                            }
                            Button("Remove from Collection", role: .destructive) {
                                do {
                                    try removeBookFromCollection(bookId: book.id, collectionId: selectedCollection.id)
                                    refreshSelectedCollection()
                                } catch {
                                    errorMessage = "Could not remove book from collection: \(error)"
                                }
                            }
                        }
                    }
                    .listStyle(.inset)
                }
            } else if collections.isEmpty && smartCollections.isEmpty {
                EmptyStateView(
                    title: "No collections yet",
                    systemImage: "square.grid.2x2",
                    message: "Create collections or smart rules to organise your reading library."
                )
            } else {
                List {
                    if !smartCollections.isEmpty {
                        Section("Smart Collections") {
                            ForEach(smartCollections, id: \.id) { rule in
                                Button {
                                    selectedSmartCollection = rule
                                    smartCollectionBooks = (try? evaluateSmartCollection(collectionId: rule.id)) ?? []
                                } label: {
                                    Label(rule.name, systemImage: "sparkles")
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    if !collections.isEmpty {
                        Section("Collections") {
                            ForEach(collections, id: \.id) { collection in
                                Button {
                                    selectedCollection = collection
                                    refreshSelectedCollection()
                                } label: {
                                    Label(collection.name, systemImage: "folder")
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
            Spacer()
        }
        .padding()
        .navigationTitle(selectedCollection?.name ?? "Collections")
    }

    private func openBook(_ book: BookRecord) {
        activeReaderSession = ReaderSession(
            id: "\(book.id)-\(UUID().uuidString)",
            book: book
        )
    }

    private func add(_ book: BookRecord, to collection: CollectionRecord) {
        do {
            try addBookToCollection(bookId: book.id, collectionId: collection.id)
            if selectedCollection?.id == collection.id {
                refreshSelectedCollection()
            }
        } catch {
            errorMessage = "Could not add book to collection: \(error)"
        }
    }

    private func refreshSelectedCollection() {
        guard let selectedCollection else { return }
        do {
            collectionBooks = try listBooksInCollection(collectionId: selectedCollection.id)
        } catch {
            errorMessage = "Could not load collection: \(error)"
        }
    }

    private func createCollectionFromInput() {
        let name = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do {
            _ = try createCollection(name: name)
            newCollectionName = ""
            refreshLibrary()
        } catch {
            errorMessage = "Could not create collection: \(error)"
        }
    }

    private var importProgressView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ProgressView(value: Double(importCompleted), total: Double(max(importTotal, 1)))
                    .progressViewStyle(.linear)
                Text("\(importCompleted)/\(importTotal)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Text(currentImportDetail)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Cancel after current file", role: .cancel) {
                    importCancellation?.cancel()
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    @MainActor
    private func importBooks() {
        guard !isImporting else { return }
        let panel = NSOpenPanel()
        panel.title = "Import Books"
        panel.message = "Choose EPUB, PDF, CBZ, FB2, RTF, DOCX, ODT, TXT, Markdown or HTML files."
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [
            "epub", "pdf", "txt", "md", "markdown", "html", "htm", "cbz", "fb2", "rtf", "docx", "odt"
        ]
            .compactMap { UTType(filenameExtension: $0, conformingTo: .item) }

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        let urls = panel.urls
        let cancellation = ImportCancellation()
        importCancellation = cancellation
        isImporting = true
        importCompleted = 0
        importTotal = urls.count
        currentImportDetail = "Preparing import…"

        // File hashing and EPUB inspection run away from the main thread. The Rust
        // importer streams the source file in fixed-size chunks instead of loading
        // the entire document into memory.
        DispatchQueue.global(qos: .userInitiated).async { [urls, cancellation] in
            var failures: [String] = []
            var completed = 0
            var wasCancelled = false

            for url in urls {
                if cancellation.isCancelled {
                    wasCancelled = true
                    break
                }

                let hasAccess = url.startAccessingSecurityScopedResource()
                defer {
                    if hasAccess {
                        url.stopAccessingSecurityScopedResource()
                    }
                }

                let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let sizeLabel = ByteCountFormatter.string(
                    fromByteCount: Int64(fileSize),
                    countStyle: .file
                )
                let detail = fileSize >= 100 * 1024 * 1024
                    ? "\(url.lastPathComponent) · \(sizeLabel) · large file, hashing in background"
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
                    failures.append("\(url.lastPathComponent): \(error)")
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
                errorMessage = "Could not restore access to \(book.title): \(error)"
            }
        }
    }

    private func removeBook(_ book: BookRecord) {
        do {
            if let url = scopedURLs.removeValue(forKey: book.id) {
                url.stopAccessingSecurityScopedResource()
            }
            try MoonReaderCore.removeBook(bookId: book.id)
            refreshLibrary()
        } catch {
            errorMessage = String(describing: error)
        }
    }

    private func symbol(for format: BookFormat) -> String {
        switch format {
        case .epub: "book"
        case .pdf: "doc.richtext"
        case .cbz: "photo.on.rectangle"
        case .text, .markdown, .html, .fb2, .rtf, .docx, .odt: "doc.text"
        }
    }
}

extension BookFormat {
    var displayName: String {
        switch self {
        case .epub: "EPUB"
        case .pdf: "PDF"
        case .text: "TXT"
        case .markdown: "Markdown"
        case .html: "HTML"
        case .cbz: "CBZ"
        case .fb2: "FB2"
        case .rtf: "RTF"
        case .docx: "DOCX"
        case .odt: "ODT"
        }
    }
}

private struct StatCardView: View {
    let title: String
    let value: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

enum MoonReaderFormatters {
    static func readingDuration(seconds: UInt64) -> String {
        if seconds < 60 {
            return "\(seconds)s"
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return "\(minutes)m"
        }
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        return remainingMinutes == 0 ? "\(hours)h" : "\(hours)h \(remainingMinutes)m"
    }
}

private struct BookCoverView: View {
    let path: String?
    let fallbackSymbol: String

    var body: some View {
        Group {
            if let path, let image = NSImage(contentsOfFile: path) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: fallbackSymbol)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
        }
        .frame(width: 40, height: 56)
        .background(.quaternary)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .accessibilityHidden(true)
    }
}

private struct AdvancedStatsPanel: View {
    let stats: AdvancedReadingStats

    private var maxDailySeconds: UInt64 {
        max(1, stats.last14Days.map(\.totalSeconds).max() ?? 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                Text("Avg session: \(MoonReaderFormatters.readingDuration(seconds: stats.averageSessionSeconds))")
                Text("Longest: \(MoonReaderFormatters.readingDuration(seconds: stats.longestSessionSeconds))")
                Text("Completed: \(stats.summary.booksCompleted)")
                Spacer()
                ForEach(stats.byFormat.prefix(4), id: \.format) { item in
                    Text("\(item.format.displayName): \(item.booksCount)")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)

            HStack(alignment: .bottom, spacing: 6) {
                ForEach(stats.last14Days, id: \.dayEpoch) { bucket in
                    let height = max(4, CGFloat(bucket.totalSeconds) / CGFloat(maxDailySeconds) * 44)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(bucket.totalSeconds > 0 ? Color.accentColor : Color.secondary.opacity(0.2))
                        .frame(height: height)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("Reading \(MoonReaderFormatters.readingDuration(seconds: bucket.totalSeconds))")
                }
            }
            .frame(height: 48, alignment: .bottom)
        }
        .padding(12)
        .background(.quaternary.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

private struct CoreInfoView: View {
    let info: AppInfo
    let onLibraryMutated: () -> Void
    @StateObject private var translationSettings = TranslationSettingsStore()
    @StateObject private var catalogSettings = CatalogNetworkSettingsStore()
    @State private var backupStatusMessage: String?
    @State private var integrityReport: LibraryIntegrityReport?
    @State private var pendingRestoreURL: URL?
    @State private var isRestoreConfirmPresented = false

    var body: some View {
        Form {
            Section("Application") {
                LabeledContent("Name", value: info.name)
                LabeledContent("Version", value: info.version)
                LabeledContent("Platform", value: info.platform)
            }

            Section("Backup & Recovery") {
                HStack(spacing: 12) {
                    Button("Create Backup (.mrbackup)…") {
                        createBackup()
                    }
                    .accessibilityHint("Saves a checksummed SQLite snapshot and cover cache archive.")

                    Button("Restore from Backup…") {
                        chooseBackupForRestore()
                    }
                    .accessibilityHint("Validates and restores a MoonReader backup after creating a safety snapshot.")

                    Button("Verify Integrity") {
                        runIntegrityCheck()
                    }
                    .accessibilityHint("Checks SQLite integrity and verifies imported book paths.")
                }

                if let backupStatusMessage {
                    Text(backupStatusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let report = integrityReport {
                    LabeledContent(
                        "Database Check",
                        value: report.databaseOk ? "Healthy (\(report.totalBooks) books)" : report.integrityMessage
                    )
                    if !report.missingBooks.isEmpty {
                        ForEach(report.missingBooks, id: \.bookId) { missing in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(missing.title).font(.subheadline)
                                    Text(missing.expectedPath)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Button("Locate File…") {
                                    relinkMissingBook(missing)
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }

            Section("Online Catalogs (OPDS / Calibre)") {
                Toggle(
                    "Allow explicit OPDS and Calibre network requests",
                    isOn: $catalogSettings.isExplicitNetworkEnabled
                )
                Text("Disabled by default. Requests run only when you connect or import a book.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Optional Translation Network") {
                Toggle(
                    "Allow explicit translation requests",
                    isOn: $translationSettings.isExplicitNetworkEnabled
                )
                TextField(
                    "Translation endpoint URL (e.g. http://localhost:5000/translate)",
                    text: $translationSettings.endpointURLString
                )
                Text("Disabled by default. Reading, search, and macOS Dictionary lookup remain 100% offline.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Label("Rust core connected", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        }
        .formStyle(.grouped)
        .padding()
        .frame(maxWidth: 600)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Settings")
        .confirmationDialog(
            "Restore Library Backup?",
            isPresented: $isRestoreConfirmPresented,
            titleVisibility: .visible
        ) {
            Button("Restore Backup", role: .destructive) {
                performConfirmedRestore()
            }
            Button("Cancel", role: .cancel) {
                pendingRestoreURL = nil
            }
        } message: {
            Text("MoonReader will save a pre-restore safety copy of your current database before restoring.")
        }
    }

    private func createBackup() {
        let panel = NSSavePanel()
        panel.title = "Create Library Backup"
        panel.nameFieldStringValue = "MoonReader-Backup.mrbackup"
        panel.allowedContentTypes = [UTType(filenameExtension: "mrbackup") ?? .zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let summary = try createLibraryBackup(destinationPath: url.path)
            backupStatusMessage = "Backed up \(summary.bookCount) books and \(summary.coverCount) covers (BLAKE3: \(summary.databaseBlake3.prefix(12))…)."
        } catch {
            backupStatusMessage = "Backup failed: \(error)"
        }
    }

    private func chooseBackupForRestore() {
        let panel = NSOpenPanel()
        panel.title = "Restore Library Backup"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "mrbackup") ?? .zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        pendingRestoreURL = url
        isRestoreConfirmPresented = true
    }

    private func performConfirmedRestore() {
        guard let url = pendingRestoreURL else { return }
        pendingRestoreURL = nil
        do {
            let summary = try restoreLibraryBackup(archivePath: url.path)
            backupStatusMessage = "Restored \(summary.bookCount) books and \(summary.coverCount) covers. A pre-restore safety copy was saved."
            runIntegrityCheck()
            onLibraryMutated()
        } catch {
            backupStatusMessage = "Restore failed: \(error)"
        }
    }

    private func runIntegrityCheck() {
        do {
            integrityReport = try verifyLibraryIntegrity()
        } catch {
            backupStatusMessage = "Integrity check failed: \(error)"
        }
    }

    private func relinkMissingBook(_ missing: MissingBookEntry) {
        let panel = NSOpenPanel()
        panel.title = "Locate “\(missing.title)”"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let updated = try relinkBookFile(bookId: missing.bookId, newFilePath: url.path)
            if let bookmark = try? url.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) {
                try? storeBookmark(bookId: updated.id, bookmarkData: bookmark.base64EncodedString())
            }
            runIntegrityCheck()
            onLibraryMutated()
        } catch {
            backupStatusMessage = "Relink failed: \(error)"
        }
    }
}

private struct EmptyStateView: View {
    let title: String
    let systemImage: String
    var message: String? = nil

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 40, weight: .regular))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Text(title)
                .font(.title2)
                .fontWeight(.semibold)

            if let message {
                Text(message)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }
}

enum NavigationItem: String, CaseIterable {
    case library
    case recent
    case collections
    case catalogs
    case settings

    var title: String {
        switch self {
        case .library: "Library"
        case .recent: "Recently Read"
        case .collections: "Collections"
        case .catalogs: "Online Catalogs"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .library: "books.vertical"
        case .recent: "clock"
        case .collections: "square.grid.2x2"
        case .catalogs: "globe"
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
