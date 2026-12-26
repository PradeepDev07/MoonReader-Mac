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
            return ("#ffffff", "#242424", "#245ea8")
        case .sepia:
            return ("#f4ecd8", "#433422", "#805b32")
        case .dark:
            return ("#1c1c1e", "#e7e2d8", "#d5ad75")
        case .highContrast:
            return ("#000000", "#ffffff", "#7cc4ff")
        }
    }

    var swatchColor: Color {
        switch self {
        case .light: return .white
        case .sepia: return Color(red: 0.957, green: 0.925, blue: 0.847)
        case .dark: return Color(white: 0.14)
        case .highContrast: return .black
        }
    }

    var inkPreviewColor: Color {
        switch self {
        case .light: return Color(white: 0.15)
        case .sepia: return Color(red: 0.26, green: 0.20, blue: 0.13)
        case .dark: return Color(white: 0.90)
        case .highContrast: return .white
        }
    }

    var nsBackgroundColor: NSColor {
        switch self {
        case .light:
            return .white
        case .sepia:
            return NSColor(calibratedRed: 0.957, green: 0.925, blue: 0.847, alpha: 1)
        case .dark:
            return NSColor(calibratedWhite: 0.11, alpha: 1)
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
        case .standard: return "46rem"
        case .wide: return "60rem"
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

struct EPUBReaderAppearance: Equatable {
    var theme: EPUBReaderTheme = .light
    var fontFamily: EPUBFontFamily = .publisher
    var fontScale: Int = 100
    var lineSpacing: Double = 1.65
    var pageWidth: EPUBPageWidth = .standard
    var layoutMode: EPUBLayoutMode = .continuous
    var usePublisherFormatting: Bool = false

    init() {}

    init(defaultThemeRaw: String, defaultLayoutRaw: String, defaultFontScale: Int) {
        self.theme = EPUBReaderTheme(rawValue: defaultThemeRaw) ?? .light
        self.layoutMode = EPUBLayoutMode(rawValue: defaultLayoutRaw) ?? .continuous
        self.fontScale = max(80, min(200, defaultFontScale))
    }

    init(corePreferences: BookPreferences) {
        self.theme = EPUBReaderTheme(rawValue: corePreferences.theme) ?? .light
        self.fontFamily = EPUBFontFamily(rawValue: corePreferences.fontFamily) ?? .publisher
        self.fontScale = Int(corePreferences.fontScale)
        self.lineSpacing = corePreferences.lineSpacing
        self.pageWidth = EPUBPageWidth(rawValue: corePreferences.pageWidth) ?? .standard
        self.layoutMode = EPUBLayoutMode(coreMode: corePreferences.layoutMode)
    }

    func toCorePreferences(bookId: String) -> BookPreferences {
        BookPreferences(
            bookId: bookId,
            theme: theme.rawValue,
            fontFamily: usePublisherFormatting ? EPUBFontFamily.publisher.rawValue : fontFamily.rawValue,
            fontScale: UInt32(max(80, min(200, fontScale))),
            lineSpacing: lineSpacing,
            pageWidth: pageWidth.rawValue,
            layoutMode: layoutMode.coreMode,
            updatedAt: 0
        )
    }

    var css: String {
        let colors = theme.colors
        let fontRule = (!usePublisherFormatting ? fontFamily.cssFontFamily : nil)
            .map { "font-family: \($0) !important;" } ?? ""
        let lineHeight = String(format: "%.2f", lineSpacing)

        let layoutCSS: String
        switch layoutMode {
        case .continuous:
            layoutCSS = """
            html, body {
                height: auto !important;
                overflow-x: hidden !important;
                overflow-y: auto !important;
            }
            body {
                max-width: \(pageWidth.maxWidthCSS) !important;
                margin: 0 auto !important;
                padding: 2.25rem max(1.5rem, 5vw) !important;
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
                padding: 1.75rem 3rem !important;
                box-sizing: border-box !important;
                column-width: calc(100vw - 6rem) !important;
                column-gap: 6rem !important;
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
                padding: 1.75rem 3rem !important;
                box-sizing: border-box !important;
                column-width: calc((100vw - 9rem) / 2) !important;
                column-gap: 3rem !important;
                column-fill: auto !important;
                max-width: none !important;
            }
            """
        }

        if usePublisherFormatting {
            return """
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
            margin-bottom: 0.85em;
            \(fontRule)
        }
        h1, h2, h3, h4 {
            line-height: 1.3 !important;
            margin-top: 1.25em;
            margin-bottom: 0.55em;
            break-inside: avoid !important;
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
            startAtLastPage: true
        )
    }
}
