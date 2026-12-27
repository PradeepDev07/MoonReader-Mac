import AppKit
import Foundation
import MoonReaderCore
import SwiftUI

final class CatalogNetworkSettingsStore: ObservableObject {
    private let defaults: UserDefaults
    private let enabledKey = "moonreader.explicitCatalogNetworkEnabled"
    private let lastOpdsUrlKey = "moonreader.lastOpdsUrl"
    private let lastCalibreUrlKey = "moonreader.lastCalibreUrl"

    @Published var isExplicitNetworkEnabled: Bool {
        didSet { defaults.set(isExplicitNetworkEnabled, forKey: enabledKey) }
    }

    @Published var lastOpdsURL: String {
        didSet { defaults.set(lastOpdsURL, forKey: lastOpdsUrlKey) }
    }

    @Published var lastCalibreURL: String {
        didSet { defaults.set(lastCalibreURL, forKey: lastCalibreUrlKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.isExplicitNetworkEnabled = defaults.bool(forKey: enabledKey)
        self.lastOpdsURL = defaults.string(forKey: lastOpdsUrlKey) ?? ""
        self.lastCalibreURL = defaults.string(forKey: lastCalibreUrlKey) ?? "http://localhost:8080"
    }
}

enum CatalogClientError: LocalizedError, Equatable {
    case networkDisabled
    case invalidURL
    case downloadTooLarge
    case httpError(Int)

    var errorDescription: String? {
        switch self {
        case .networkDisabled:
            return "Online catalog access is disabled. Enable explicit OPDS/Calibre network access in Settings first."
        case .invalidURL:
            return "Enter a valid http:// or https:// catalog URL."
        case .downloadTooLarge:
            return "Downloaded book exceeds the 256 MiB limit."
        case .httpError(let code):
            return "Catalog server returned HTTP \(code)."
        }
    }
}

enum CatalogClient {
    static let maxDownloadBytes = 256 * 1024 * 1024

    static func validateCatalogURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            throw CatalogClientError.invalidURL
        }
        return url
    }

    static func fetchOPDS(urlString: String, explicitNetworkEnabled: Bool) async throws -> OpdsFeed {
        guard explicitNetworkEnabled else { throw CatalogClientError.networkDisabled }
        let url = try validateCatalogURL(urlString)
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw CatalogClientError.httpError(http.statusCode)
        }
        let xml = String(decoding: data, as: UTF8.self)
        return try parseOpdsFeed(xml: xml, baseUrl: url.absoluteString)
    }

    static func fetchCalibreCatalog(baseURLString: String, explicitNetworkEnabled: Bool) async throws -> [OpdsEntry] {
        guard explicitNetworkEnabled else { throw CatalogClientError.networkDisabled }
        let baseURL = try validateCatalogURL(baseURLString)
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        let basePath = components?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        components?.path = (basePath.isEmpty ? "" : "/" + basePath) + "/ajax/books"
        guard let ajaxURL = components?.url else { throw CatalogClientError.invalidURL }

        let (data, response) = try await URLSession.shared.data(from: ajaxURL)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw CatalogClientError.httpError(http.statusCode)
        }
        let json = String(decoding: data, as: UTF8.self)
        return try parseCalibreBooksJson(json: json, baseUrl: baseURL.absoluteString)
    }

    static func downloadAndImport(
        link: OpdsAcquisitionLink,
        suggestedTitle: String,
        explicitNetworkEnabled: Bool
    ) async throws -> BookRecord {
        guard explicitNetworkEnabled else { throw CatalogClientError.networkDisabled }
        let url = try validateCatalogURL(link.href)
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw CatalogClientError.httpError(http.statusCode)
        }
        if data.count > maxDownloadBytes {
            throw CatalogClientError.downloadTooLarge
        }

        let ext = fileExtension(for: link, url: url)
        let safeStem = sanitizedFilename(suggestedTitle.isEmpty ? "catalog-book" : suggestedTitle)
        let downloadsDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MoonReader", isDirectory: true)
            .appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        var destination = downloadsDir.appendingPathComponent("\(safeStem).\(ext)")
        if FileManager.default.fileExists(atPath: destination.path) {
            destination = downloadsDir.appendingPathComponent("\(safeStem)-\(UUID().uuidString.prefix(8)).\(ext)")
        }
        try data.write(to: destination, options: .atomic)
        return try importBook(filePath: destination.path)
    }

    private static func fileExtension(for link: OpdsAcquisitionLink, url: URL) -> String {
        let lowerType = link.mediaType.lowercased()
        if lowerType.contains("epub") { return "epub" }
        let pathExt = url.pathExtension.lowercased()
        return pathExt == "epub" ? "epub" : "epub"
    }

    static func isEpubAcquisition(_ link: OpdsAcquisitionLink) -> Bool {
        let lowerType = link.mediaType.lowercased()
        if lowerType.contains("epub") { return true }
        if lowerType.isEmpty {
            return URL(string: link.href)?.pathExtension.lowercased() == "epub"
        }
        return false
    }

    private static func sanitizedFilename(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let mapped = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(mapped).trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.isEmpty ? "book" : String(collapsed.prefix(80))
    }
}

