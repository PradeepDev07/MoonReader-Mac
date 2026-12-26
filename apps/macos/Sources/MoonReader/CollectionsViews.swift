import MoonReaderCore
import SwiftUI

struct UserCollectionsView: View {
    let collections: [CollectionRecord]
    let progressByBookID: [String: Double]
    @Binding var selectedCollection: CollectionRecord?
    let collectionBooks: [BookRecord]
    @Binding var newCollectionName: String
    @Binding var selectedBookID: String?

    let onCreateCollection: () -> Void
    let onSelectCollection: (CollectionRecord) -> Void
    let onBackToList: () -> Void
    let onOpenBook: (BookRecord) -> Void
    let onRemoveFromCollection: (BookRecord, CollectionRecord) -> Void

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if let selectedCollection {
                if collectionBooks.isEmpty {
                    MoonReaderEmptyState(
                        title: "This Collection Is Empty",
                        systemImage: "folder",
                        message: "Use the context menu on any book in All Books to add it to “\(selectedCollection.name)”."
                    )
                } else {
                    List(collectionBooks, id: \.id) { book in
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
                            Button("Read") { onOpenBook(book) }
                            Divider()
                            Button("Remove from Collection", role: .destructive) {
                                onRemoveFromCollection(book, selectedCollection)
                            }
                        }
                    }
                    .listStyle(.inset)
                }
            } else if collections.isEmpty {
                MoonReaderEmptyState(
                    title: "No Collections Yet",
                    systemImage: "folder.badge.plus",
                    message: "Create a collection above to group books by series, genre, or reading mood."
                )
            } else {
                List(collections, id: \.id) { collection in
                    Button {
                        onSelectCollection(collection)
                    } label: {
                        HStack(spacing: MoonReaderSpacing.md) {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(Color.accentColor)
                            Text(collection.name)
                                .font(MoonReaderTypography.cardTitle)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, MoonReaderSpacing.xxs)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle(selectedCollection?.name ?? "User Collections")
    }

    private var headerBar: some View {
        HStack(spacing: MoonReaderSpacing.sm) {
            if selectedCollection != nil {
                Button(action: onBackToList) {
                    Label("All Collections", systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                Spacer()
            } else {
                TextField("New collection name…", text: $newCollectionName)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 280)
                    .onSubmit(onCreateCollection)

                Button("Create", action: onCreateCollection)
                    .buttonStyle(.borderedProminent)
                    .disabled(newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Spacer()
            }
        }
        .padding(.horizontal, MoonReaderSpacing.lg)
        .padding(.vertical, MoonReaderSpacing.md)
        .background(.bar)
    }
}

struct SmartCollectionsView: View {
    let smartCollections: [SmartCollectionRule]
    let progressByBookID: [String: Double]
    @Binding var selectedRule: SmartCollectionRule?
    let matchingBooks: [BookRecord]
    @Binding var selectedBookID: String?

    let onNewRule: () -> Void
    let onSelectRule: (SmartCollectionRule) -> Void
    let onDeleteRule: (SmartCollectionRule) -> Void
    let onBackToList: () -> Void
    let onOpenBook: (BookRecord) -> Void

    @State private var pendingDeleteRule: SmartCollectionRule?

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
                } else {
                    List(matchingBooks, id: \.id) { book in
                        BookListRow(
                            book: book,
                            progressFraction: progressByBookID[book.id],
                            secondaryDetail: nil,
                            isSelected: selectedBookID == book.id,
                            actionTitle: "Read",
                            onSelect: { selectedBookID = book.id },
                            onOpen: { onOpenBook(book) }
                        )
                    }
                    .listStyle(.inset)
                }
            } else if smartCollections.isEmpty {
                MoonReaderEmptyState(
                    title: "No Smart Collections",
                    systemImage: "sparkles",
                    message: "Create dynamic rules by format, author, keyword, tag, or unread status.",
                    actionTitle: "New Smart Rule…",
                    action: onNewRule
                )
            } else {
                List(smartCollections, id: \.id) { rule in
                    Button {
                        onSelectRule(rule)
                    } label: {
                        HStack(spacing: MoonReaderSpacing.md) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rule.name)
                                    .font(MoonReaderTypography.cardTitle)
                                Text(ruleSummary(rule))
                                    .font(MoonReaderTypography.captionMeta)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, MoonReaderSpacing.xxs)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Delete Smart Rule", role: .destructive) {
                            pendingDeleteRule = rule
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle(selectedRule?.name ?? "Smart Collections")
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

    private var headerBar: some View {
        HStack(spacing: MoonReaderSpacing.sm) {
            if let selectedRule {
                Button(action: onBackToList) {
                    Label("All Smart Collections", systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                Spacer()
                Button("Delete Rule", role: .destructive) {
                    pendingDeleteRule = selectedRule
                }
                .controlSize(.small)
            } else {
                Text("Dynamic rule-based bookshelves updated automatically.")
                    .font(MoonReaderTypography.captionMeta)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("New Smart Rule…", action: onNewRule)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, MoonReaderSpacing.lg)
        .padding(.vertical, MoonReaderSpacing.md)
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

    var body: some View {
        MoonReaderSheetContainer(
            title: "Manage Tags",
            subtitle: book.title,
            minWidth: 400,
            minHeight: 400
        ) {
            Form {
                Section("Assigned Tags") {
                    if tags.isEmpty {
                        Text("Create your first tag below.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(tags, id: \.id) { tag in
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
        }
    }
}
