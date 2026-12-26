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

struct CBZReaderScreen: View {
    let book: BookRecord
    @Environment(\.dismiss) private var dismiss

    @State private var contents: CbzContents?
    @State private var currentIndex = 0
    @State private var twoPageMode = false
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
                    GeometryReader { _ in
                        HStack(spacing: 8) {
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
                        .padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black.opacity(0.9))
                    }
                    Divider()
                    HStack {
                        Text(contents.title)
                        Spacer()
                        Text("Page \(currentIndex + 1) of \(contents.pages.count)")
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(.bar)
                }
            } else if let errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Could Not Open CBZ").font(.title2)
                    Text(errorMessage)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Loading comic…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(book.title)
        .frame(minWidth: 820, minHeight: 560)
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

    private func controls(contents: CbzContents) -> some View {
        HStack(spacing: 12) {
            Button {
                goToPage(CBZSpreadHelper.step(
                    from: currentIndex,
                    delta: -1,
                    twoPageMode: twoPageMode,
                    totalPages: contents.pages.count
                ))
            } label: {
                Label("Previous", systemImage: "chevron.left")
            }
            .keyboardShortcut(.leftArrow, modifiers: [])
            .disabled(currentIndex == 0)

            Text("Page \(currentIndex + 1) / \(contents.pages.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            Button {
                goToPage(CBZSpreadHelper.step(
                    from: currentIndex,
                    delta: 1,
                    twoPageMode: twoPageMode,
                    totalPages: contents.pages.count
                ))
            } label: {
                Label("Next", systemImage: "chevron.right")
            }
            .keyboardShortcut(.rightArrow, modifiers: [])
            .disabled(currentIndex >= contents.pages.count - 1)

            Spacer()

            Toggle("Two-Page Spread", isOn: $twoPageMode)
                .toggleStyle(.switch)
                .onChange(of: twoPageMode) { _ in
                    loadVisiblePages()
                }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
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
