import MoonReaderCore
import SwiftUI

enum LibraryViewMode: String, CaseIterable, Identifiable {
    case grid = "Grid"
    case list = "List"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .list: "list.bullet"
        }
    }
}

enum LibrarySortOption: String, CaseIterable, Identifiable {
    case recentlyAdded = "Recently Added"
    case title = "Title"
    case author = "Author"
    case fileSize = "File Size"

    var id: String { rawValue }
}

struct AllBooksView: View {
    let books: [BookRecord]
    let collections: [CollectionRecord]
    let progressByBookID: [String: Double]
    @Binding var searchText: String
    @Binding var sortOption: LibrarySortOption
    @Binding var formatFilter: String
    @Binding var viewMode: LibraryViewMode
    @Binding var selectedBookID: String?

    let onImport: () -> Void
    let onOpenBook: (BookRecord) -> Void
    var onOpenInNewWindow: ((BookRecord) -> Void)? = nil
    let onAddToCollection: (BookRecord, CollectionRecord) -> Void
    let onManageTags: (BookRecord) -> Void
    let onRemoveBook: (BookRecord) -> Void

    private var filteredAndSortedBooks: [BookRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = books.filter { book in
            let matchesFormat = formatFilter == "All Formats" || book.format.displayName == formatFilter
            if !matchesFormat { return false }
            if query.isEmpty { return true }
            let inTitle = book.title.localizedCaseInsensitiveContains(query)
            let inAuthor = book.author?.localizedCaseInsensitiveContains(query) ?? false
            let inFormat = book.format.displayName.localizedCaseInsensitiveContains(query)
            return inTitle || inAuthor || inFormat
        }
        switch sortOption {
        case .title:
            return filtered.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .author:
            return filtered.sorted {
                ($0.author ?? "zzz").localizedCaseInsensitiveCompare($1.author ?? "zzz") == .orderedAscending
            }
        case .fileSize:
            return filtered.sorted { $0.fileSize > $1.fileSize }
        case .recentlyAdded:
            return filtered.sorted { $0.importedAt > $1.importedAt }
        }
    }

    private var hasActiveFilter: Bool {
        formatFilter != "All Formats" || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Group {
            if books.isEmpty {
                MoonReaderEmptyState(
                    title: "Your Library Is Empty",
                    systemImage: "books.vertical",
                    message: "Import EPUB, PDF, CBZ, Markdown, HTML, TXT, FB2, RTF, DOCX, or ODT books to start building your offline library.",
                    actionTitle: "Import Books…",
                    action: onImport
                )
            } else {
                VStack(spacing: 0) {
                    if hasActiveFilter {
                        activeFilterBar
                        Divider()
                    }

                    if filteredAndSortedBooks.isEmpty {
                        MoonReaderEmptyState(
                            title: "No Matching Books",
                            systemImage: "magnifyingglass",
                            message: "Try adjusting your search term or format filter.",
                            actionTitle: "Clear Filters",
                            action: clearFilters
                        )
                    } else if viewMode == .grid {
                        gridContent(books: filteredAndSortedBooks)
                    } else {
                        listContent(books: filteredAndSortedBooks)
                    }
                }
            }
        }
        .navigationTitle("All Books")
        .navigationSubtitle("\(filteredAndSortedBooks.count) \(filteredAndSortedBooks.count == 1 ? "book" : "books")")
    }

