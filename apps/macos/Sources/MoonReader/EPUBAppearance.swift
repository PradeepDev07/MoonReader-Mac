import AppKit
import MoonReaderCore
import SwiftUI

enum EPUBReaderTheme: String, CaseIterable, Identifiable {
    case light = "Light"
    case sepia = "Sepia"
    case dark = "Dark"
    case highContrast = "High Contrast"

    var id: String { rawValue }

    var colors: (background: String, foreground: String, link: String) {
        switch self {
        case .light:
            return ("#ffffff", "#1e1f22", "#245ea8")
        case .sepia:
            return ("#f6efe0", "#3b2e1e", "#7e572e")
        case .dark:
            return ("#19191b", "#e6e1d6", "#d5ad75")
        case .highContrast:
            return ("#000000", "#ffffff", "#7cc4ff")
        }
    }

    var swatchColor: Color {
        switch self {
        case .light: return .white
        case .sepia: return Color(red: 0.965, green: 0.937, blue: 0.878)
        case .dark: return Color(red: 0.098, green: 0.098, blue: 0.106)
        case .highContrast: return .black
        }
    }

    var inkPreviewColor: Color {
        switch self {
        case .light: return Color(red: 0.118, green: 0.122, blue: 0.133)
        case .sepia: return Color(red: 0.231, green: 0.180, blue: 0.118)
        case .dark: return Color(red: 0.902, green: 0.882, blue: 0.839)
        case .highContrast: return .white
        }
    }

    var nsBackgroundColor: NSColor {
        switch self {
        case .light:
            return .white
        case .sepia:
            return NSColor(calibratedRed: 0.965, green: 0.937, blue: 0.878, alpha: 1)
        case .dark:
            return NSColor(calibratedRed: 0.098, green: 0.098, blue: 0.106, alpha: 1)
        case .highContrast:
            return .black
        }
    }
}

enum EPUBFontFamily: String, CaseIterable, Identifiable {
    case publisher = "Publisher"
    case serif = "Serif"
    case sans = "Sans"
    case mono = "Mono"

    var id: String { rawValue }

    var cssFontFamily: String? {
        switch self {
        case .publisher:
            return nil
        case .serif:
            return "'New York', 'Iowan Old Style', Georgia, serif"
        case .sans:
            return "-apple-system, BlinkMacSystemFont, 'SF Pro Text', sans-serif"
        case .mono:
            return "'SF Mono', Menlo, monospace"
        }
    }
}

enum EPUBPageWidth: String, CaseIterable, Identifiable {
    case narrow = "Narrow"
    case standard = "Standard"
    case wide = "Wide"

    var id: String { rawValue }

    var maxWidthCSS: String {
        switch self {
        case .narrow: return "36rem"
        case .standard: return "45rem"
        case .wide: return "58rem"
        }
    }
}

enum EPUBTextAlignment: String, CaseIterable, Identifiable {
    case natural = "Default"
    case left = "Left"
    case justify = "Justify"

    var id: String { rawValue }

    var cssValue: String? {
        switch self {
        case .natural: return nil
        case .left: return "left"
        case .justify: return "justify"
        }
    }
}

enum EPUBLayoutMode: String, CaseIterable, Identifiable {
    case continuous = "Scroll"
    case paginated = "Single Page"
    case twoPage = "Two-Page"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .continuous: "arrow.up.and.down.text.horizontal"
        case .paginated: "doc.plaintext"
        case .twoPage: "book.pages"
        }
    }

    var coreMode: ReaderLayoutMode {
        switch self {
        case .continuous: return .continuous
        case .paginated: return .paginated
        case .twoPage: return .twoPage
        }
    }

    init(coreMode: ReaderLayoutMode) {
        switch coreMode {
        case .continuous: self = .continuous
        case .paginated: self = .paginated
        case .twoPage: self = .twoPage
        }
    }

    var isPaged: Bool {
        self != .continuous
    }
}

enum ReaderSizeClass: Equatable {
    case compact
    case medium
    case wide

    init(width: CGFloat) {
        if width < MoonReaderMetrics.readerCompactWidthThreshold {
            self = .compact
        } else if width < MoonReaderMetrics.readerWideWidthThreshold {
            self = .medium
        } else {
            self = .wide
        }
    }

    var allowsTwoPage: Bool {
        self == .wide
    }
}

struct EPUBReaderAppearance: Equatable {
    var theme: EPUBReaderTheme = .light
    var fontFamily: EPUBFontFamily = .publisher
    var fontScale: Int = 100
    var lineSpacing: Double = 1.65
    var paragraphSpacingEm: Double = 0.85
    var textAlignment: EPUBTextAlignment = .natural
    var pageWidth: EPUBPageWidth = .standard
    var layoutMode: EPUBLayoutMode = .continuous
    var usePublisherFormatting: Bool = false
    var brightness: Double = 1.0
    var isCompactViewport: Bool = false

    init() {}

