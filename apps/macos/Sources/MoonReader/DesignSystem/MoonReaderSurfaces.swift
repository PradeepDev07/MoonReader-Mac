import AppKit
import MoonReaderCore
import SwiftUI

struct BookCoverArtwork: View {
    let coverPath: String?
    let format: BookFormat
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        Group {
            if let coverPath, let image = NSImage(contentsOfFile: coverPath) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(
                        colors: [
                            Color.accentColor.opacity(0.16),
                            MoonReaderColors.subtleFill,
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    VStack(spacing: MoonReaderSpacing.xs) {
                        Image(systemName: MoonReaderFormatters.symbol(for: format))
                            .font(.system(size: max(16, width * 0.24), weight: .regular))
                            .foregroundStyle(.secondary)
                        if width >= 90 {
                            Text(format.displayName)
                                .font(MoonReaderTypography.badgeMeta)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .frame(width: width, height: height)
        .background(MoonReaderColors.subtleFill)
        .clipShape(RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerSmall))
        .overlay(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerSmall)
                .stroke(MoonReaderColors.hairlineBorder, lineWidth: 0.75)
        )
        .accessibilityHidden(true)
    }
}

struct BookGridCard: View {
    let book: BookRecord
    let progressFraction: Double?
    let isSelected: Bool
    let onSelect: () -> Void
    let onOpen: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: MoonReaderSpacing.sm) {
            ZStack(alignment: .bottomTrailing) {
                BookCoverArtwork(
                    coverPath: book.coverPath,
                    format: book.format,
                    width: MoonReaderMetrics.gridCoverWidth,
                    height: MoonReaderMetrics.gridCoverHeight
                )
                .shadow(color: .black.opacity(isHovered || isSelected ? 0.20 : 0.10), radius: isHovered ? 8 : 4, y: 2)

                if isHovered || isSelected {
                    Button(action: onOpen) {
                        Label("Read", systemImage: "book.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, MoonReaderSpacing.sm)
                            .padding(.vertical, MoonReaderSpacing.xxs)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .padding(MoonReaderSpacing.xs)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(book.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text(subtitleLine)
                    .font(MoonReaderTypography.captionMeta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: MoonReaderMetrics.gridCoverWidth, alignment: .leading)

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
                .fill(isSelected ? MoonReaderColors.selectedFill : (isHovered ? MoonReaderColors.subtleFill.opacity(0.6) : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerMedium)
                .stroke(isSelected ? Color.accentColor.opacity(0.75) : Color.clear, lineWidth: 1.5)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if reduceMotion {
                isHovered = hovering
            } else {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isHovered = hovering
                }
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
        .accessibilityHint("Click to select, double-click or press Read to open.")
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
        parts.append(book.format.displayName)
        if let progressFraction, progressFraction > 0 {
            parts.append("\(Int((progressFraction * 100).rounded())) percent read")
        }
        return parts.joined(separator: ", ")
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
                    .font(MoonReaderTypography.cardTitle)
                    .lineLimit(1)

                HStack(spacing: MoonReaderSpacing.xs) {
                    if let author = book.author, !author.isEmpty {
                        Text(author)
                            .lineLimit(1)
                        Text("·")
                            .foregroundStyle(.tertiary)
                    }
                    Text(book.format.displayName)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(ByteCountFormatter.string(fromByteCount: Int64(book.fileSize), countStyle: .file))
                        .monospacedDigit()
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
                .fill(isSelected ? MoonReaderColors.selectedFill : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onOpen()
        }
        .simultaneousGesture(
            TapGesture(count: 1).onEnded {
                onSelect()
            }
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(book.title), \(book.format.displayName)")
        .accessibilityHint("Double-click or press \(actionTitle) to open reader.")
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
                .font(.title2.weight(.semibold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(MoonReaderSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerMedium)
                .fill(MoonReaderColors.subtleFill)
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
        VStack(spacing: MoonReaderSpacing.md) {
            Image(systemName: systemImage)
                .font(.system(size: 38, weight: .regular))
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
                .font(.system(size: 36, weight: .regular))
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
