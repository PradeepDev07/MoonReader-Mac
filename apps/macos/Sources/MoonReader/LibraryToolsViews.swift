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
        if lowerType.contains("pdf") { return "pdf" }
        if lowerType.contains("comicbook") || lowerType.contains("cbz") { return "cbz" }
        if lowerType.contains("fictionbook") || lowerType.contains("fb2") { return "fb2" }
        let pathExt = url.pathExtension.lowercased()
        return pathExt.isEmpty ? "epub" : pathExt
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
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if groups.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.seal")
                            .font(.largeTitle)
                            .foregroundStyle(.green)
                        Text("No duplicate books detected")
                            .font(.headline)
                        Text("Exact BLAKE3 hashes and normalized title/author matches are checked automatically.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                } else {
                    List(groups, id: \.groupKey) { group in
                        Section(header: Text(label(for: group.reason))) {
                            ForEach(group.books, id: \.id) { book in
                                HStack {
                                    Image(systemName: selectedPrimary(for: group) == book.id ? "largecircle.fill.circle" : "circle")
                                        .foregroundStyle(Color.accentColor)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(book.title).font(.headline)
                                        Text("\(book.format.displayName) · \(ByteCountFormatter.string(fromByteCount: Int64(book.fileSize), countStyle: .file)) · \(book.filePath)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedPrimaryByGroup[group.groupKey] = book.id
                                }
                            }
                            Button("Merge Group into Selected Primary") {
                                merge(group: group)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                }
            }
            .navigationTitle("Duplicate Manager")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Duplicate Merge Error", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .frame(minWidth: 540, minHeight: 420)
        .onAppear(perform: reload)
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
            groups = try findDuplicateGroups()
        } catch {
            errorMessage = String(describing: error)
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
            errorMessage = String(describing: error)
        }
    }
}

struct BulkEditMetadataSheet: View {
    let books: [BookRecord]
    let tags: [TagRecord]
    let collections: [CollectionRecord]
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedBookIDs: Set<String> = []
    @State private var author = ""
    @State private var publisher = ""
    @State private var selectedTagIDs: Set<String> = []
    @State private var selectedCollectionIDs: Set<String> = []
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Select Books (\(selectedBookIDs.count) selected)") {
                    List(books, id: \.id) { book in
                        Toggle(book.title, isOn: Binding(
                            get: { selectedBookIDs.contains(book.id) },
                            set: { on in
                                if on { selectedBookIDs.insert(book.id) } else { selectedBookIDs.remove(book.id) }
                            }
                        ))
                    }
                    .frame(height: 150)
                }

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
                            Toggle(col.name, isOn: Binding(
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
            .navigationTitle("Bulk Edit Metadata")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { applyPatch() }
                        .disabled(selectedBookIDs.isEmpty)
                }
            }
            .alert("Bulk Edit Error", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .frame(minWidth: 500, minHeight: 480)
        .onAppear {
            selectedBookIDs = Set(books.map(\.id))
        }
    }

    private func applyPatch() {
        do {
            _ = try bulkUpdateBooks(
                patch: BulkMetadataPatch(
                    bookIds: Array(selectedBookIDs),
                    author: author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : author,
                    publisher: publisher.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : publisher,
                    addTagIds: Array(selectedTagIDs),
                    addCollectionIds: Array(selectedCollectionIDs)
                )
            )
            onSaved()
            dismiss()
        } catch {
            errorMessage = String(describing: error)
        }
    }
}

struct SmartCollectionEditorSheet: View {
    let tags: [TagRecord]
    let onCreated: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var queryText = ""
    @State private var authorFilter = ""
    @State private var formatSelection = "Any"
    @State private var selectedTagID = ""
    @State private var unreadOnly = false
    @State private var inProgressOnly = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Smart Collection Name", text: $name)
                TextField("Search text contains", text: $queryText)
                TextField("Author contains", text: $authorFilter)