    init(defaultThemeRaw: String, defaultLayoutRaw: String, defaultFontScale: Int) {
        self.theme = EPUBReaderTheme(rawValue: defaultThemeRaw) ?? .light
        self.layoutMode = EPUBLayoutMode(rawValue: defaultLayoutRaw) ?? .continuous
        self.fontScale = max(80, min(200, defaultFontScale))
    }

    init(corePreferences: BookPreferences, extendedPreferences: BookExtendedPreferences? = nil) {
        self.theme = EPUBReaderTheme(rawValue: corePreferences.theme) ?? .light
        self.fontFamily = EPUBFontFamily(rawValue: corePreferences.fontFamily) ?? .publisher
        self.fontScale = max(80, min(200, Int(corePreferences.fontScale)))
        self.lineSpacing = min(2.2, max(1.2, corePreferences.lineSpacing))
        self.pageWidth = EPUBPageWidth(rawValue: corePreferences.pageWidth) ?? .standard
        self.layoutMode = EPUBLayoutMode(coreMode: corePreferences.layoutMode)
        if let extendedPreferences {
            applyExtendedPreferences(extendedPreferences)
        }
    }

    mutating func applyExtendedPreferences(_ extended: BookExtendedPreferences) {
        let safe = extended.sanitized()
        usePublisherFormatting = safe.usePublisherFormatting
        textAlignment = EPUBTextAlignment(rawValue: safe.textAlignmentRaw) ?? .natural
        paragraphSpacingEm = safe.paragraphSpacingEm
        brightness = safe.brightness
    }

    func toExtendedPreferences() -> BookExtendedPreferences {
        BookExtendedPreferences(
            usePublisherFormatting: usePublisherFormatting,
            textAlignmentRaw: textAlignment.rawValue,
            paragraphSpacingEm: paragraphSpacingEm,
            brightness: brightness
        ).sanitized()
    }

    func effectiveLayoutMode(forWidth width: CGFloat) -> EPUBLayoutMode {
        let sizeClass = ReaderSizeClass(width: width)
        if layoutMode == .twoPage && !sizeClass.allowsTwoPage {
            return .paginated
        }
        return layoutMode
    }

    /// Returns true only when properties rendered inside WebKit CSS/JS layout differ.
    /// Brightness uses a native SwiftUI overlay and must not trigger WebKit reflows.
    func affectsWebKitCSS(comparedTo other: EPUBReaderAppearance) -> Bool {
        theme != other.theme
            || fontFamily != other.fontFamily
            || fontScale != other.fontScale
            || lineSpacing != other.lineSpacing
            || paragraphSpacingEm != other.paragraphSpacingEm
            || textAlignment != other.textAlignment
            || pageWidth != other.pageWidth
            || layoutMode != other.layoutMode
            || usePublisherFormatting != other.usePublisherFormatting
            || isCompactViewport != other.isCompactViewport
    }

    /// Preserves the user's chosen `fontFamily` even while `usePublisherFormatting` is active.
    func toCorePreferences(bookId: String) -> BookPreferences {
        BookPreferences(
            bookId: bookId,
            theme: theme.rawValue,
            fontFamily: fontFamily.rawValue,
            fontScale: UInt32(max(80, min(200, fontScale))),
            lineSpacing: min(2.2, max(1.2, lineSpacing)),
            pageWidth: pageWidth.rawValue,
            layoutMode: layoutMode.coreMode,
            updatedAt: 0
        )
    }

