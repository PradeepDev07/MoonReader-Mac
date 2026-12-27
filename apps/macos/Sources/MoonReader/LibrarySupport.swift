import AppKit
import MoonReaderCore
import SwiftUI

enum LibraryViewMode: String, CaseIterable, Identifiable {
    case grid = "Grid"
    case list = "List"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .list: "list.bullet"
        }
    }
}

enum LibrarySortOption: String, CaseIterable, Identifiable {
    case recentlyAdded = "Recently Added"
    case title = "Title"
    case author = "Author"
    case progress = "Progress"

    var id: String { rawValue }
}

enum LibraryStatusFilter: String, CaseIterable, Identifiable {
    case all = "All Books"
    case unread = "Unread"
    case inProgress = "In Progress"
    case finished = "Finished"

    var id: String { rawValue }
}

/// Manages manual collection rename and soft-delete overlays without altering
/// the Rust SQLite schema or UniFFI ABI.
final class UserCollectionOverlayStore {
    static let shared = UserCollectionOverlayStore()

    private let defaults: UserDefaults
    private let renamedKey = "moonreader.collections.renamedNames"
    private let hiddenKey = "moonreader.collections.hiddenIDs"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var renamedNames: [String: String] {
        get { defaults.dictionary(forKey: renamedKey) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: renamedKey) }
    }

    var hiddenIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: hiddenKey) ?? []) }
        set { defaults.set(Array(newValue), forKey: hiddenKey) }
    }

    func displayName(for collection: CollectionRecord) -> String {
        let custom = renamedNames[collection.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? collection.name : custom
    }

    func visibleCollections(from raw: [CollectionRecord]) -> [CollectionRecord] {
        let hidden = hiddenIDs
        return raw
            .filter { !hidden.contains($0.id) }
            .sorted { displayName(for: $0).localizedCaseInsensitiveCompare(displayName(for: $1)) == .orderedAscending }
    }

    func rename(collectionID: String, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var map = renamedNames
        map[collectionID] = trimmed
        renamedNames = map
    }

    func hide(collectionID: String) {
        var hidden = hiddenIDs
        hidden.insert(collectionID)
        hiddenIDs = hidden
        var map = renamedNames
        map.removeValue(forKey: collectionID)
        renamedNames = map
    }

    func unhide(collectionID: String, displayName: String? = nil) {
        var hidden = hiddenIDs
        hidden.remove(collectionID)
        hiddenIDs = hidden
        if let displayName {
            rename(collectionID: collectionID, to: displayName)
        }
    }
}

/// Shared Grid/List book browser with keyboard navigation (arrows, Return, ⌘O)
/// compatible with macOS 13+.
struct LibraryBooksCollectionView<ContextMenuContent: View>: View {
    let books: [BookRecord]
    let progressByBookID: [String: Double]
    let secondaryDetailsByBookID: [String: String]
    let viewMode: LibraryViewMode
    let actionTitle: String
    @Binding var selectedBookID: String?
    let onOpenBook: (BookRecord) -> Void
    @ViewBuilder let contextMenuContent: (BookRecord) -> ContextMenuContent

    @State private var containerWidth: CGFloat = 960

    init(
        books: [BookRecord],
        progressByBookID: [String: Double],
        secondaryDetailsByBookID: [String: String] = [:],
        viewMode: LibraryViewMode,
        actionTitle: String = "Read",
        selectedBookID: Binding<String?>,
        onOpenBook: @escaping (BookRecord) -> Void,
        @ViewBuilder contextMenuContent: @escaping (BookRecord) -> ContextMenuContent
    ) {
        self.books = books
        self.progressByBookID = progressByBookID
        self.secondaryDetailsByBookID = secondaryDetailsByBookID
        self.viewMode = viewMode
        self.actionTitle = actionTitle
        self._selectedBookID = selectedBookID
        self.onOpenBook = onOpenBook
        self.contextMenuContent = contextMenuContent
    }

    private var estimatedGridColumns: Int {
        let usable = max(1, containerWidth - MoonReaderSpacing.xl * 2)
        let perCol = MoonReaderMetrics.gridMinColumnWidth + MoonReaderSpacing.lg
        return max(1, Int((usable + MoonReaderSpacing.lg) / perCol))
    }

