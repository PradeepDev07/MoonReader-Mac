import AppKit
import ImageIO
import MoonReaderCore
import SwiftUI

private final class BookCoverImageCache {
    static let shared = BookCoverImageCache()

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 120
        c.totalCostLimit = 48 * 1024 * 1024
        return c
    }()
    private let decodeQueue = DispatchQueue(
        label: "com.moonreader.cover-decode",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private init() {}

    func cachedImage(for path: String, maxPixelSize: Int) -> NSImage? {
        cache.object(forKey: cacheKey(path: path, maxPixelSize: maxPixelSize))
    }

    func loadThumbnail(
        for path: String,
        maxPixelSize: Int,
        completion: @escaping (NSImage?) -> Void
    ) {
        let key = cacheKey(path: path, maxPixelSize: maxPixelSize)
        if let hit = cache.object(forKey: key) {
            completion(hit)
            return
        }

        decodeQueue.async { [weak self] in
            guard let self else { return }
            if let hit = self.cache.object(forKey: key) {
                DispatchQueue.main.async { completion(hit) }
                return
            }
            let image = Self.decodeDownsampledImage(at: path, maxPixelSize: maxPixelSize)
            if let image {
                let pixelEstimate = maxPixelSize * maxPixelSize * 4
                self.cache.setObject(image, forKey: key, cost: pixelEstimate)
            }
            DispatchQueue.main.async {
                completion(image)
            }
        }
    }

    private func cacheKey(path: String, maxPixelSize: Int) -> NSString {
        "\(path)#\(maxPixelSize)" as NSString
    }

    private static func decodeDownsampledImage(at path: String, maxPixelSize: Int) -> NSImage? {
        let url = URL(fileURLWithPath: path) as CFURL
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url, sourceOptions) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        return NSImage(
            cgImage: cgImage,
            size: NSSize(width: cgImage.width, height: cgImage.height)
        )
    }
}

struct BookCoverArtwork: View {
    let coverPath: String?
    let format: BookFormat
    let width: CGFloat
    let height: CGFloat

    @State private var loadedImage: NSImage?
    @State private var loadedKey: String?

    private var maxPixelSize: Int {
        max(80, Int(ceil(max(width, height) * 2)))
    }

    private var currentKey: String? {
        coverPath.map { "\($0)#\(maxPixelSize)" }
    }

    private var displayImage: NSImage? {
        if let coverPath,
           let cached = BookCoverImageCache.shared.cachedImage(for: coverPath, maxPixelSize: maxPixelSize) {
            return cached
        }
        if loadedKey == currentKey {
            return loadedImage
        }
        return nil
    }

