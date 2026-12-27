import MoonReaderCore
import SwiftUI

private struct CollectionSheetMode: Identifiable {
    enum Kind {
        case create
        case rename(CollectionRecord)
    }

    let id = UUID()
    let kind: Kind
}

struct UserCollectionsView: View {
    let collections: [CollectionRecord]
    let collectionOverlay: UserCollectionOverlayStore
    let collectionBookCounts: [String: Int]
    let progressByBookID: [String: Double]
    @Binding var selectedCollection: CollectionRecord?
    let collectionBooks: [BookRecord]
    @Binding var searchText: String
    @Binding var viewMode: LibraryViewMode
    @Binding var selectedBookID: String?

    let onCreateCollection: (String) -> String?
    let onRenameCollection: (CollectionRecord, String) -> String?
    let onDeleteCollection: (CollectionRecord) -> Void
    let onSelectCollection: (CollectionRecord) -> Void
    let onBackToList: () -> Void
    let onOpenBook: (BookRecord) -> Void
    var onOpenInNewWindow: ((BookRecord) -> Void)? = nil
    let onAddToCollection: (BookRecord, CollectionRecord) -> Void
    let onRemoveFromCollection: (BookRecord, CollectionRecord) -> Void
    let onManageTags: (BookRecord) -> Void
    let onRemoveBook: (BookRecord) -> Void

    @State private var sheetMode: CollectionSheetMode?
    @State private var pendingDeleteCollection: CollectionRecord?

    private var visibleCollections: [CollectionRecord] {
        let base = collectionOverlay.visibleCollections(from: collections)
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, selectedCollection == nil else { return base }
        return base.filter {
            collectionOverlay.displayName(for: $0).localizedCaseInsensitiveContains(query)
        }
    }

