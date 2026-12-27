import MoonReaderCore
import SwiftUI

struct BookContextMenuContent: View {
    let book: BookRecord
    let collections: [CollectionRecord]
    let collectionOverlay: UserCollectionOverlayStore
    let onOpenBook: (BookRecord) -> Void
    var onOpenInNewWindow: ((BookRecord) -> Void)? = nil
    let onAddToCollection: (BookRecord, CollectionRecord) -> Void
    var onRemoveFromCurrentCollection: ((BookRecord) -> Void)? = nil
    let onManageTags: (BookRecord) -> Void
    let onRemoveBook: (BookRecord) -> Void

    private var visibleCollections: [CollectionRecord] {
        collectionOverlay.visibleCollections(from: collections)
    }

    var body: some View {
        Button("Read") {
            onOpenBook(book)
        }
        if let onOpenInNewWindow {
            Button("Open in New Window") {
                onOpenInNewWindow(book)
            }
        }
        Divider()
        Menu("Add to Collection") {
            if visibleCollections.isEmpty {
                Text("No collections yet")
            } else {
                ForEach(visibleCollections, id: \.id) { collection in
                    Button(collectionOverlay.displayName(for: collection)) {
                        onAddToCollection(book, collection)
                    }
                }
            }
        }
        if let onRemoveFromCurrentCollection {
            Button("Remove from Collection") {
                onRemoveFromCurrentCollection(book)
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
}

struct AllBooksView: View {
    let books: [BookRecord]
    let collections: [CollectionRecord]
    let progressByBookID: [String: Double]
    @Binding var searchText: String
    @Binding var sortOption: LibrarySortOption
    @Binding var statusFilter: LibraryStatusFilter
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
            let progress = progressByBookID[book.id] ?? 0
            switch statusFilter {
            case .all:
                break
            case .unread:
                if progress > 0.001 { return false }
            case .inProgress:
                if progress <= 0.001 || MoonReaderFormatters.isFinished(progressFraction: progress) { return false }
            case .finished:
                if !MoonReaderFormatters.isFinished(progressFraction: progress) { return false }
            }
            if query.isEmpty { return true }
            let inTitle = book.title.localizedCaseInsensitiveContains(query)
            let inAuthor = book.author?.localizedCaseInsensitiveContains(query) ?? false
            let inPublisher = book.publisher?.localizedCaseInsensitiveContains(query) ?? false
            return inTitle || inAuthor || inPublisher
        }

        switch sortOption {
        case .title:
            return filtered.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .author:
            return filtered.sorted {
                ($0.author ?? "zzz").localizedCaseInsensitiveCompare($1.author ?? "zzz") == .orderedAscending
            }
        case .progress:
            return filtered.sorted {
                (progressByBookID[$0.id] ?? 0) > (progressByBookID[$1.id] ?? 0)
            }
        case .recentlyAdded:
            return filtered.sorted { $0.importedAt > $1.importedAt }
        }
    }

    private var hasActiveFilter: Bool {
        statusFilter != .all
            || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Group {
            if books.isEmpty {
                MoonReaderEmptyState(
                    title: "Your Library Is Empty",
                    systemImage: "books.vertical",
                    message: "Import EPUB books to build your private, offline reading library.",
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
                            message: "Try adjusting your search or reading status filter.",
                            actionTitle: "Clear Filters",
                            action: clearFilters
                        )
                    } else {
                        LibraryBooksCollectionView(
                            books: filteredAndSortedBooks,
                            progressByBookID: progressByBookID,
                            viewMode: viewMode,
                            actionTitle: "Read",
                            selectedBookID: $selectedBookID,
                            onOpenBook: onOpenBook
                        ) { book in
                            BookContextMenuContent(
                                book: book,
                                collections: collections,
                                collectionOverlay: .shared,
                                onOpenBook: onOpenBook,
                                onOpenInNewWindow: onOpenInNewWindow,
                                onAddToCollection: onAddToCollection,
                                onManageTags: onManageTags,
                                onRemoveBook: onRemoveBook
                            )
                        }
                    }
                }
            }
        }
        .navigationTitle("All Books")
        .navigationSubtitle("\(filteredAndSortedBooks.count) \(filteredAndSortedBooks.count == 1 ? "book" : "books")")
    }

    private var activeFilterBar: some View {
        HStack(spacing: MoonReaderSpacing.sm) {
            if statusFilter != .all {
                FilterChip(title: statusFilter.rawValue) {
                    statusFilter = .all
                }
            }
            let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                FilterChip(title: "“\(trimmed)”") {
                    searchText = ""
                }
            }
            Spacer()
            Button("Clear All", action: clearFilters)
                .buttonStyle(.borderless)
                .controlSize(.small)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, MoonReaderSpacing.lg)
        .padding(.vertical, MoonReaderSpacing.xs)
        .background(.bar)
    }

    private func clearFilters() {
        searchText = ""
        statusFilter = .all
    }
}

struct RecentlyReadView: View {
    let entries: [ReadingHistoryEntry]
    let collections: [CollectionRecord]
    let progressByBookID: [String: Double]
    @Binding var searchText: String
    @Binding var viewMode: LibraryViewMode
    @Binding var selectedBookID: String?