    var css: String {
        let colors = theme.colors
        let fontRule = (!usePublisherFormatting ? fontFamily.cssFontFamily : nil)
            .map { "font-family: \($0) !important;" } ?? ""
        let alignRule = (!usePublisherFormatting ? textAlignment.cssValue : nil)
            .map { "text-align: \($0) !important;" } ?? ""
        let lineHeight = String(format: "%.2f", lineSpacing)
        let paraMargin = String(format: "%.2fem", paragraphSpacingEm)
        let horizontalPad = isCompactViewport ? "1.25rem" : "3.25rem"
        let columnGap = isCompactViewport ? "2.5rem" : "6.5rem"
        let columnSubtract = isCompactViewport ? "2.5rem" : "6.5rem"

        let layoutCSS: String
        switch layoutMode {
        case .continuous:
            let sidePad = isCompactViewport ? "1.25rem" : "max(2rem, 6vw)"
            layoutCSS = """
            html, body {
                height: auto !important;
                overflow-x: hidden !important;
                overflow-y: auto !important;
            }
            body {
                max-width: \(pageWidth.maxWidthCSS) !important;
                margin: 0 auto !important;
                padding: 2.75rem \(sidePad) 4rem \(sidePad) !important;
                box-sizing: border-box !important;
                column-count: auto !important;
                column-width: auto !important;
            }
            """
        case .paginated:
            layoutCSS = """
            html {
                height: 100vh !important;
                overflow: hidden !important;
            }
            body {
                height: calc(100vh - 3.5rem) !important;
                margin: 0 !important;
                padding: 1.85rem \(horizontalPad) !important;
                box-sizing: border-box !important;
                column-width: calc(100vw - \(columnSubtract)) !important;
                column-gap: \(columnGap) !important;
                column-fill: auto !important;
                max-width: none !important;
            }
            """
        case .twoPage:
            layoutCSS = """
            html {
                height: 100vh !important;
                overflow: hidden !important;
            }
            body {
                height: calc(100vh - 3.5rem) !important;
                margin: 0 !important;
                padding: 1.85rem 3.25rem !important;
                box-sizing: border-box !important;
                column-width: calc((100vw - 10.5rem) / 2) !important;
                column-gap: 4rem !important;
                column-fill: auto !important;
                max-width: none !important;
            }
            """
        }

        let typographyBaseline = """
        html {
            text-rendering: optimizeSpeed;
            -webkit-font-smoothing: antialiased;
        }
        """

        if usePublisherFormatting {
            return """
            \(typographyBaseline)
            html, body {
                background: \(colors.background) !important;
                color: \(colors.foreground) !important;
                font-size: \(fontScale)% !important;
            }
            \(layoutCSS)
            h1, h2, h3, img, figure { break-inside: avoid !important; }
            a { color: \(colors.link) !important; }
            img, svg { max-width: 100% !important; max-height: 85vh !important; height: auto !important; }
            """
        }

        return """
        \(typographyBaseline)
        html, body {
            background: \(colors.background) !important;
            color: \(colors.foreground) !important;
            font-size: \(fontScale)% !important;
            line-height: \(lineHeight) !important;
            \(fontRule)
        }
        \(layoutCSS)
        p, li, blockquote {
            line-height: \(lineHeight) !important;
            margin-bottom: \(paraMargin);
            hanging-punctuation: first allow-end;
            \(fontRule)
            \(alignRule)
        }
        h1, h2, h3, h4 {
            line-height: 1.28 !important;
            margin-top: 1.35em;
            margin-bottom: 0.6em;
            break-inside: avoid !important;
            letter-spacing: -0.01em;
            \(fontRule)
        }
        img, figure { break-inside: avoid !important; }
        a { color: \(colors.link) !important; }
        img, svg { max-width: 100% !important; max-height: 85vh !important; height: auto !important; }
        """
    }

    var styleInjectionScript: String {
        let encodedCSS = Self.javascriptStringLiteral(css)
        let pagedLiteral = layoutMode.isPaged ? "true" : "false"
        return """
        (() => {
            const styleId = 'moonreader-reader-style';
            let style = document.getElementById(styleId);
            if (!style) {
                style = document.createElement('style');
                style.id = styleId;
                (document.head || document.documentElement).appendChild(style);
            }
            style.textContent = \(encodedCSS);
            window.__moonreaderIsPaged = \(pagedLiteral);
            if (window.__moonreaderReportState) {
                setTimeout(window.__moonreaderReportState, 60);
            }
        })();
        """
    }

    static func javascriptStringLiteral(_ value: String) -> String {
        guard
            let data = try? JSONEncoder().encode(value),
            let encoded = String(data: data, encoding: .utf8)
        else {
            return "\"\""
        }
        return encoded
    }
}

struct EPUBLocationSnapshot: Equatable {
    var anchor: String
    var quote: String
    var scrollFraction: Double
    var pageIndex: Int = 0
    var pageCount: Int = 1
}

struct EPUBLocationRestoreTarget: Equatable {
    let id: UUID
    let anchor: String
    let quote: String
    let scrollFraction: Double
    let searchQuery: String?
    let searchOccurrence: Int
    let annotationID: String?
    let startAtLastPage: Bool

    static func position(
        anchor: String,
        quote: String,
        scrollFraction: Double
    ) -> EPUBLocationRestoreTarget {
        EPUBLocationRestoreTarget(
            id: UUID(),
            anchor: anchor,
            quote: quote,
            scrollFraction: scrollFraction,
            searchQuery: nil,
            searchOccurrence: 0,
            annotationID: nil,
            startAtLastPage: false
        )
    }

    static func searchHit(query: String, occurrence: Int) -> EPUBLocationRestoreTarget {
        EPUBLocationRestoreTarget(
            id: UUID(),
            anchor: "",
            quote: "",
            scrollFraction: 0,
            searchQuery: query,
            searchOccurrence: occurrence,
            annotationID: nil,
            startAtLastPage: false
        )
    }

    static func annotation(_ item: EPUBAnnotation) -> EPUBLocationRestoreTarget {
        EPUBLocationRestoreTarget(
            id: UUID(),
            anchor: item.anchor,
            quote: item.quote,
            scrollFraction: item.scrollFraction,
            searchQuery: nil,
            searchOccurrence: 0,
            annotationID: item.id,
            startAtLastPage: false
        )
    }

    static func chapterEnd() -> EPUBLocationRestoreTarget {
        EPUBLocationRestoreTarget(
            id: UUID(),
            anchor: "",
            quote: "",
            scrollFraction: 1.0,
            searchQuery: nil,
            searchOccurrence: 0,
            annotationID: nil,
            startAtLastPage: true
        )
    }
}
