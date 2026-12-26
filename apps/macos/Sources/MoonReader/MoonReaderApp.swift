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
        }

        WindowGroup("Reader", id: "reader-window", for: String.self) { $bookID in
            ReaderWindowHostView(bookID: bookID)
                .frame(
                    minWidth: MoonReaderMetrics.mainWindowMinWidth,
                    minHeight: MoonReaderMetrics.mainWindowMinHeight
                )
        }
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
                loadedBook = match
            } else {
                loadError = "The selected book could not be found in the library."
            }
        } catch {
            loadError = error.localizedDescription
        }
    }
}