    var body: some View {
        GeometryReader { proxy in
            Group {
                if viewMode == .grid {
                    ScrollViewReader { scrollProxy in
                        ScrollView {
                            LazyVGrid(
                                columns: [
                                    GridItem(
                                        .adaptive(minimum: MoonReaderMetrics.gridMinColumnWidth, maximum: 188),
                                        spacing: MoonReaderSpacing.lg,
                                        alignment: .top
                                    )
                                ],
                                spacing: MoonReaderSpacing.xl
                            ) {
                                ForEach(books, id: \.id) { book in
                                    BookGridCard(
                                        book: book,
                                        progressFraction: progressByBookID[book.id],
                                        isSelected: selectedBookID == book.id,
                                        onSelect: { selectedBookID = book.id },
                                        onOpen: { onOpenBook(book) }
                                    ) {
                                        contextMenuContent(book)
                                    }
                                    .id(book.id)
                                    .contextMenu {
                                        contextMenuContent(book)
                                    }
                                }
                            }
                            .padding(MoonReaderSpacing.xl)
                        }
                        .background(MoonReaderColors.windowBackground)
                        .onTapGesture {
                            selectedBookID = nil
                        }
                        .onChange(of: selectedBookID) { newID in
                            if let newID {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    scrollProxy.scrollTo(newID, anchor: .center)
                                }
                            }
                        }
                    }
                } else {
                    List(books, id: \.id, selection: $selectedBookID) { book in
                        BookListRow(
                            book: book,
                            progressFraction: progressByBookID[book.id],
                            secondaryDetail: secondaryDetailsByBookID[book.id],
                            isSelected: false,
                            actionTitle: actionTitle,
                            onSelect: { selectedBookID = book.id },
                            onOpen: { onOpenBook(book) }
                        )
                        .tag(book.id)
                        .listRowSeparator(.visible)
                        .contextMenu {
                            contextMenuContent(book)
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .background(
                LibraryKeyboardMonitor(
                    isEnabled: !books.isEmpty,
                    onMove: { delta in moveSelection(delta: delta) },
                    onReturn: { openSelectedBook() }
                )
            )
            .onAppear { containerWidth = proxy.size.width }
            .onChange(of: proxy.size.width) { newWidth in
                containerWidth = newWidth
            }
        }
    }

    private func moveSelection(delta: MoveDirection) {
        guard !books.isEmpty else { return }
        guard let currentID = selectedBookID,
              let index = books.firstIndex(where: { $0.id == currentID })
        else {
            selectedBookID = books.first?.id
            return
        }

        let cols = viewMode == .grid ? estimatedGridColumns : 1
        let step: Int = switch delta {
        case .left: -1
        case .right: 1
        case .up: -cols
        case .down: cols
        }
        let target = max(0, min(books.count - 1, index + step))
        selectedBookID = books[target].id
    }

    private func openSelectedBook() {
        guard let selectedBookID,
              let book = books.first(where: { $0.id == selectedBookID })
        else { return }
        onOpenBook(book)
    }
}

private enum MoveDirection {
    case left, right, up, down
}

/// Scoped local key monitor active only when our window is key, no sheet is open,
/// and the user is not typing in a text input or search field.
private struct LibraryKeyboardMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let onMove: (MoveDirection) -> Void
    let onReturn: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled, onMove: onMove, onReturn: onReturn)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onMove = onMove
        context.coordinator.onReturn = onReturn
        context.coordinator.hostView = nsView
    }

    final class Coordinator {
        var isEnabled: Bool
        var onMove: (MoveDirection) -> Void
        var onReturn: () -> Void
        weak var hostView: NSView?
        private var monitor: Any?

        init(isEnabled: Bool, onMove: @escaping (MoveDirection) -> Void, onReturn: @escaping () -> Void) {
            self.isEnabled = isEnabled
            self.onMove = onMove
            self.onReturn = onReturn
        }

        func attach(to view: NSView) {
            self.hostView = view
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.shouldHandle(event: event) else { return event }
                switch event.keyCode {
                case 36, 76: // Return / Enter
                    self.onReturn()
                    return nil
                case 123: // Left
                    self.onMove(.left)
                    return nil
                case 124: // Right
                    self.onMove(.right)
                    return nil
                case 126: // Up
                    self.onMove(.up)
                    return nil
                case 125: // Down
                    self.onMove(.down)
                    return nil
                default:
                    return event
                }
            }
        }

        private func shouldHandle(event: NSEvent) -> Bool {
            guard isEnabled,
                  let window = hostView?.window,
                  window.isKeyWindow,
                  window.attachedSheet == nil,
                  event.window === window
            else { return false }

            // Never steal key events when typing in any text field, search bar, or sidebar.
            if let responder = window.firstResponder {
                if responder is NSText || responder is NSTextView {
                    return false
                }
                if let view = responder as? NSView {
                    var cursor: NSView? = view
                    while let current = cursor {
                        if current is NSSearchField || current is NSTextField {
                            return false
                        }
                        if String(describing: type(of: current)).contains("Sidebar") {
                            return false
                        }
                        cursor = current.superview
                    }
                }
            }

            let mods = event.modifierFlags.intersection([.command, .option, .control])
            return mods.isEmpty
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }
}
