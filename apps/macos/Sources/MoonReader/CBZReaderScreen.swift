import AppKit
import MoonReaderCore
import SwiftUI

enum CBZSpreadHelper {
    static func pageIndices(currentIndex: Int, twoPageMode: Bool, totalPages: Int) -> [Int] {
        guard totalPages > 0 else { return [] }
        let clamped = max(0, min(totalPages - 1, currentIndex))
        if twoPageMode && clamped + 1 < totalPages {
            return [clamped, clamped + 1]
        }
        return [clamped]
    }

    static func step(from currentIndex: Int, delta: Int, twoPageMode: Bool, totalPages: Int) -> Int {
        guard totalPages > 0 else { return 0 }
        let stride = twoPageMode ? 2 : 1
        return max(0, min(totalPages - 1, currentIndex + delta * stride))
    }
}

private enum CBZFitMode: String, CaseIterable, Identifiable {
    case fitWindow = "Fit Window"
    case fitWidth = "Fit Width"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .fitWindow: "arrow.up.left.and.arrow.down.right"
        case .fitWidth: "arrow.left.and.right"
        }
    }
}

struct CBZReaderScreen: View {
    let book: BookRecord
    @Environment(\.dismiss) private var dismiss

    @State private var contents: CbzContents?
    @State private var currentIndex = 0
    @State private var twoPageMode = false
    @State private var fitMode: CBZFitMode = .fitWindow
    @State private var leftImage: NSImage?
    @State private var rightImage: NSImage?
    @State private var errorMessage: String?
    @State private var sessionStartedAt = Date()