    private var activeFilterBar: some View {
        HStack(spacing: MoonReaderSpacing.sm) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .foregroundStyle(.secondary)
            if formatFilter != "All Formats" {
                Text("Format: \(formatFilter)")
                    .font(MoonReaderTypography.captionMeta)
                    .padding(.horizontal, MoonReaderSpacing.sm)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(MoonReaderColors.badgeSurface))
            }
            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("Search: “\(searchText.trimmingCharacters(in: .whitespacesAndNewlines))”")
                    .font(MoonReaderTypography.captionMeta)
                    .padding(.horizontal, MoonReaderSpacing.sm)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(MoonReaderColors.badgeSurface))
            }
            Spacer()
            Button("Clear") {
                clearFilters()
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
        }
        .padding(.horizontal, MoonReaderSpacing.lg)
        .padding(.vertical, MoonReaderSpacing.xs)
        .background(.bar)
    }

    private func gridContent(books: [BookRecord]) -> some View {
        ScrollView {
            LazyVGrid(
                columns: [
                    GridItem(
                        .adaptive(minimum: MoonReaderMetrics.gridMinColumnWidth, maximum: 192),
                        spacing: MoonReaderSpacing.lg,
                        alignment: .top
                    )
                ],
                spacing: MoonReaderSpacing.lg
            ) {
                ForEach(books, id: \.id) { book in
                    BookGridCard(
                        book: book,
                        progressFraction: progressByBookID[book.id],
                        isSelected: selectedBookID == book.id,
                        onSelect: { selectedBookID = book.id },
                        onOpen: { onOpenBook(book) }
                    )
                    .contextMenu {
                        bookContextMenu(for: book)
                    }
                }
            }
            .padding(MoonReaderSpacing.lg)
        }
        .background(MoonReaderColors.windowBackground)
    }

    private func listContent(books: [BookRecord]) -> some View {
        List(books, id: \.id) { book in
            BookListRow(
                book: book,
                progressFraction: progressByBookID[book.id],
                secondaryDetail: nil,
                isSelected: selectedBookID == book.id,
                actionTitle: "Read",
                onSelect: { selectedBookID = book.id },
                onOpen: { onOpenBook(book) }
            )
            .contextMenu {
                bookContextMenu(for: book)
            }
        }
        .listStyle(.inset)
    }

    @ViewBuilder
    private func bookContextMenu(for book: BookRecord) -> some View {
        Button("Read") {
            onOpenBook(book)
        }
        if let onOpenInNewWindow {
            Button("Open in New Window") {
                onOpenInNewWindow(book)
            }
        }
        Menu("Add to Collection") {
            if collections.isEmpty {
                Text("Create a collection first")
            } else {
                ForEach(collections, id: \.id) { collection in
                    Button(collection.name) {
                        onAddToCollection(book, collection)
                    }
                }
            }
        }
        Button("Manage Tags…") {
            onManageTags(book)
        }
        Divider()
        Button("Remove from Library", role: .destructive) {
            onRemoveBook(book)
        }
    }

    private func clearFilters() {
        searchText = ""
        formatFilter = "All Formats"
    }
}

struct RecentlyReadView: View {
    let entries: [ReadingHistoryEntry]
    @Binding var selectedBookID: String?
    let onOpenBook: (BookRecord) -> Void

    var body: some View {
        Group {
            if entries.isEmpty {
                MoonReaderEmptyState(
                    title: "No Recent Reading",
                    systemImage: "clock",
                    message: "Books you open appear here with your reading progress and time spent."
                )
            } else {
                List(entries, id: \.book.id) { entry in
                    BookListRow(
                        book: entry.book,
                        progressFraction: entry.progressFraction,
                        secondaryDetail: MoonReaderFormatters.readingDuration(seconds: entry.totalSeconds),
                        isSelected: selectedBookID == entry.book.id,
                        actionTitle: "Continue",
                        onSelect: { selectedBookID = entry.book.id },
                        onOpen: { onOpenBook(entry.book) }
                    )
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Recently Read")
        .navigationSubtitle("\(entries.count) \(entries.count == 1 ? "book" : "books")")
    }
}

struct FinishedBooksView: View {
    let entries: [ReadingHistoryEntry]
    @Binding var selectedBookID: String?
    let onOpenBook: (BookRecord) -> Void
    let onBrowseLibrary: () -> Void

    private var finishedEntries: [ReadingHistoryEntry] {
        entries.filter { $0.progressFraction >= 0.99 }
    }

    var body: some View {
        Group {
            if finishedEntries.isEmpty {
                MoonReaderEmptyState(
                    title: "No Finished Books Yet",
                    systemImage: "checkmark.circle",
                    message: "Books you finish reading to the end appear here.",
                    actionTitle: "Browse All Books",
                    action: onBrowseLibrary
                )
            } else {
                List(finishedEntries, id: \.book.id) { entry in
                    BookListRow(
                        book: entry.book,
                        progressFraction: 1.0,
                        secondaryDetail: MoonReaderFormatters.readingDuration(seconds: entry.totalSeconds),
                        isSelected: selectedBookID == entry.book.id,
                        actionTitle: "Read Again",
                        onSelect: { selectedBookID = entry.book.id },
                        onOpen: { onOpenBook(entry.book) }
                    )
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Finished")
        .navigationSubtitle("\(finishedEntries.count) completed")
    }
}
