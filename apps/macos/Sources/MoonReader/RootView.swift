import AppKit
import MoonReaderCore
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @State private var selection: NavigationItem? = .library
    @State private var coreInfo = appInfo()
    @State private var books: [BookRecord] = []
    @State private var scopedURLs: [String: URL] = [:]
    @State private var errorMessage: String?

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
                EmptyStateView(title: "No collections", systemImage: "square.grid.2x2")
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
            List(books, id: \.id) { book in
                HStack(spacing: 12) {
                    Image(systemName: symbol(for: book.format))
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                        .frame(width: 40)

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
                    Button("Remove from Library", role: .destructive) {
                        removeBook(book)
                    }
                }
            }
            .listStyle(.inset)
            .navigationTitle("Library (\(books.count))")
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
                scopedURLs[book.id] = url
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