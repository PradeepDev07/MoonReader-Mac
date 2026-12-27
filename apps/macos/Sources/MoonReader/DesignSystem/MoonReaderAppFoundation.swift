import AppKit
import Foundation
import MoonReaderCore
import SwiftUI

private struct StandaloneWindowKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var moonReaderStandaloneWindow: Bool {
        get { self[StandaloneWindowKey.self] }
        set { self[StandaloneWindowKey.self] = newValue }
    }
}

extension Notification.Name {
    static let moonReaderImportBooksRequested = Notification.Name("moonreader.importBooksRequested")
    static let moonReaderOpenSelectedRequested = Notification.Name("moonreader.openSelectedRequested")
    static let moonReaderLibraryDidMutate = Notification.Name("moonreader.libraryDidMutate")
    static let moonReaderToggleDistractionFreeRequested = Notification.Name("moonreader.toggleDistractionFreeRequested")
}

/// Shared security-scoped bookmark resolver so both the main library window and
/// standalone reader windows retain sandboxed read access across app relaunches.
@MainActor
final class SecurityScopedBookmarkStore {
    static let shared = SecurityScopedBookmarkStore()

    private var activeURLs: [String: URL] = [:]

    private init() {}

    @discardableResult
    func ensureAccess(for book: BookRecord) -> String? {
        if activeURLs[book.id] != nil {
            return nil
        }
        return restoreBookmark(for: book)
    }

    func restoreAccess(for books: [BookRecord]) -> [String] {
        var warnings: [String] = []
        for book in books where activeURLs[book.id] == nil {
            if let warning = restoreBookmark(for: book) {
                warnings.append(warning)
            }
        }
        return warnings
    }

    func releaseAccess(forBookID bookID: String) {
        if let url = activeURLs.removeValue(forKey: bookID) {
            url.stopAccessingSecurityScopedResource()
        }
    }

    private func restoreBookmark(for book: BookRecord) -> String? {
        do {
            guard
                let encoded = try getBookmark(bookId: book.id),
                let data = Data(base64Encoded: encoded)
            else {
                return nil
            }

            var isStale = false
            let url = try URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            guard url.startAccessingSecurityScopedResource() else {
                return nil
            }
            activeURLs[book.id] = url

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
            return nil
        } catch {
            return "Could not restore access to \(book.title): \(MoonReaderErrorFormatter.message(for: error))"
        }
    }
}

/// Persists extended per-book EPUB appearance attributes that sit outside the
/// stable Rust UniFFI `BookPreferences` record.
struct BookExtendedPreferences: Codable, Equatable {
    static let schemaVersion = 1

    var version: Int = schemaVersion
    var usePublisherFormatting: Bool = false
    var textAlignmentRaw: String = "Default"
    var paragraphSpacingEm: Double = 0.85
    var brightness: Double = 1.0

    static let `default` = BookExtendedPreferences()

    func sanitized() -> BookExtendedPreferences {
        var copy = self
        copy.version = Self.schemaVersion
        copy.paragraphSpacingEm = min(1.60, max(0.35, paragraphSpacingEm))
        copy.brightness = min(1.0, max(0.55, brightness))
        if textAlignmentRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            copy.textAlignmentRaw = "Default"
        }
        return copy
    }
}

final class BookExtendedPreferencesStore {
    static let shared = BookExtendedPreferencesStore()

    private let defaults: UserDefaults
    private let keyPrefix = "moonreader.bookExtendedPreferences."

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load(bookID: String) -> BookExtendedPreferences {
        guard
            let data = defaults.data(forKey: keyPrefix + bookID),
            let decoded = try? JSONDecoder().decode(BookExtendedPreferences.self, from: data)
        else {
            return .default
        }
        return decoded.sanitized()
    }

    func save(_ prefs: BookExtendedPreferences, bookID: String) {
        let clean = prefs.sanitized()
        guard let data = try? JSONEncoder().encode(clean) else { return }
        defaults.set(data, forKey: keyPrefix + bookID)
    }
}

struct MoonReaderCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Import Books…") {
                NotificationCenter.default.post(name: .moonReaderImportBooksRequested, object: nil)
            }
            .keyboardShortcut("i", modifiers: [.command])

            Button("Open Selected Book") {
                NotificationCenter.default.post(name: .moonReaderOpenSelectedRequested, object: nil)
            }
            .keyboardShortcut("o", modifiers: [.command])
        }

        CommandGroup(after: .sidebar) {
            Button("Toggle Distraction-Free Reading") {
                NotificationCenter.default.post(name: .moonReaderToggleDistractionFreeRequested, object: nil)
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
        }
    }
}