struct DuplicateManagerSheet: View {
    let onMerged: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var groups: [DuplicateGroup] = []
    @State private var selectedPrimaryByGroup: [String: String] = [:]
    @State private var pendingMergeGroup: DuplicateGroup?
    @State private var errorMessage: String?

    var body: some View {
        MoonReaderSheetContainer(
            title: "Duplicate Manager",
            subtitle: groups.isEmpty ? nil : "\(groups.count) duplicate \(groups.count == 1 ? "group" : "groups") found",
            minWidth: 560,
            minHeight: 440
        ) {
            Group {
                if groups.isEmpty {
                    MoonReaderEmptyState(
                        title: "No Duplicate Books Detected",
                        systemImage: "checkmark.seal",
                        message: "Exact BLAKE3 hashes and normalized title/author matches are checked automatically."
                    )
                } else {
                    List(groups, id: \.groupKey) { group in
                        Section(header: Text(label(for: group.reason))) {
                            ForEach(group.books, id: \.id) { book in
                                let isPrimary = selectedPrimary(for: group) == book.id
                                HStack(spacing: MoonReaderSpacing.sm) {
                                    Image(systemName: isPrimary ? "largecircle.fill.circle" : "circle")
                                        .foregroundStyle(isPrimary ? Color.accentColor : Color.secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(book.title)
                                            .font(MoonReaderTypography.cardTitle)
                                        Text(duplicateSubtitle(for: book))
                                            .font(MoonReaderTypography.captionMeta)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .help(book.filePath)
                                    }
                                    Spacer()
                                    Button("Reveal") {
                                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: book.filePath)])
                                    }
                                    .buttonStyle(.borderless)
                                    .controlSize(.small)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedPrimaryByGroup[group.groupKey] = book.id
                                }
                                .accessibilityAddTraits(isPrimary ? .isSelected : [])
                            }

                            HStack {
                                Spacer()
                                Button("Merge into Selected Primary…") {
                                    pendingMergeGroup = group
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            .padding(.top, MoonReaderSpacing.xxs)
                        }
                    }
                    .listStyle(.inset)
                }
            }
        } footer: {
            Spacer()
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .moonReaderErrorAlert(title: "Duplicate Merge Error", message: $errorMessage)
        .confirmationDialog(
            "Merge Duplicate Books?",
            isPresented: Binding(
                get: { pendingMergeGroup != nil },
                set: { if !$0 { pendingMergeGroup = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Merge Duplicates", role: .destructive) {
                if let group = pendingMergeGroup {
                    merge(group: group)
                }
                pendingMergeGroup = nil
            }
            Button("Cancel", role: .cancel) {
                pendingMergeGroup = nil
            }
        } message: {
            if let group = pendingMergeGroup {
                let primaryID = selectedPrimary(for: group)
                let primaryTitle = group.books.first(where: { $0.id == primaryID })?.title ?? "selected primary"
                let count = max(1, group.books.count - 1)
                Text("Bookmarks and reading history from \(count) duplicate catalog \(count == 1 ? "entry" : "entries") will be merged into “\(primaryTitle)”. Original files on disk are not deleted.")
            }
        }
        .onAppear(perform: reload)
    }

    private func duplicateSubtitle(for book: BookRecord) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(book.fileSize), countStyle: .file)
        let url = URL(fileURLWithPath: book.filePath)
        let folder = url.deletingLastPathComponent().lastPathComponent
        let filename = url.lastPathComponent
        let location = folder.isEmpty ? filename : "\(folder)/\(filename)"
        return "\(book.format.displayName) · \(size) · \(location)"
    }

