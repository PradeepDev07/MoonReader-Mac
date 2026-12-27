import SwiftUI

struct ToolbarIconButton: View {
    let title: String
    let systemImage: String
    var isActive: Bool = false
    var isDisabled: Bool = false
    var helpText: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(MoonReaderTypography.toolbarControl)
                .frame(
                    minWidth: MoonReaderMetrics.controlMinHitSize,
                    minHeight: MoonReaderMetrics.controlMinHitSize
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(isActive ? Color.accentColor : Color.primary)
        .background(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerSmall)
                .fill(isActive ? MoonReaderColors.selectedFill : Color.clear)
        )
        .fixedSize()
        .disabled(isDisabled)
        .help(helpText ?? title)
        .accessibilityLabel(title)
    }
}

struct ToolbarPillButton: View {
    let title: String
    let systemImage: String?
    var isActive: Bool = false
    var helpText: String? = nil
    let action: () -> Void

    init(
        _ title: String,
        systemImage: String? = nil,
        isActive: Bool = false,
        helpText: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.isActive = isActive
        self.helpText = helpText
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: MoonReaderSpacing.xxs) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(MoonReaderTypography.captionMeta.weight(.medium))
                }
                Text(title)
                    .font(MoonReaderTypography.toolbarControl)
                    .lineLimit(1)
            }
            .padding(.horizontal, MoonReaderSpacing.sm)
            .frame(minHeight: MoonReaderMetrics.controlMinHitSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(isActive ? Color.accentColor : Color.primary)
        .background(
            RoundedRectangle(cornerRadius: MoonReaderMetrics.cornerSmall)
                .fill(isActive ? MoonReaderColors.selectedFill : MoonReaderColors.subtleFill)
        )
        .fixedSize(horizontal: true, vertical: false)
        .help(helpText ?? title)
        .accessibilityLabel(title)
    }
}

struct ReaderBackButton: View {
    @Environment(\.moonReaderStandaloneWindow) private var isStandaloneWindow
    let isCompact: Bool
    let action: () -> Void

    private var labelTitle: String {
        isStandaloneWindow ? "Close" : "Library"
    }

    private var symbolName: String {
        isStandaloneWindow ? "xmark" : "chevron.left"
    }

    private var tooltip: String {
        isStandaloneWindow ? "Close Reader Window (Esc)" : "Back to Library (Esc)"
    }

    var body: some View {
        if isCompact {
            ToolbarIconButton(
                title: labelTitle,
                systemImage: symbolName,
                helpText: tooltip,
                action: action
            )
        } else {
            ToolbarPillButton(
                labelTitle,
                systemImage: symbolName,
                helpText: tooltip,
                action: action
            )
        }
    }
}

struct ReaderToolbarBar<Leading: View, Center: View, Trailing: View>: View {
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let center: () -> Center
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: MoonReaderSpacing.sm) {
            HStack(spacing: MoonReaderSpacing.xs) {
                leading()
            }
            .layoutPriority(1)

            Spacer(minLength: MoonReaderSpacing.xs)

            HStack(spacing: MoonReaderSpacing.xs) {
                center()
            }
            .layoutPriority(2)

            Spacer(minLength: MoonReaderSpacing.xs)

            HStack(spacing: MoonReaderSpacing.xs) {
                trailing()
            }
            .layoutPriority(1)
        }
        .padding(.horizontal, MoonReaderSpacing.lg)
        .padding(.vertical, MoonReaderSpacing.xs)
        .frame(minHeight: MoonReaderMetrics.readerToolbarMinHeight)
        .background(.bar)
    }
}

struct ReaderFooterBar: View {
    let leadingText: String
    var detailItems: [String] = []

    var body: some View {
        HStack(spacing: MoonReaderSpacing.sm) {
            Text(leadingText)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: MoonReaderSpacing.md)
            ForEach(Array(detailItems.enumerated()), id: \.offset) { index, item in
                if index > 0 {
                    Text("·")
                        .foregroundStyle(.tertiary)
                }
                Text(item)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .font(MoonReaderTypography.captionMeta)
        .foregroundStyle(.secondary)
        .padding(.horizontal, MoonReaderSpacing.lg)
        .padding(.vertical, MoonReaderSpacing.xs)
        .background(.bar)
        .accessibilityElement(children: .combine)
    }
}

struct SidebarSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(MoonReaderTypography.sectionHeader)
            .foregroundStyle(.secondary)
            .textCase(nil)
    }
}

struct SidebarNavRow: View {
    let title: String
    let systemImage: String
    var count: Int? = nil

    var body: some View {
        HStack(spacing: MoonReaderSpacing.sm) {
            Label(title, systemImage: systemImage)
                .lineLimit(1)
            Spacer()
            if let count, count > 0 {
                Text("\(count)")
                    .font(MoonReaderTypography.badgeMeta.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, MoonReaderSpacing.xs)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(MoonReaderColors.badgeSurface))
            }
        }
    }
}

extension View {
    /// Applies native macOS 26 Liquid Glass to genuinely floating control clusters
    /// with a clean Material fallback on macOS 13–25.
    @ViewBuilder
    func moonReaderFloatingChrome(cornerRadius: CGFloat = MoonReaderMetrics.cornerLarge) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius))
        } else {
            self
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .stroke(MoonReaderColors.hairlineBorder, lineWidth: 0.75)
                )
        }
        #else
        self
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(MoonReaderColors.hairlineBorder, lineWidth: 0.75)
            )
        #endif
    }
}