                Picker("Format", selection: $formatSelection) {
                    Text("Any Format").tag("Any")
                    ForEach(["EPUB", "PDF", "CBZ", "FB2", "RTF", "DOCX", "ODT", "TXT", "Markdown", "HTML"], id: \.self) { fmt in
                        Text(fmt).tag(fmt)
                    }
                }

                if !tags.isEmpty {
                    Picker("Tag", selection: $selectedTagID) {
                        Text("Any Tag").tag("")
                        ForEach(tags, id: \.id) { tag in
                            Text(tag.name).tag(tag.id)
                        }
                    }
                }

                Toggle("Unread books only", isOn: $unreadOnly)
                Toggle("Currently in progress only", isOn: $inProgressOnly)
            }
            .formStyle(.grouped)
            .navigationTitle("New Smart Collection")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { saveRule() }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("Smart Collection Error", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .frame(minWidth: 420, minHeight: 380)
    }

    private func saveRule() {
        let formatFilter: BookFormat? = switch formatSelection {
        case "EPUB": .epub
        case "PDF": .pdf
        case "CBZ": .cbz
        case "FB2": .fb2
        case "RTF": .rtf
        case "DOCX": .docx
        case "ODT": .odt
        case "TXT": .text
        case "Markdown": .markdown
        case "HTML": .html
        default: nil
        }
        do {
            _ = try createSmartCollection(
                input: NewSmartCollection(
                    name: name,
                    queryText: queryText,
                    formatFilter: formatFilter,
                    authorFilter: authorFilter.isEmpty ? nil : authorFilter,
                    tagId: selectedTagID.isEmpty ? nil : selectedTagID,
                    unreadOnly: unreadOnly,
                    inProgressOnly: inProgressOnly
                )
            )
            onCreated()
            dismiss()
        } catch {
            errorMessage = String(describing: error)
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
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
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
                .disabled(isLoading || urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !settings.isExplicitNetworkEnabled {
                HStack {
                    Image(systemName: "network.slash")
                    Text("Network catalog access is disabled by default. Enable explicit OPDS/Calibre access in Settings to connect.")
                        .font(.caption)
                    Spacer()
                    Button("Enable Now") {
                        settings.isExplicitNetworkEnabled = true
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .background(.orange.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if isLoading {
                ProgressView("Fetching catalog…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "books.vertical.circle")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Browse OPDS or Calibre Catalogs")
                        .font(.headline)
                    Text("Requests occur only when you explicitly click Connect or Download.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(entries, id: \.id) { entry in
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.title).font(.headline)
                            if let author = entry.author {
                                Text(author).font(.caption).foregroundStyle(.secondary)
                            }
                            if let summary = entry.summary {
                                Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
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
                        ForEach(entry.links.prefix(2), id: \.href) { link in
                            Button(link.title ?? "Import") {
                                downloadEntry(entry: entry, link: link)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)

                if let nextPageURL {
                    HStack {
                        Spacer()
                        Button("Next Page") {
                            urlInput = nextPageURL
                            loadCatalog()
                        }
                    }
                }
            }
        }
        .padding()
        .navigationTitle(feedTitle.isEmpty ? "Online Catalogs" : feedTitle)
        .onAppear {
            if urlInput.isEmpty {
                urlInput = serverKind == .opds ? settings.lastOpdsURL : settings.lastCalibreURL
            }
        }
        .onChange(of: serverKind) { newKind in
            urlInput = newKind == .opds ? settings.lastOpdsURL : settings.lastCalibreURL
        }
        .alert("Catalog Error", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func loadCatalog() {
        let raw = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        isLoading = true
        statusMessage = nil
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
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func downloadEntry(entry: OpdsEntry, link: OpdsAcquisitionLink) {
        isLoading = true
        statusMessage = "Downloading \(entry.title)…"
        let enabled = settings.isExplicitNetworkEnabled
        Task {
            do {
                let imported = try await CatalogClient.downloadAndImport(
                    link: link,
                    suggestedTitle: entry.title,
                    explicitNetworkEnabled: enabled
                )
                await MainActor.run {
                    isLoading = false
                    statusMessage = "Imported “\(imported.title)” into local library."
                    onImported()
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                    statusMessage = nil
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