    var body: some View {
        Group {
            if let contents {
                VStack(spacing: 0) {
                    controls(contents: contents)
                    Divider()
                    pageCanvas
                    Divider()
                    ReaderFooterBar(
                        leadingText: contents.title,
                        detailItems: [
                            "\(progressPercent(contents: contents))% complete",
                            "Page \(currentIndex + 1) of \(contents.pages.count)"
                        ]
                    )
                }
            } else if let errorMessage {
                MoonReaderErrorState(
                    title: "Could Not Open CBZ",
                    message: errorMessage,
                    systemImage: "photo.on.rectangle.angled",
                    retryTitle: "Close",
                    retryAction: { dismiss() }
                )
            } else {
                MoonReaderLoadingState(message: "Loading comic…")
            }
        }
        .navigationTitle(book.title)
        .frame(
            minWidth: MoonReaderMetrics.readerSheetMinWidth,
            minHeight: MoonReaderMetrics.readerSheetMinHeight
        )
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") {
                    finishSession()
                    dismiss()
                }
                .keyboardShortcut(.escape, modifiers: [])
            }
        }
        .onAppear {
            sessionStartedAt = Date()
            loadArchive()
        }
        .onDisappear(perform: finishSession)
    }

    @ViewBuilder
    private var pageCanvas: some View {
        if fitMode == .fitWidth {
            ScrollView {
                HStack(alignment: .top, spacing: MoonReaderSpacing.sm) {
                    if let leftImage {
                        Image(nsImage: leftImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                    }
                    if twoPageMode, let rightImage {
                        Image(nsImage: rightImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(MoonReaderSpacing.md)
                .frame(maxWidth: .infinity)
            }
            .background(MoonReaderColors.comicStage)
        } else {
            GeometryReader { _ in
                HStack(spacing: MoonReaderSpacing.sm) {
                    if let leftImage {
                        Image(nsImage: leftImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if twoPageMode, let rightImage {
                        Image(nsImage: rightImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .padding(MoonReaderSpacing.md)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(MoonReaderColors.comicStage)
            }
        }
    }

    private func controls(contents: CbzContents) -> some View {
        ReaderToolbarBar {
            ToolbarIconButton(
                title: "Previous Page",
                systemImage: "chevron.left",
                isDisabled: currentIndex == 0,
                helpText: "Previous page (←)"
            ) {
                goToPage(CBZSpreadHelper.step(
                    from: currentIndex,
                    delta: -1,
                    twoPageMode: twoPageMode,
                    totalPages: contents.pages.count
                ))
            }
            .keyboardShortcut(.leftArrow, modifiers: [])

            Text("\(currentIndex + 1) / \(contents.pages.count)")
                .font(MoonReaderTypography.numericCaption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, MoonReaderSpacing.xs)
                .fixedSize()

            ToolbarIconButton(
                title: "Next Page",
                systemImage: "chevron.right",
                isDisabled: currentIndex >= contents.pages.count - 1,
                helpText: "Next page (→)"
            ) {
                goToPage(CBZSpreadHelper.step(
                    from: currentIndex,
                    delta: 1,
                    twoPageMode: twoPageMode,
                    totalPages: contents.pages.count
                ))
            }
            .keyboardShortcut(.rightArrow, modifiers: [])
        } center: {
            Picker("Spread", selection: $twoPageMode) {
                Image(systemName: "doc.plaintext")
                    .help("Single Page")
                    .accessibilityLabel("Single Page")
                    .tag(false)
                Image(systemName: "book.pages")
                    .help("Two-Page Spread")
                    .accessibilityLabel("Two-Page Spread")
                    .tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 82)
            .onChange(of: twoPageMode) { _ in
                loadVisiblePages()
            }
        } trailing: {
            Picker("Fit Mode", selection: $fitMode) {
                ForEach(CBZFitMode.allCases) { mode in
                    Image(systemName: mode.symbol)
                        .help(mode.rawValue)
                        .accessibilityLabel(mode.rawValue)
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 82)
            .help("Fit Window or Fit Width")
        }
    }

    private func progressPercent(contents: CbzContents) -> Int {
        guard contents.pages.count > 1 else { return 100 }
        let frac = Double(currentIndex) / Double(contents.pages.count - 1)
        return Int((frac * 100).rounded())
    }

    private func loadArchive() {
        let path = book.filePath
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try inspectCbz(filePath: path) }
            DispatchQueue.main.async {
                switch result {
                case .success(let cbz):
                    self.contents = cbz
                    if let saved = try? getReadingPosition(bookId: book.id) {
                        self.currentIndex = min(max(0, Int(saved.spineIndex)), cbz.pages.count - 1)
                    }
                    self.loadVisiblePages()
                case .failure(let err):
                    self.errorMessage = String(describing: err)
                }
            }
        }
    }

    private func goToPage(_ index: Int) {
        currentIndex = index
        loadVisiblePages()
        guard let contents else { return }
        let fraction = contents.pages.count > 1
            ? Double(index) / Double(contents.pages.count - 1)
            : 1.0
        _ = try? saveReadingPosition(
            bookId: book.id,
            spineIndex: UInt32(max(0, index)),
            chapterHref: "page-\(index + 1)",
            anchor: "",
            quote: "",
            scrollFraction: fraction
        )
    }

    private func loadVisiblePages() {
        guard let contents else { return }
        let indices = CBZSpreadHelper.pageIndices(
            currentIndex: currentIndex,
            twoPageMode: twoPageMode,
            totalPages: contents.pages.count
        )
        let path = book.filePath
        DispatchQueue.global(qos: .userInitiated).async {
            let first = indices.first.flatMap { idx -> NSImage? in
                guard let res = try? readCbzPage(filePath: path, memberPath: contents.pages[idx].memberPath) else {
                    return nil
                }
                return NSImage(data: Data(res.bytes))
            }
            let second = indices.count > 1 ? indices.last.flatMap { idx -> NSImage? in
                guard let res = try? readCbzPage(filePath: path, memberPath: contents.pages[idx].memberPath) else {
                    return nil
                }
                return NSImage(data: Data(res.bytes))
            } : nil
            DispatchQueue.main.async {
                self.leftImage = first
                self.rightImage = second
            }
        }
    }

    private func finishSession() {
        let ended = Date()
        let startTs = Int64(sessionStartedAt.timeIntervalSince1970)
        let endTs = Int64(ended.timeIntervalSince1970)
        let total = max(1, contents?.pages.count ?? 1)
        let fraction = total > 1 ? Double(currentIndex) / Double(total - 1) : 1.0
        if endTs >= startTs {
            try? recordReadingSession(
                bookId: book.id,
                startedAt: startTs,
                endedAt: endTs,
                progressFraction: fraction
            )
            sessionStartedAt = ended
        }
    }
}