    private var filteredCollectionBooks: [BookRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return collectionBooks }
        return collectionBooks.filter { book in
            book.title.localizedCaseInsensitiveContains(query)
                || (book.author?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if let selectedCollection {
                if collectionBooks.isEmpty {
                    MoonReaderEmptyState(
                        title: "This Collection Is Empty",
                        systemImage: "folder",
                        message: "Right-click any book in All Books to add it to “\(collectionOverlay.displayName(for: selectedCollection))”."
                    )
                } else if filteredCollectionBooks.isEmpty {
                    MoonReaderEmptyState(
                        title: "No Matching Books",
                        systemImage: "magnifyingglass",
                        message: "Try a different search term.",
                        actionTitle: "Clear Search",
                        action: { searchText = "" }
                    )
                } else {
                    LibraryBooksCollectionView(
                        books: filteredCollectionBooks,
                        progressByBookID: progressByBookID,
                        viewMode: viewMode,
                        actionTitle: "Read",
                        selectedBookID: $selectedBookID,
                        onOpenBook: onOpenBook
                    ) { book in
                        BookContextMenuContent(
                            book: book,
                            collections: collections,
                            collectionOverlay: collectionOverlay,
                            onOpenBook: onOpenBook,
                            onOpenInNewWindow: onOpenInNewWindow,
                            onAddToCollection: onAddToCollection,
                            onRemoveFromCurrentCollection: { target in
                                onRemoveFromCollection(target, selectedCollection)
                            },
                            onManageTags: onManageTags,
                            onRemoveBook: onRemoveBook
                        )
                    }
                }
            } else if collectionOverlay.visibleCollections(from: collections).isEmpty {
                MoonReaderEmptyState(
                    title: "No Collections Yet",
                    systemImage: "folder.badge.plus",
                    message: "Group books by series, reading mood, or study topic.",
                    actionTitle: "New Collection…",
                    action: { sheetMode = CollectionSheetMode(kind: .create) }
                )
            } else if visibleCollections.isEmpty {
                MoonReaderEmptyState(
                    title: "No Matching Collections",
                    systemImage: "magnifyingglass",
                    message: "Try a different search term.",
                    actionTitle: "Clear Search",
                    action: { searchText = "" }
                )
            } else {
                List(visibleCollections, id: \.id) { collection in
                    let title = collectionOverlay.displayName(for: collection)
                    let count = collectionBookCounts[collection.id] ?? 0
                    Button {
                        onSelectCollection(collection)
                    } label: {
                        HStack(spacing: MoonReaderSpacing.md) {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(Color.accentColor)
                            Text(title)
                                .font(MoonReaderTypography.listTitle)
                            Spacer()
                            Text("\(count) \(count == 1 ? "book" : "books")")
                                .font(MoonReaderTypography.numericCaption)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, MoonReaderSpacing.xs)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Open") { onSelectCollection(collection) }
                        Button("Rename…") {
                            sheetMode = CollectionSheetMode(kind: .rename(collection))
                        }
                        Divider()
                        Button("Delete Collection", role: .destructive) {
                            pendingDeleteCollection = collection
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle(selectedCollection.map { collectionOverlay.displayName(for: $0) } ?? "Collections")
        .navigationSubtitle(subtitleText)
        .sheet(item: $sheetMode) { mode in
            CollectionNameSheet(
                mode: mode,
                collectionOverlay: collectionOverlay,
                onSubmit: { name in
                    switch mode.kind {
                    case .create:
                        return onCreateCollection(name)
                    case .rename(let existing):
                        return onRenameCollection(existing, name)
                    }
                }
            )
        }
        .confirmationDialog(
            "Delete Collection?",
            isPresented: Binding(
                get: { pendingDeleteCollection != nil },
                set: { if !$0 { pendingDeleteCollection = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Collection", role: .destructive) {
                if let target = pendingDeleteCollection {
                    onDeleteCollection(target)
                }
                pendingDeleteCollection = nil
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteCollection = nil
            }
        } message: {
            let name = pendingDeleteCollection.map { collectionOverlay.displayName(for: $0) } ?? "this collection"
            Text("“\(name)” will be removed. Books inside it stay safely in your library.")
        }
    }

    private var subtitleText: String {
        if let selectedCollection {
            let count = filteredCollectionBooks.count
            return "\(count) \(count == 1 ? "book" : "books") in \(collectionOverlay.displayName(for: selectedCollection))"
        }
        let total = visibleCollections.count
        return "\(total) \(total == 1 ? "collection" : "collections")"
    }

    private var headerBar: some View {
        HStack(spacing: MoonReaderSpacing.sm) {
            if let selectedCollection {
                Button(action: onBackToList) {
                    Label("Collections", systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                Spacer()
                Menu {
                    Button("Rename Collection…") {
                        sheetMode = CollectionSheetMode(kind: .rename(selectedCollection))
                    }
                    Divider()
                    Button("Delete Collection", role: .destructive) {
                        pendingDeleteCollection = selectedCollection
                    }
                } label: {
                    Label("Collection Options", systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Rename or delete collection")
            } else {
                Text("Organize books manually across custom shelves.")
                    .font(MoonReaderTypography.captionMeta)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    sheetMode = CollectionSheetMode(kind: .create)
                } label: {
                    Label("New Collection…", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, MoonReaderSpacing.lg)
        .padding(.vertical, MoonReaderSpacing.sm)
        .background(.bar)
    }
}

private struct CollectionNameSheet: View {
    let mode: CollectionSheetMode
    let collectionOverlay: UserCollectionOverlayStore
    let onSubmit: (String) -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var validationError: String?

    private var isRename: Bool {
        if case .rename = mode.kind { return true }
        return false
    }

    var body: some View {
        MoonReaderSheetContainer(
            title: isRename ? "Rename Collection" : "New Collection",
            subtitle: isRename ? "Choose a unique name for this collection." : "Create a manual shelf for your books.",
            minWidth: 380,
            minHeight: 200
        ) {
            Form {
                TextField("Collection name", text: $name)
                    .onSubmit(submit)
                if let validationError {
                    Text(validationError)
                        .font(MoonReaderTypography.captionMeta)
                        .foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)
        } footer: {
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(isRename ? "Save" : "Create", action: submit)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .onAppear {
            if case .rename(let existing) = mode.kind {
                name = collectionOverlay.displayName(for: existing)
            }
        }
    }

    private func submit() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            validationError = "Enter a collection name."
            return
        }
        if let err = onSubmit(trimmed) {
            validationError = err
        } else {
            dismiss()
        }
    }
}

struct SmartCollectionsView: View {
    let smartCollections: [SmartCollectionRule]
    let smartCollectionCounts: [String: Int]
    let collections: [CollectionRecord]
    let progressByBookID: [String: Double]
    @Binding var selectedRule: SmartCollectionRule?
    let matchingBooks: [BookRecord]
    @Binding var searchText: String
    @Binding var viewMode: LibraryViewMode
    @Binding var selectedBookID: String?

    let onNewRule: () -> Void
    let onSelectRule: (SmartCollectionRule) -> Void
    let onDeleteRule: (SmartCollectionRule) -> Void
    let onBackToList: () -> Void
    let onOpenBook: (BookRecord) -> Void
    var onOpenInNewWindow: ((BookRecord) -> Void)? = nil
    let onAddToCollection: (BookRecord, CollectionRecord) -> Void
    let onManageTags: (BookRecord) -> Void
    let onRemoveBook: (BookRecord) -> Void

    @State private var pendingDeleteRule: SmartCollectionRule?

    private var filteredRules: [SmartCollectionRule] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, selectedRule == nil else { return smartCollections }
        return smartCollections.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || ruleSummary($0).localizedCaseInsensitiveContains(query)
        }
    }

    private var filteredBooks: [BookRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return matchingBooks }
        return matchingBooks.filter { book in
            book.title.localizedCaseInsensitiveContains(query)
                || (book.author?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if let selectedRule {
                if matchingBooks.isEmpty {
                    MoonReaderEmptyState(
                        title: "No Books Match “\(selectedRule.name)”",
                        systemImage: "sparkles",
                        message: "Import matching books or adjust metadata tags and authors."
                    )
                } else if filteredBooks.isEmpty {
                    MoonReaderEmptyState(
                        title: "No Matching Books",
                        systemImage: "magnifyingglass",
                        message: "Try a different search term.",
                        actionTitle: "Clear Search",
                        action: { searchText = "" }
                    )
                } else {
                    LibraryBooksCollectionView(
                        books: filteredBooks,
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
            } else if smartCollections.isEmpty {
                MoonReaderEmptyState(
                    title: "No Smart Collections",
                    systemImage: "sparkles",
                    message: "Create dynamic rules by author, keyword, tag, or reading status.",
                    actionTitle: "New Smart Rule…",
                    action: onNewRule
                )
            } else if filteredRules.isEmpty {
                MoonReaderEmptyState(
                    title: "No Matching Smart Rules",
                    systemImage: "magnifyingglass",
                    message: "Try a different search term.",
                    actionTitle: "Clear Search",
                    action: { searchText = "" }
                )
            } else {
                List(filteredRules, id: \.id) { rule in
                    let count = smartCollectionCounts[rule.id] ?? 0
                    Button {
                        onSelectRule(rule)
                    } label: {
                        HStack(spacing: MoonReaderSpacing.md) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rule.name)
                                    .font(MoonReaderTypography.listTitle)
                                Text(ruleSummary(rule))
                                    .font(MoonReaderTypography.captionMeta)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(count) \(count == 1 ? "book" : "books")")
                                .font(MoonReaderTypography.numericCaption)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, MoonReaderSpacing.xs)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Open") { onSelectRule(rule) }
                        Divider()
                        Button("Delete Smart Rule", role: .destructive) {
                            pendingDeleteRule = rule
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle(selectedRule?.name ?? "Smart Collections")
        .navigationSubtitle(subtitleText)
        .confirmationDialog(
            "Delete Smart Collection?",
            isPresented: Binding(
                get: { pendingDeleteRule != nil },
                set: { if !$0 { pendingDeleteRule = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let rule = pendingDeleteRule {
                    onDeleteRule(rule)
                }
                pendingDeleteRule = nil
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteRule = nil
            }
        } message: {
            Text("Removing “\(pendingDeleteRule?.name ?? "this rule")” does not affect books in your library.")
        }
    }

    private var subtitleText: String {
        if selectedRule != nil {
            let count = filteredBooks.count
            return "\(count) matching \(count == 1 ? "book" : "books")"
        }
        let count = filteredRules.count
        return "\(count) \(count == 1 ? "rule" : "rules")"
    }

    private var headerBar: some View {
        HStack(spacing: MoonReaderSpacing.sm) {
            if let selectedRule {
                Button(action: onBackToList) {
                    Label("Smart Collections", systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                Spacer()
                Button("Delete Rule", role: .destructive) {
                    pendingDeleteRule = selectedRule
                }
                .controlSize(.small)
            } else {
                Text("Dynamic bookshelves updated automatically from metadata and reading state.")
                    .font(MoonReaderTypography.captionMeta)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    onNewRule()
                } label: {
                    Label("New Smart Rule…", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, MoonReaderSpacing.lg)
        .padding(.vertical, MoonReaderSpacing.sm)
        .background(.bar)
    }

    private func ruleSummary(_ rule: SmartCollectionRule) -> String {
        var parts: [String] = []
        if let format = rule.formatFilter { parts.append(format.displayName) }
        if let author = rule.authorFilter, !author.isEmpty { parts.append("Author: \(author)") }
        if !rule.queryText.isEmpty { parts.append("Contains “\(rule.queryText)”") }
        if rule.unreadOnly { parts.append("Unread") }
        if rule.inProgressOnly { parts.append("In progress") }
        return parts.isEmpty ? "Matches all books" : parts.joined(separator: " · ")
    }
}

struct TagManagerSheet: View {
    let book: BookRecord
    @Binding var tags: [TagRecord]
    @Binding var assignedTagIDs: Set<String>
    @Binding var newTagName: String
    let onToggleTag: (Bool, TagRecord) -> Void
    let onCreateTag: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var tagFilter = ""

    private var filteredTags: [TagRecord] {
        let query = tagFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return tags }
        return tags.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        MoonReaderSheetContainer(
            title: "Manage Tags",
            subtitle: book.title,
            minWidth: 420,
            minHeight: 420
        ) {
            Form {
                if tags.count > 6 {
                    Section {
                        TextField("Filter tags…", text: $tagFilter)
                    }
                }

                Section("Assigned Tags") {
                    if tags.isEmpty {
                        Text("Create your first tag below.")
                            .foregroundStyle(.secondary)
                    } else if filteredTags.isEmpty {
                        Text("No matching tags.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(filteredTags, id: \.id) { tag in
                            Toggle(tag.name, isOn: Binding(
                                get: { assignedTagIDs.contains(tag.id) },
                                set: { isOn in onToggleTag(isOn, tag) }
                            ))
                        }
                    }
                }

                Section("Create Tag") {
                    HStack(spacing: MoonReaderSpacing.sm) {
                        TextField("New tag name…", text: $newTagName)
                            .onSubmit(onCreateTag)
                        Button("Add", action: onCreateTag)
                            .disabled(newTagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .formStyle(.grouped)
        } footer: {
            Spacer()
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
    }
}