    var body: some View {
        Group {
            if let image = displayImage {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    MoonReaderColors.coverPlaceholderFill
                    VStack(spacing: MoonReaderSpacing.xs) {
                        Image(systemName: MoonReaderFormatters.symbol(for: format))
                            .font(width >= 90 ? .title2 : .body)
                            .foregroundStyle(.secondary)
                        if width >= 90 {
                            Text(format.displayName)
                                .font(MoonReaderTypography.badgeMeta)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
        .frame(width: width, height: height)
        .background(MoonReaderColors.coverPlaceholderFill)
        .clipShape(RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerSmall))
        .overlay(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerSmall)
                .stroke(MoonReaderColors.hairlineBorder, lineWidth: 0.75)
        )
        .task(id: currentKey) {
            guard let coverPath else {
                loadedImage = nil
                loadedKey = nil
                return
            }
            let targetKey = "\(coverPath)#\(maxPixelSize)"
            if let cached = BookCoverImageCache.shared.cachedImage(for: coverPath, maxPixelSize: maxPixelSize) {
                loadedImage = cached
                loadedKey = targetKey
                return
            }
            BookCoverImageCache.shared.loadThumbnail(for: coverPath, maxPixelSize: maxPixelSize) { image in
                guard currentKey == targetKey else { return }
                loadedImage = image
                loadedKey = targetKey
            }
        }
        .accessibilityHidden(true)
    }
}

struct BookGridCard<QuickActions: View>: View {
    let book: BookRecord
    let progressFraction: Double?
    let isSelected: Bool
    let onSelect: () -> Void
    let onOpen: () -> Void
    let hasQuickActions: Bool
    @ViewBuilder let quickActions: () -> QuickActions

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        book: BookRecord,
        progressFraction: Double?,
        isSelected: Bool,
        onSelect: @escaping () -> Void,
        onOpen: @escaping () -> Void,
        @ViewBuilder quickActions: @escaping () -> QuickActions
    ) {
        self.book = book
        self.progressFraction = progressFraction
        self.isSelected = isSelected
        self.onSelect = onSelect
        self.onOpen = onOpen
        self.hasQuickActions = QuickActions.self != EmptyView.self
        self.quickActions = quickActions
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MoonReaderSpacing.sm) {
            ZStack(alignment: .topTrailing) {
                BookCoverArtwork(
                    coverPath: book.coverPath,
                    format: book.format,
                    width: MoonReaderMetrics.gridCoverWidth,
                    height: MoonReaderMetrics.gridCoverHeight
                )
                .shadow(
                    color: .black.opacity(isHovered || isSelected ? 0.16 : 0.08),
                    radius: isHovered || isSelected ? 8 : 4,
                    y: isHovered || isSelected ? 3 : 2
                )

                if hasQuickActions && (isHovered || isSelected) {
                    Menu {
                        quickActions()
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 24, height: 24)
                            .background(.regularMaterial, in: Circle())
                            .overlay(
                                Circle().stroke(MoonReaderColors.hairlineBorder, lineWidth: 0.75)
                            )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .padding(MoonReaderSpacing.xs)
                    .help("Book options")
                    .accessibilityLabel("Options for \(book.title)")
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(book.title)
                    .font(MoonReaderTypography.cardTitle)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text(subtitleLine)
                    .font(MoonReaderTypography.cardSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: MoonReaderMetrics.gridCoverWidth, height: 48, alignment: .topLeading)

            if let progressFraction, progressFraction > 0 {
                ProgressView(value: min(1.0, max(0.0, progressFraction)))
                    .progressViewStyle(.linear)
                    .frame(width: MoonReaderMetrics.gridCoverWidth)
                    .controlSize(.mini)
            } else {
                Color.clear
                    .frame(width: MoonReaderMetrics.gridCoverWidth, height: 3)
            }
        }
        .padding(MoonReaderSpacing.sm)
        .background(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerMedium)
                .fill(isSelected ? MoonReaderColors.selectedFill : (isHovered ? MoonReaderColors.hoverFill : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerMedium)
                .stroke(isSelected ? Color.accentColor.opacity(0.75) : Color.clear, lineWidth: 1.5)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if let anim = MoonReaderMotion.quickTransition(reduceMotion: reduceMotion) {
                withAnimation(anim) {
                    isHovered = hovering
                }
            } else {
                isHovered = hovering
            }
        }
        .onTapGesture(count: 2) {
            onOpen()
        }
        .simultaneousGesture(
            TapGesture(count: 1).onEnded {
                onSelect()
            }
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityHint("Click to select, double-click or press Return to open.")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var subtitleLine: String {
        if let author = book.author, !author.isEmpty {
            return author
        }
        return book.format.displayName
    }

    private var accessibilityTitle: String {
        var parts = [book.title]
        if let author = book.author, !author.isEmpty {
            parts.append("by \(author)")
        }
        if let progressFraction, progressFraction > 0 {
            parts.append("\(Int((progressFraction * 100).rounded())) percent read")
        }
        return parts.joined(separator: ", ")
    }
}

extension BookGridCard where QuickActions == EmptyView {
    init(
        book: BookRecord,
        progressFraction: Double?,
        isSelected: Bool,
        onSelect: @escaping () -> Void,
        onOpen: @escaping () -> Void
    ) {
        self.init(
            book: book,
            progressFraction: progressFraction,
            isSelected: isSelected,
            onSelect: onSelect,
            onOpen: onOpen,
            quickActions: { EmptyView() }
        )
    }
}

struct BookListRow: View {
    let book: BookRecord
    let progressFraction: Double?
    let secondaryDetail: String?
    let isSelected: Bool
    let actionTitle: String
    let onSelect: () -> Void
    let onOpen: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: MoonReaderSpacing.md) {
            BookCoverArtwork(
                coverPath: book.coverPath,
                format: book.format,
                width: MoonReaderMetrics.listCoverWidth,
                height: MoonReaderMetrics.listCoverHeight
            )

            VStack(alignment: .leading, spacing: MoonReaderSpacing.xxs) {
                Text(book.title)
                    .font(MoonReaderTypography.listTitle)
                    .lineLimit(1)

                HStack(spacing: MoonReaderSpacing.xs) {
                    if let author = book.author, !author.isEmpty {
                        Text(author)
                            .lineLimit(1)
                    } else {
                        Text(book.format.displayName)
                    }
                    if let secondaryDetail, !secondaryDetail.isEmpty {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(secondaryDetail)
                            .monospacedDigit()
                    }
                }
                .font(MoonReaderTypography.captionMeta)
                .foregroundStyle(.secondary)

                if let progressFraction, progressFraction > 0 {
                    HStack(spacing: MoonReaderSpacing.sm) {
                        ProgressView(value: min(1.0, max(0.0, progressFraction)))
                            .frame(maxWidth: 140)
                            .controlSize(.mini)
                        Text("\(Int((progressFraction * 100).rounded()))%")
                            .font(MoonReaderTypography.numericCaption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer(minLength: MoonReaderSpacing.sm)

            Button(actionTitle, action: onOpen)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.vertical, MoonReaderSpacing.xxs)
        .padding(.horizontal, MoonReaderSpacing.xs)
        .background(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerSmall)
                .fill(isSelected ? MoonReaderColors.selectedFill : (isHovered ? MoonReaderColors.hoverFill : Color.clear))
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture(count: 2) {
            onOpen()
        }
        .simultaneousGesture(
            TapGesture(count: 1).onEnded {
                onSelect()
            }
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(book.title), \(book.author ?? book.format.displayName)")
        .accessibilityHint("Double-click or press \(actionTitle) to open reader.")
    }
}

struct FilterChip: View {
    let title: String
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: MoonReaderSpacing.xxs) {
            Text(title)
                .font(MoonReaderTypography.captionMeta)
                .lineLimit(1)
            Button(action: onClear) {
                Image(systemName: "xmark.circle.fill")
                    .font(MoonReaderTypography.captionMeta)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Clear \(title) filter")
        }
        .padding(.horizontal, MoonReaderSpacing.sm)
        .padding(.vertical, 3)
        .background(Capsule().fill(MoonReaderColors.badgeSurface))
    }
}

struct StatMetricTile: View {
    let title: String
    let value: String
    let systemImage: String

    var body: some View {
        VStack(alignment: .leading, spacing: MoonReaderSpacing.xs) {
            Label(title, systemImage: systemImage)
                .font(MoonReaderTypography.captionMeta)
                .foregroundStyle(.secondary)
            Text(value)
                .font(MoonReaderTypography.screenTitle.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(MoonReaderSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerMedium)
                .fill(MoonReaderColors.subtleFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerMedium)
                .stroke(MoonReaderColors.hairlineBorder, lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
    }
}

enum NoticeTone {
    case info
    case warning
    case error

    var fill: Color {
        switch self {
        case .info: MoonReaderColors.subtleFill
        case .warning: MoonReaderColors.warningTint
        case .error: MoonReaderColors.errorTint
        }
    }

    var iconColor: Color {
        switch self {
        case .info: .accentColor
        case .warning: .orange
        case .error: .red
        }
    }
}

struct MoonReaderNoticeBanner<Trailing: View>: View {
    let systemImage: String
    let message: String
    var tone: NoticeTone = .info
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: MoonReaderSpacing.sm) {
            Image(systemName: systemImage)
                .foregroundStyle(tone.iconColor)
            Text(message)
                .font(MoonReaderTypography.captionMeta)
                .foregroundStyle(.primary)
            Spacer(minLength: MoonReaderSpacing.sm)
            trailing()
        }
        .padding(.horizontal, MoonReaderSpacing.md)
        .padding(.vertical, MoonReaderSpacing.sm)
        .background(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerSmall)
                .fill(tone.fill)
        )
    }
}

struct MoonReaderEmptyState: View {
    let title: String
    let systemImage: String
    var message: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        if #available(macOS 14.0, *) {
            ContentUnavailableView {
                Label(title, systemImage: systemImage)
            } description: {
                if let message {
                    Text(message)
                }
            } actions: {
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(.borderedProminent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: MoonReaderSpacing.md) {
                Image(systemName: systemImage)
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                Text(title)
                    .font(MoonReaderTypography.screenTitle)
                    .multilineTextAlignment(.center)

                if let message {
                    Text(message)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                }

                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(.borderedProminent)
                        .padding(.top, MoonReaderSpacing.xxs)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(MoonReaderSpacing.xxl)
        }
    }
}

struct MoonReaderLoadingState: View {
    let message: String

    var body: some View {
        VStack(spacing: MoonReaderSpacing.md) {
            ProgressView()
                .controlSize(.regular)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(MoonReaderSpacing.xxl)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(message)
    }
}

struct MoonReaderErrorState: View {
    let title: String
    let message: String
    var systemImage: String = "exclamationmark.triangle"
    var retryTitle: String? = nil
    var retryAction: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: MoonReaderSpacing.md) {
            Image(systemName: systemImage)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Text(title)
                .font(MoonReaderTypography.screenTitle)

            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: 440)

            if let retryTitle, let retryAction {
                Button(retryTitle, action: retryAction)
                    .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(MoonReaderSpacing.xxl)
    }
}

extension View {
    func moonReaderErrorAlert(title: String, message: Binding<String?>) -> some View {
        alert(
            title,
            isPresented: Binding(
                get: { message.wrappedValue != nil },
                set: { if !$0 { message.wrappedValue = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                message.wrappedValue = nil
            }
        } message: {
            Text(message.wrappedValue ?? "An unknown error occurred.")
        }
    }
}
