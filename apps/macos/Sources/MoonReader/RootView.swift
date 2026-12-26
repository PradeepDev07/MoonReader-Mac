import AppKit
import MoonReaderCore
import SwiftUI
import UniformTypeIdentifiers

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
                EmptyStateView(title: "No recent books", systemImage: "clock")
            case .collections:
                collectionsContent
            case .settings:
                CoreInfoView(info: coreInfo)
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
                        ForEach(["EPUB", "PDF", "TXT", "Markdown", "HTML"], id: \.self) { format in
                            Text(format).tag(format)
                        }
                    }
                    .frame(maxWidth: 160)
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
                                Text("\(book.format.displayName) · \(ByteCountFormatter.string(fromByteCount: Int64(book.fileSize), countStyle: .file))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                        .contextMenu {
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
            }
            if let selectedCollection {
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
                        }
                        .contextMenu {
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
            } else if collections.isEmpty {
                EmptyStateView(
                    title: "No collections yet",
                    systemImage: "square.grid.2x2",
                    message: "Create collections to organise your reading library."
                )
            } else {
                List(collections, id: \.id) { collection in
                    Button {
                        selectedCollection = collection
                        refreshSelectedCollection()
                    } label: {
                        Label(collection.name, systemImage: "folder")
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.inset)
            }
            Spacer()
        }
        .padding()
        .navigationTitle(selectedCollection?.name ?? "Collections")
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

    @MainActor
    private func importBooks() {
        let panel = NSOpenPanel()
        panel.title = "Import Books"
        panel.message = "Choose EPUB, PDF, text, Markdown or HTML files."
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ["epub", "pdf", "txt", "md", "markdown", "html", "htm"]
            .compactMap { UTType(filenameExtension: $0, conformingTo: .item) }

        guard panel.runModal() == .OK else { return }

        var failures: [String] = []
        for url in panel.urls {
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer {
                if hasAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            do {
                let book = try importBook(filePath: url.path)
                let bookmark = try url.bookmarkData(
                    options: [.withSecurityScope],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                try storeBookmark(bookId: book.id, bookmarkData: bookmark.base64EncodedString())
            } catch {
                failures.append("\(url.lastPathComponent): \(error)")
            }
        }

        refreshLibrary()
        if !failures.isEmpty {
            errorMessage = failures.joined(separator: "\n")
        }
    }

    private func refreshLibrary() {
        do {
            books = try listBooks()
            collections = try listCollections()
            tags = try listTags()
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
        case .text, .markdown, .html: "doc.text"
        }
    }
}

private extension BookFormat {
    var displayName: String {
        switch self {
        case .epub: "EPUB"
        case .pdf: "PDF"
        case .text: "TXT"
        case .markdown: "Markdown"
        case .html: "HTML"
        }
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
    }
}

private struct CoreInfoView: View {
    let info: AppInfo

    var body: some View {
        Form {
            Section("Application") {
                LabeledContent("Name", value: info.name)
                LabeledContent("Version", value: info.version)
                LabeledContent("Platform", value: info.platform)
            }

            Section {
                Label("Rust core connected", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        }
        .formStyle(.grouped)
        .padding()
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Settings")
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
    case settings

    var title: String {
        switch self {
        case .library: "Library"
        case .recent: "Recently Read"
        case .collections: "Collections"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .library: "books.vertical"
        case .recent: "clock"
        case .collections: "square.grid.2x2"
        case .settings: "gearshape"
        }
    }
}