    private func selectedPrimary(for group: DuplicateGroup) -> String {
        selectedPrimaryByGroup[group.groupKey] ?? group.books.first?.id ?? ""
    }

    private func label(for reason: DuplicateMatchReason) -> String {
        switch reason {
        case .exactHash: return "Exact File Content Match (BLAKE3)"
        case .titleAndAuthor: return "Same Title & Author"
        case .titleAndSimilarSize: return "Same Title & Similar Size"
        }
    }

    private func reload() {
        do {
            let raw = try findDuplicateGroups()
            groups = raw.compactMap { group in
                let epubs = group.books.filter { $0.format == .epub }
                guard epubs.count > 1 else { return nil }
                return DuplicateGroup(
                    groupKey: group.groupKey,
                    reason: group.reason,
                    books: epubs
                )
            }
        } catch {
            errorMessage = MoonReaderErrorFormatter.message(for: error)
        }
    }

    private func merge(group: DuplicateGroup) {
        let primaryId = selectedPrimary(for: group)
        let dupIds = group.books.map(\.id).filter { $0 != primaryId }
        guard !primaryId.isEmpty, !dupIds.isEmpty else { return }
        do {
            _ = try mergeDuplicateBooks(primaryBookId: primaryId, duplicateBookIds: dupIds)
            reload()
            onMerged()
        } catch {
            errorMessage = MoonReaderErrorFormatter.message(for: error)
        }
    }
}

struct BulkEditMetadataSheet: View {
    let books: [BookRecord]
    let tags: [TagRecord]
    let collections: [CollectionRecord]
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var bookFilter = ""
    @State private var selectedBookIDs: Set<String> = []
    @State private var author = ""
    @State private var publisher = ""
    @State private var selectedTagIDs: Set<String> = []
    @State private var selectedCollectionIDs: Set<String> = []
    @State private var errorMessage: String?

