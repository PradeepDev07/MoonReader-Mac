import MoonReaderCore
import SwiftUI

@main
struct MoonReaderApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
                .frame(
                    minWidth: MoonReaderMetrics.mainWindowMinWidth,
                    minHeight: MoonReaderMetrics.mainWindowMinHeight
                )
        }
        .commands {
            SidebarCommands()
            MoonReaderCommands()
        }

        WindowGroup("Reader", id: "reader-window", for: String.self) { $bookID in
            ReaderWindowHostView(bookID: bookID)
                .frame(
                    minWidth: MoonReaderMetrics.mainWindowMinWidth,
                    minHeight: MoonReaderMetrics.mainWindowMinHeight
                )
        }

        Settings {
            SettingsWindowSceneView()
        }
    }
}

private struct SettingsWindowSceneView: View {
    @AppStorage("moonreader.appAppearance") private var appAppearanceRaw = AppAppearancePreference.system.rawValue
    @State private var info = appInfo()

    private var preferredAppearance: AppAppearancePreference {
        AppAppearancePreference(rawValue: appAppearanceRaw) ?? .system
    }

    var body: some View {
        SettingsView(info: info) {
            NotificationCenter.default.post(name: .moonReaderLibraryDidMutate, object: nil)
        }
        .frame(
            minWidth: MoonReaderMetrics.settingsWindowMinWidth,
            idealWidth: 720,
            minHeight: MoonReaderMetrics.settingsWindowMinHeight,
            idealHeight: 540
        )
        .preferredColorScheme(preferredAppearance.preferredColorScheme)
    }
}

private struct ReaderWindowHostView: View {
    let bookID: String?
    @AppStorage("moonreader.appAppearance") private var appAppearanceRaw = AppAppearancePreference.system.rawValue
    @Environment(\.dismiss) private var dismiss
    @State private var loadedBook: BookRecord?
    @State private var loadError: String?

    private var preferredAppearance: AppAppearancePreference {
        AppAppearancePreference(rawValue: appAppearanceRaw) ?? .system
    }

    var body: some View {
        Group {
            if let book = loadedBook {
                ReaderWorkspaceSwitchView(book: book, onBackToLibrary: { dismiss() })
                    .environment(\.moonReaderStandaloneWindow, true)
            } else if let loadError {
                MoonReaderErrorState(
                    title: "Could Not Open Window",
                    message: loadError,
                    systemImage: "book.closed",
                    retryTitle: "Close",
                    retryAction: { dismiss() }
                )
            } else {
                MoonReaderLoadingState(message: "Opening book…")
            }
        }
        .preferredColorScheme(preferredAppearance.preferredColorScheme)
        .onAppear(perform: loadBook)
    }

    private func loadBook() {
        guard let bookID else {
            loadError = "No book was selected."
            return
        }
        do {
            let books = try listBooks()
            if let match = books.first(where: { $0.id == bookID }) {
                guard match.format == .epub else {
                    loadError = "MoonReader Mac is an EPUB reader. Non-EPUB files in your legacy catalog remain untouched on disk."
                    return
                }
                _ = SecurityScopedBookmarkStore.shared.ensureAccess(for: match)
                loadedBook = match
            } else {
                loadError = "The selected book could not be found in the library."
            }
        } catch {
            loadError = MoonReaderErrorFormatter.message(for: error)
        }
    }
}
