import AppKit
import MoonReaderCore
import SwiftUI

enum AppAppearancePreference: String, CaseIterable, Identifiable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    var id: String { rawValue }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum MoonReaderColors {
    static let windowBackground = Color(nsColor: .windowBackgroundColor)
    static let sidebarSurface = Color(nsColor: .controlBackgroundColor).opacity(0.65)
    static let elevatedSurface = Color(nsColor: .controlBackgroundColor)
    static let subtleFill = Color(nsColor: .quaternaryLabelColor).opacity(0.28)
    static let selectedFill = Color.accentColor.opacity(0.14)
    static let hairlineBorder = Color(nsColor: .separatorColor).opacity(0.55)
    static let badgeSurface = Color.secondary.opacity(0.14)
    static let progressTrack = Color.secondary.opacity(0.20)
    static let warningTint = Color.orange.opacity(0.14)
    static let successTint = Color.green
    static let errorTint = Color.red.opacity(0.14)
    static let comicStage = Color(nsColor: .underPageBackgroundColor)
}

enum MoonReaderTypography {
    static let screenTitle: Font = .title2.weight(.semibold)
    static let sectionHeader: Font = .caption.weight(.semibold)
    static let cardTitle: Font = .headline
    static let cardSubtitle: Font = .subheadline
    static let captionMeta: Font = .caption
    static let badgeMeta: Font = .caption2.weight(.medium)
    static let sheetTitle: Font = .headline
    static let numericCaption: Font = .caption.monospacedDigit()
}

enum MoonReaderSpacing {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 6
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
}

enum MoonReaderMetrics {
    static let cornerSmall: CGFloat = 6
    static let cornerMedium: CGFloat = 10
    static let cornerLarge: CGFloat = 12

    static let controlMinHitSize: CGFloat = 28
    static let readerToolbarMinHeight: CGFloat = 44

    static let mainWindowMinWidth: CGFloat = 980
    static let mainWindowMinHeight: CGFloat = 660

    static let readerSheetMinWidth: CGFloat = 920
    static let readerSheetIdealWidth: CGFloat = 1140
    static let readerSheetMinHeight: CGFloat = 640
    static let readerSheetIdealHeight: CGFloat = 780

    static let readerSidebarMinWidth: CGFloat = 230
    static let readerSidebarIdealWidth: CGFloat = 264
    static let readerSidebarMaxWidth: CGFloat = 310

    static let gridCoverWidth: CGFloat = 136
    static let gridCoverHeight: CGFloat = 194
    static let gridMinColumnWidth: CGFloat = 156

    static let listCoverWidth: CGFloat = 42
    static let listCoverHeight: CGFloat = 60

    static let settingsMaxContentWidth: CGFloat = 660
}

enum MoonReaderFormatters {
    static func readingDuration(seconds: UInt64) -> String {
        if seconds < 60 {
            return "\(seconds)s"
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return "\(minutes)m"
        }
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        return remainingMinutes == 0 ? "\(hours)h" : "\(hours)h \(remainingMinutes)m"
    }

    static func symbol(for format: BookFormat) -> String {
        switch format {
        case .epub: "book.closed"
        case .pdf: "doc.richtext"
        case .cbz: "photo.on.rectangle.angled"
        case .text, .markdown, .html, .fb2, .rtf, .docx, .odt: "doc.text"
        }
    }
}

extension BookFormat {
    var displayName: String {
        switch self {
        case .epub: "EPUB"
        case .pdf: "PDF"
        case .text: "TXT"
        case .markdown: "Markdown"
        case .html: "HTML"
        case .cbz: "CBZ"
        case .fb2: "FB2"
        case .rtf: "RTF"
        case .docx: "DOCX"
        case .odt: "ODT"
        }
    }
}
