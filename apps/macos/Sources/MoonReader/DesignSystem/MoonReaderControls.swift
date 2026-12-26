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
                .font(.system(size: 13, weight: .medium))
                .frame(minWidth: MoonReaderMetrics.controlMinHitSize, minHeight: MoonReaderMetrics.controlMinHitSize)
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
                        .font(.system(size: 12, weight: .medium))
                }
                Text(title)
                    .font(.subheadline.weight(.medium))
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
                .fill(isActive ? MoonReaderColors.selectedFill : MoonReaderColors.subtleFill.opacity(0.6))
        )
        .fixedSize(horizontal: true, vertical: false)
        .help(helpText ?? title)
        .accessibilityLabel(title)
    }
}

struct ReaderToolbarBar<Leading: View, Center: View, Trailing: View>: View {
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let center: () -> Center
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: MoonReaderSpacing.md) {
            HStack(spacing: MoonReaderSpacing.xs) {
                leading()
            }
            .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: MoonReaderSpacing.sm)

            HStack(spacing: MoonReaderSpacing.xs) {
                center()
            }
            .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: MoonReaderSpacing.sm)

            HStack(spacing: MoonReaderSpacing.xs) {
                trailing()
            }
            .fixedSize(horizontal: true, vertical: false)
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
