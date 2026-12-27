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
    static let canvasBackground = Color(nsColor: .textBackgroundColor)
    static let sidebarSurface = Color(nsColor: .controlBackgroundColor).opacity(0.65)
    static let elevatedSurface = Color(nsColor: .controlBackgroundColor)
    static let subtleFill = Color(nsColor: .quaternaryLabelColor).opacity(0.22)
    static let hoverFill = Color(nsColor: .quaternaryLabelColor).opacity(0.14)
    static let selectedFill = Color.accentColor.opacity(0.14)
    static let hairlineBorder = Color(nsColor: .separatorColor).opacity(0.55)
    static let badgeSurface = Color.secondary.opacity(0.14)
    static let progressTrack = Color.secondary.opacity(0.18)
    static let coverPlaceholderFill = Color(nsColor: .controlBackgroundColor)
    static let warningTint = Color.orange.opacity(0.13)
    static let successTint = Color.green
    static let errorTint = Color.red.opacity(0.13)
    static let comicStage = Color(nsColor: .underPageBackgroundColor)
}

enum MoonReaderTypography {
    static let screenTitle: Font = .title2.weight(.semibold)
    static let sectionHeader: Font = .caption.weight(.semibold)
    static let cardTitle: Font = .subheadline.weight(.semibold)
    static let cardSubtitle: Font = .caption
    static let listTitle: Font = .headline
    static let captionMeta: Font = .caption
    static let badgeMeta: Font = .caption2.weight(.medium)
    static let sheetTitle: Font = .title3.weight(.semibold)
    static let numericCaption: Font = .caption.monospacedDigit()
    static let toolbarControl: Font = .subheadline.weight(.medium)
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

    static let mainWindowMinWidth: CGFloat = 680
    static let mainWindowMinHeight: CGFloat = 520

    static let readerCompactWidthThreshold: CGFloat = 760
    static let readerWideWidthThreshold: CGFloat = 1080

    static let readerSidebarMinWidth: CGFloat = 232
    static let readerSidebarIdealWidth: CGFloat = 264
    static let readerSidebarMaxWidth: CGFloat = 310

    // Strict 2:3 editorial cover aspect ratio.
    static let gridCoverWidth: CGFloat = 140
    static let gridCoverHeight: CGFloat = 210
    static let gridMinColumnWidth: CGFloat = 164

    static let listCoverWidth: CGFloat = 40
    static let listCoverHeight: CGFloat = 60

    static let settingsMaxContentWidth: CGFloat = 660
    static let settingsWindowMinWidth: CGFloat = 640
    static let settingsWindowMinHeight: CGFloat = 460
}

enum MoonReaderMotion {
    static func quickTransition(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.16)
    }

    static func layoutTransition(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.22)
    }
}

enum MoonReaderFormatters {
    /// Matches Rust `reader.rs` `books_completed` threshold (>= 0.98).
    static let finishedProgressThreshold: Double = 0.98

    static func isFinished(progressFraction: Double) -> Bool {
        progressFraction >= finishedProgressThreshold
    }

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

enum MoonReaderErrorFormatter {
    static func message(for error: Error) -> String {
        if let coreError = error as? CoreError {
            switch coreError {
            case .InvalidInput(let detail),
                 .Storage(let detail),
                 .UnsupportedFormat(let detail),
                 .Document(let detail):
                let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? "An unexpected error occurred." : trimmed
            }
        }
        let localized = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return localized.isEmpty ? "An unexpected error occurred." : localized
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
