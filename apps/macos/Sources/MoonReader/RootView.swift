import SwiftUI

struct RootView: View {
    @State private var selection: NavigationItem? = .library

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
                ContentUnavailableView(
                    "Your library is empty",
                    systemImage: "books.vertical",
                    description: Text("Import EPUB, PDF and other supported books to get started.")
                )
            case .recent:
                ContentUnavailableView("No recent books", systemImage: "clock")
            case .collections:
                ContentUnavailableView("No collections", systemImage: "square.grid.2x2")
            case .settings:
                ContentUnavailableView("Settings", systemImage: "gearshape")
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: {}) {
                    Label("Import Books", systemImage: "plus")
                }
                .help("Book import will be implemented in the library milestone.")
            }
        }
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