    let onOpenBook: (BookRecord) -> Void
    var onOpenInNewWindow: ((BookRecord) -> Void)? = nil
    let onAddToCollection: (BookRecord, CollectionRecord) -> Void
    let onManageTags: (BookRecord) -> Void
    let onRemoveBook: (BookRecord) -> Void
    let onBrowseLibrary: () -> Void

    private var filteredEntries: [ReadingHistoryEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return entries }
        return entries.filter { entry in
            entry.book.title.localizedCaseInsensitiveContains(query)
                || (entry.book.author?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private var durationDetails: [String: String] {
        var map: [String: String] = [:]
        for entry in filteredEntries where entry.totalSeconds > 0 {
            map[entry.book.id] = MoonReaderFormatters.readingDuration(seconds: entry.totalSeconds)
        }
        return map
    }

    var body: some View {
        Group {
            if entries.isEmpty {
                MoonReaderEmptyState(
                    title: "No Recent Reading",
                    systemImage: "clock",
                    message: "Books you open appear here with your reading progress and time spent.",
                    actionTitle: "Browse All Books",
                    action: onBrowseLibrary
                )
            } else if filteredEntries.isEmpty {
                MoonReaderEmptyState(
                    title: "No Matching Recent Books",
                    systemImage: "magnifyingglass",
                    message: "Try a different search term.",
                    actionTitle: "Clear Search",
                    action: { searchText = "" }
                )
            } else {
                LibraryBooksCollectionView(
                    books: filteredEntries.map(\.book),
                    progressByBookID: progressByBookID,
                    secondaryDetailsByBookID: durationDetails,
                    viewMode: viewMode,
                    actionTitle: "Continue",
                    selectedBookID: $selectedBookID,
                    onOpenBook: onOpenBook
                ) { book in
                    BookContextMenuContent(
                        book: book,
                        collections: collections,
                        collectionOverlay: .shared,
                        onOpenBook: onOpenBook,
                        onOpenInNewWindow: onOpenInNewWindow,
                        onAddToCollection: onAddToCollection,
                        onManageTags: onManageTags,
                        onRemoveBook: onRemoveBook
                    )
                }
            }
        }
        .navigationTitle("Recently Read")
        .navigationSubtitle("\(filteredEntries.count) \(filteredEntries.count == 1 ? "book" : "books")")
    }
}

struct FinishedBooksView: View {
    let entries: [ReadingHistoryEntry]
    let collections: [CollectionRecord]
    let progressByBookID: [String: Double]
    @Binding var searchText: String
    @Binding var viewMode: LibraryViewMode
    @Binding var selectedBookID: String?

    let onOpenBook: (BookRecord) -> Void
    var onOpenInNewWindow: ((BookRecord) -> Void)? = nil
    let onAddToCollection: (BookRecord, CollectionRecord) -> Void
    let onManageTags: (BookRecord) -> Void
    let onRemoveBook: (BookRecord) -> Void
    let onBrowseLibrary: () -> Void

    private var finishedEntries: [ReadingHistoryEntry] {
        let base = entries.filter { entry in
            let progress = progressByBookID[entry.book.id] ?? entry.progressFraction
            return MoonReaderFormatters.isFinished(progressFraction: progress)
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return base }
        return base.filter { entry in
            entry.book.title.localizedCaseInsensitiveContains(query)
                || (entry.book.author?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private var durationDetails: [String: String] {
        var map: [String: String] = [:]
        for entry in finishedEntries where entry.totalSeconds > 0 {
            map[entry.book.id] = MoonReaderFormatters.readingDuration(seconds: entry.totalSeconds)
        }
        return map
    }

    var body: some View {
        Group {
            if entries.filter({ MoonReaderFormatters.isFinished(progressFraction: progressByBookID[$0.book.id] ?? $0.progressFraction) }).isEmpty {
                MoonReaderEmptyState(
                    title: "No Finished Books Yet",
                    systemImage: "checkmark.circle",
                    message: "Books you finish reading to the end appear here.",
                    actionTitle: "Browse All Books",
                    action: onBrowseLibrary
                )
            } else if finishedEntries.isEmpty {
                MoonReaderEmptyState(
                    title: "No Matching Finished Books",
                    systemImage: "magnifyingglass",
                    message: "Try a different search term.",
                    actionTitle: "Clear Search",
                    action: { searchText = "" }
                )
            } else {
                LibraryBooksCollectionView(
                    books: finishedEntries.map(\.book),
                    progressByBookID: Dictionary(
                        uniqueKeysWithValues: finishedEntries.map { ($0.book.id, 1.0) }
                    ),
                    secondaryDetailsByBookID: durationDetails,
                    viewMode: viewMode,
                    actionTitle: "Read Again",
                    selectedBookID: $selectedBookID,
                    onOpenBook: onOpenBook
                ) { book in
                    BookContextMenuContent(
                        book: book,
                        collections: collections,
                        collectionOverlay: .shared,
                        onOpenBook: onOpenBook,
                        onOpenInNewWindow: onOpenInNewWindow,
                        onAddToCollection: onAddToCollection,
                        onManageTags: onManageTags,
                        onRemoveBook: onRemoveBook
                    )
                }
            }
        }
        .navigationTitle("Finished")
        .navigationSubtitle("\(finishedEntries.count) completed")
    }
}
