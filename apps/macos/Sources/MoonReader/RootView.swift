import MoonReaderCore
import SwiftUI

struct RootView: View {
    @State private var selection: NavigationItem? = .library
    @State private var coreInfo = appInfo()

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
                EmptyStateView(
                    title: "Your library is empty",
                    systemImage: "books.vertical",
                    message: "Import EPUB, PDF and other supported books to get started."
                )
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
                Button(action: {}) {
                    Label("Import Books", systemImage: "plus")
                }
                .help("Book import will be implemented in the library milestone.")
            }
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