    private var filteredBooks: [BookRecord] {
        let query = bookFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return books }
        return books.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || ($0.author?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private var hasPendingChanges: Bool {
        !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !publisher.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !selectedTagIDs.isEmpty
            || !selectedCollectionIDs.isEmpty
    }

    var body: some View {
        MoonReaderSheetContainer(
            title: "Bulk Edit Metadata",
            subtitle: "\(selectedBookIDs.count) of \(books.count) books selected",
            minWidth: 560,
            minHeight: 540
        ) {
            VStack(spacing: 0) {
                VStack(spacing: MoonReaderSpacing.sm) {
                    HStack(spacing: MoonReaderSpacing.sm) {
                        TextField("Filter books…", text: $bookFilter)
                            .textFieldStyle(.roundedBorder)
                        Button("Select All") {
                            selectedBookIDs.formUnion(filteredBooks.map(\.id))
                        }
                        .controlSize(.small)
                        Button("Clear") {
                            selectedBookIDs.removeAll()
                        }
                        .controlSize(.small)
                        .disabled(selectedBookIDs.isEmpty)
                    }
                    .padding(.horizontal, MoonReaderSpacing.lg)
                    .padding(.top, MoonReaderSpacing.md)

                    List(filteredBooks, id: \.id) { book in
                        Toggle(isOn: Binding(
                            get: { selectedBookIDs.contains(book.id) },
                            set: { on in
                                if on { selectedBookIDs.insert(book.id) } else { selectedBookIDs.remove(book.id) }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(book.title)
                                    .font(MoonReaderTypography.cardTitle)
                                    .lineLimit(1)
                                if let author = book.author, !author.isEmpty {
                                    Text(author)
                                        .font(MoonReaderTypography.captionMeta)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                    .listStyle(.inset)
                    .frame(height: 180)
                }

                Divider()

                Form {
                    Section("Metadata Updates (leave blank to keep existing)") {
                        TextField("Author", text: $author)
                        TextField("Publisher", text: $publisher)
                    }

                    if !tags.isEmpty {
                        Section("Attach Tags") {
                            ForEach(tags, id: \.id) { tag in
                                Toggle(tag.name, isOn: Binding(
                                    get: { selectedTagIDs.contains(tag.id) },
                                    set: { on in
                                        if on { selectedTagIDs.insert(tag.id) } else { selectedTagIDs.remove(tag.id) }
                                    }
                                ))
                            }
                        }
                    }

                    if !collections.isEmpty {
                        Section("Add to Collections") {
                            ForEach(collections, id: \.id) { col in
                                Toggle(UserCollectionOverlayStore.shared.displayName(for: col), isOn: Binding(
                                    get: { selectedCollectionIDs.contains(col.id) },
                                    set: { on in
                                        if on { selectedCollectionIDs.insert(col.id) } else { selectedCollectionIDs.remove(col.id) }
                                    }
                                ))
                            }
                        }
                    }
                }
                .formStyle(.grouped)
            }
        } footer: {
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button(selectedBookIDs.isEmpty ? "Apply" : "Apply to \(selectedBookIDs.count)") {
                applyPatch()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(selectedBookIDs.isEmpty || !hasPendingChanges)
        }
        .moonReaderErrorAlert(title: "Bulk Edit Error", message: $errorMessage)
    }

    private func applyPatch() {
        let trimmedAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPublisher = publisher.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try bulkUpdateBooks(
                patch: BulkMetadataPatch(
                    bookIds: Array(selectedBookIDs),
                    author: trimmedAuthor.isEmpty ? nil : trimmedAuthor,
                    publisher: trimmedPublisher.isEmpty ? nil : trimmedPublisher,
                    addTagIds: Array(selectedTagIDs),
                    addCollectionIds: Array(selectedCollectionIDs)
                )
            )
            onSaved()
            dismiss()
        } catch {
            errorMessage = MoonReaderErrorFormatter.message(for: error)
        }
    }
}

enum SmartRuleReadingStatus: String, CaseIterable, Identifiable {
    case any = "Any"
    case unread = "Unread"
    case inProgress = "In Progress"

    var id: String { rawValue }
}

struct SmartCollectionValidation {
    static func validate(name: String, existingNames: [String]) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Enter a smart collection name."
        }
        if existingNames.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return "A smart collection named “\(trimmed)” already exists."
        }
        return nil
    }
}

struct SmartCollectionEditorSheet: View {
    let tags: [TagRecord]
    var existingNames: [String] = []
    let onCreated: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var queryText = ""
    @State private var authorFilter = ""
    @State private var selectedTagID = ""
    @State private var readingStatus: SmartRuleReadingStatus = .any
    @State private var errorMessage: String?

    private var nameValidationError: String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        return SmartCollectionValidation.validate(name: trimmed, existingNames: existingNames)
    }

    private var canCreate: Bool {
        SmartCollectionValidation.validate(name: name, existingNames: existingNames) == nil
    }

    var body: some View {
        MoonReaderSheetContainer(
            title: "New Smart Collection",
            subtitle: "Match library books dynamically by metadata or reading status.",
            minWidth: 460,
            minHeight: 420
        ) {
            Form {
                Section("Rule Name") {
                    TextField("Smart Collection Name", text: $name)
                    if let nameValidationError {
                        Text(nameValidationError)
                            .font(MoonReaderTypography.captionMeta)
                            .foregroundStyle(.red)
                    }
                }

                Section("Criteria") {
                    TextField("Search text contains", text: $queryText)
                    TextField("Author contains", text: $authorFilter)

                    if !tags.isEmpty {
                        Picker("Tag", selection: $selectedTagID) {
                            Text("Any Tag").tag("")
                            ForEach(tags, id: \.id) { tag in
                                Text(tag.name).tag(tag.id)
                            }
                        }
                    }

                    Picker("Reading Status", selection: $readingStatus) {
                        ForEach(SmartRuleReadingStatus.allCases) { status in
                            Text(status.rawValue).tag(status)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
            .formStyle(.grouped)
        } footer: {
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button("Create") { saveRule() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreate)
        }
        .moonReaderErrorAlert(title: "Smart Collection Error", message: $errorMessage)
    }

    private func saveRule() {
        if let issue = SmartCollectionValidation.validate(name: name, existingNames: existingNames) {
            errorMessage = issue
            return
        }
        do {
            _ = try createSmartCollection(
                input: NewSmartCollection(
                    name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                    queryText: queryText.trimmingCharacters(in: .whitespacesAndNewlines),
                    formatFilter: .epub,
                    authorFilter: authorFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? nil
                        : authorFilter.trimmingCharacters(in: .whitespacesAndNewlines),
                    tagId: selectedTagID.isEmpty ? nil : selectedTagID,
                    unreadOnly: readingStatus == .unread,
                    inProgressOnly: readingStatus == .inProgress
                )
            )
            onCreated()
            dismiss()
        } catch {
            errorMessage = MoonReaderErrorFormatter.message(for: error)
        }
    }
}

private enum CatalogServerKind: String, CaseIterable, Identifiable {
    case opds = "OPDS Feed"
    case calibre = "Calibre Server"

    var id: String { rawValue }
}

struct CatalogBrowserView: View {
    let onImported: () -> Void
    @StateObject private var settings = CatalogNetworkSettingsStore()
    @State private var serverKind: CatalogServerKind = .opds
    @State private var urlInput = ""
    @State private var feedTitle = ""
    @State private var entries: [OpdsEntry] = []
    @State private var nextPageURL: String?
    @State private var isLoading = false
    @State private var activeDownloadHrefs: Set<String> = []
    @State private var statusBanner: (message: String, tone: NoticeTone)?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: MoonReaderSpacing.md) {
                HStack(spacing: MoonReaderSpacing.md) {
                    Picker("Type", selection: $serverKind) {
                        ForEach(CatalogServerKind.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)

                    TextField(
                        serverKind == .opds ? "https://example.org/opds" : "http://localhost:8080",
                        text: $urlInput
                    )
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { loadCatalog() }

                    Button("Connect") {
                        loadCatalog()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isLoading || urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if !settings.isExplicitNetworkEnabled {
                    MoonReaderNoticeBanner(
                        systemImage: "network.slash",
                        message: "Network catalog access is off by default. Enable explicit OPDS/Calibre access to connect.",
                        tone: .warning
                    ) {
                        Button("Enable Now") {
                            settings.isExplicitNetworkEnabled = true
                        }
                        .controlSize(.small)
                    }
                }

                if let statusBanner {
                    MoonReaderNoticeBanner(
                        systemImage: statusBanner.tone == .error ? "exclamationmark.triangle" : "checkmark.circle",
                        message: statusBanner.message,
                        tone: statusBanner.tone
                    ) {
                        Button("Dismiss") {
                            self.statusBanner = nil
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                    }
                }
            }
            .padding(MoonReaderSpacing.lg)
            .background(.bar)

            Divider()

            if isLoading {
                MoonReaderLoadingState(message: "Fetching catalog…")
            } else if entries.isEmpty {
                MoonReaderEmptyState(
                    title: "Browse OPDS or Calibre Catalogs",
                    systemImage: "books.vertical.circle",
                    message: "Requests occur only when you explicitly click Connect or Import."
                )
            } else {
                List(entries, id: \.id) { entry in
                    HStack(alignment: .top, spacing: MoonReaderSpacing.md) {
                        VStack(alignment: .leading, spacing: MoonReaderSpacing.xxs) {
                            Text(entry.title).font(MoonReaderTypography.listTitle)
                            if let author = entry.author {
                                Text(author)
                                    .font(MoonReaderTypography.captionMeta)
                                    .foregroundStyle(.secondary)
                            }
                            if let summary = entry.summary {
                                Text(summary)
                                    .font(MoonReaderTypography.captionMeta)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                        if let navHref = entry.navigationHref {
                            Button("Open") {
                                urlInput = navHref
                                loadCatalog()
                            }
                            .controlSize(.small)
                        }
                        let epubLinks = entry.links.filter { CatalogClient.isEpubAcquisition($0) }
                        ForEach(epubLinks.prefix(1), id: \.href) { link in
                            if activeDownloadHrefs.contains(link.href) {
                                ProgressView()
                                    .controlSize(.small)
                                    .padding(.horizontal, MoonReaderSpacing.sm)
                            } else {
                                Button(link.title ?? "Import EPUB") {
                                    downloadEntry(entry: entry, link: link)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(.vertical, MoonReaderSpacing.xxs)
                }
                .listStyle(.inset)

                if let nextPageURL {
                    Divider()
                    HStack {
                        Spacer()
                        Button("Next Page") {
                            urlInput = nextPageURL
                            loadCatalog()
                        }
                    }
                    .padding(MoonReaderSpacing.md)
                }
            }
        }
        .navigationTitle(feedTitle.isEmpty ? "Online Catalogs" : feedTitle)
        .onAppear {
            if urlInput.isEmpty {
                urlInput = serverKind == .opds ? settings.lastOpdsURL : settings.lastCalibreURL
            }
        }
        .onChange(of: serverKind) { newKind in
            urlInput = newKind == .opds ? settings.lastOpdsURL : settings.lastCalibreURL
        }
        .moonReaderErrorAlert(title: "Catalog Error", message: $errorMessage)
    }

    private func loadCatalog() {
        let raw = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        isLoading = true
        statusBanner = nil
        let kind = serverKind
        let enabled = settings.isExplicitNetworkEnabled

        if kind == .opds { settings.lastOpdsURL = raw } else { settings.lastCalibreURL = raw }

        Task {
            do {
                if kind == .opds {
                    let feed = try await CatalogClient.fetchOPDS(urlString: raw, explicitNetworkEnabled: enabled)
                    await MainActor.run {
                        isLoading = false
                        feedTitle = feed.title
                        entries = feed.entries
                        nextPageURL = feed.nextPageUrl
                    }
                } else {
                    let items = try await CatalogClient.fetchCalibreCatalog(baseURLString: raw, explicitNetworkEnabled: enabled)
                    await MainActor.run {
                        isLoading = false
                        feedTitle = "Calibre Library"
                        entries = items
                        nextPageURL = nil
                    }
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                    let msg = MoonReaderErrorFormatter.message(for: error)
                    statusBanner = (msg, .error)
                    errorMessage = msg
                }
            }
        }
    }

    private func downloadEntry(entry: OpdsEntry, link: OpdsAcquisitionLink) {
        activeDownloadHrefs.insert(link.href)
        statusBanner = ("Downloading “\(entry.title)”…", .info)
        let enabled = settings.isExplicitNetworkEnabled
        Task {
            do {
                let imported = try await CatalogClient.downloadAndImport(
                    link: link,
                    suggestedTitle: entry.title,
                    explicitNetworkEnabled: enabled
                )
                await MainActor.run {
                    activeDownloadHrefs.remove(link.href)
                    statusBanner = ("Imported “\(imported.title)” into your local library.", .info)
                    onImported()
                }
            } catch {
                await MainActor.run {
                    activeDownloadHrefs.remove(link.href)
                    let msg = MoonReaderErrorFormatter.message(for: error)
                    statusBanner = (msg, .error)
                    errorMessage = msg
                }
            }
        }
    }
}
