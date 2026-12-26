import SwiftUI

struct ReaderAppearancePopover: View {
    @Binding var appearance: EPUBReaderAppearance
    var showPublisherToggle: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: MoonReaderSpacing.md) {
            VStack(alignment: .leading, spacing: MoonReaderSpacing.xs) {
                Text("Theme")
                    .font(MoonReaderTypography.sectionHeader)
                    .foregroundStyle(.secondary)
                HStack(spacing: MoonReaderSpacing.sm) {
                    ForEach(EPUBReaderTheme.allCases) { theme in
                        Button {
                            appearance.theme = theme
                        } label: {
                            VStack(spacing: 4) {
                                Circle()
                                    .fill(theme.swatchColor)
                                    .frame(width: 28, height: 28)
                                    .overlay(
                                        Text("A")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(theme.inkPreviewColor)
                                    )
                                    .overlay(
                                        Circle().stroke(
                                            appearance.theme == theme ? Color.accentColor : MoonReaderColors.hairlineBorder,
                                            lineWidth: appearance.theme == theme ? 2.5 : 1
                                        )
                                    )
                                Text(theme.rawValue)
                                    .font(.caption2)
                                    .foregroundStyle(appearance.theme == theme ? Color.accentColor : .secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(theme.rawValue) theme")
                    }
                }
            }

            Divider()

            HStack {
                Text("Text Size")
                    .font(.subheadline)
                Spacer()
                Button {
                    appearance.fontScale = max(80, appearance.fontScale - 10)
                } label: {
                    Image(systemName: "textformat.size.smaller")
                }
                .disabled(appearance.fontScale <= 80)
                .accessibilityLabel("Decrease text size")

                Text("\(appearance.fontScale)%")
                    .font(MoonReaderTypography.numericCaption)
                    .frame(width: 44)

                Button {
                    appearance.fontScale = min(200, appearance.fontScale + 10)
                } label: {
                    Image(systemName: "textformat.size.larger")
                }
                .disabled(appearance.fontScale >= 200)
                .accessibilityLabel("Increase text size")
            }

            Picker("Font", selection: $appearance.fontFamily) {
                ForEach(EPUBFontFamily.allCases) { family in
                    Text(family.rawValue).tag(family)
                }
            }
            .disabled(showPublisherToggle && appearance.usePublisherFormatting)

            if !appearance.layoutMode.isPaged {
                Picker("Measure", selection: $appearance.pageWidth) {
                    ForEach(EPUBPageWidth.allCases) { width in
                        Text(width.rawValue).tag(width)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Line Spacing")
                    Spacer()
                    Text(String(format: "%.2f", appearance.lineSpacing))
                        .font(MoonReaderTypography.numericCaption)
                        .foregroundStyle(.secondary)
                }
                Slider(value: $appearance.lineSpacing, in: 1.2...2.2, step: 0.05)
                    .disabled(showPublisherToggle && appearance.usePublisherFormatting)
            }

            if showPublisherToggle {
                Divider()
                Toggle("Restore Publisher Formatting", isOn: $appearance.usePublisherFormatting)
                    .font(.subheadline)
            }
        }
        .padding(MoonReaderSpacing.lg)
        .frame(width: 300)
    }
}
