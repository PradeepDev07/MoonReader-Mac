import SwiftUI

struct MoonReaderSheetContainer<Content: View, Footer: View>: View {
    let title: String
    var subtitle: String? = nil
    var minWidth: CGFloat = 460
    var minHeight: CGFloat = 400
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: MoonReaderSpacing.xxs) {
                Text(title)
                    .font(MoonReaderTypography.screenTitle)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(MoonReaderTypography.captionMeta)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, MoonReaderSpacing.lg)
            .padding(.vertical, MoonReaderSpacing.md)
            .background(.bar)

            Divider()

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack(spacing: MoonReaderSpacing.sm) {
                footer()
            }
            .padding(.horizontal, MoonReaderSpacing.lg)
            .padding(.vertical, MoonReaderSpacing.md)
            .background(.bar)
        }
        .frame(minWidth: minWidth, minHeight: minHeight)
    }
}
