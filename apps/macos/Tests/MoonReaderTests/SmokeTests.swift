import MoonReaderCore
import PDFKit
import XCTest
@testable import MoonReader

final class SmokeTests: XCTestCase {
    func testNavigationHasCoreSections() {
        XCTAssertTrue(NavigationItem.allCases.contains(.library))
        XCTAssertTrue(NavigationItem.allCases.contains(.settings))
    }

    func testEPUBReaderAppearanceGeneratesSafeCSSAndJSStringLiteral() {
        var appearance = EPUBReaderAppearance()
        appearance.theme = .sepia
        appearance.fontFamily = .serif
        appearance.fontScale = 120
        appearance.lineSpacing = 1.8
        appearance.pageWidth = .narrow

        let css = appearance.css
        XCTAssertTrue(css.contains("#f4ecd8"))
        XCTAssertTrue(css.contains("font-size: 120%"))
        XCTAssertTrue(css.contains("line-height: 1.80"))
        XCTAssertTrue(css.contains("max-width: 36rem"))
        XCTAssertTrue(css.contains("Georgia, serif"))

        let literal = EPUBReaderAppearance.javascriptStringLiteral("a \"quoted\"\nline </script>")
        XCTAssertTrue(literal.hasPrefix("\""))
        XCTAssertTrue(literal.hasSuffix("\""))
        XCTAssertTrue(literal.contains("\\\"quoted\\\""))
        XCTAssertTrue(literal.contains("\\n"))
    }

    func testRestoreTargetDistinguishesPositionAndSearchHits() {
        let pos = EPUBLocationRestoreTarget.position(
            anchor: "/0/2",
            quote: "Opening line",
            scrollFraction: 0.35
        )
        XCTAssertNil(pos.searchQuery)
        XCTAssertEqual(pos.anchor, "/0/2")
        XCTAssertEqual(pos.scrollFraction, 0.35, accuracy: 0.0001)

        let hit = EPUBLocationRestoreTarget.searchHit(query: "Ishmael", occurrence: 2)
        XCTAssertEqual(hit.searchQuery, "Ishmael")
        XCTAssertEqual(hit.searchOccurrence, 2)
    }

    func testLayoutModesGeneratePagedAndTwoPageCSSAndCoreRoundTrip() {
        var appearance = EPUBReaderAppearance()
        appearance.layoutMode = .paginated
        XCTAssertTrue(appearance.layoutMode.isPaged)
        XCTAssertTrue(appearance.css.contains("column-width: calc(100vw - 5rem)"))

        appearance.layoutMode = .twoPage
        XCTAssertTrue(appearance.css.contains("column-width: calc((100vw - 7.5rem) / 2)"))

        let corePrefs = appearance.toCorePreferences(bookId: "book-42")
        XCTAssertEqual(corePrefs.layoutMode, .twoPage)
        let restored = EPUBReaderAppearance(corePreferences: corePrefs)
        XCTAssertEqual(restored.layoutMode, .twoPage)
        XCTAssertEqual(restored.theme, appearance.theme)
    }

    func testReadingDurationFormatting() {
        XCTAssertEqual(MoonReaderFormatters.readingDuration(seconds: 45), "45s")
        XCTAssertEqual(MoonReaderFormatters.readingDuration(seconds: 180), "3m")
        XCTAssertEqual(MoonReaderFormatters.readingDuration(seconds: 3600), "1h")
        XCTAssertEqual(MoonReaderFormatters.readingDuration(seconds: 5400), "1h 30m")
    }

    func testPDFDisplayLayoutAndInkBoundingRect() {
        XCTAssertEqual(PDFReaderDisplayLayout.singleContinuous.pdfDisplayMode, .singlePageContinuous)
        XCTAssertEqual(PDFReaderDisplayLayout.twoUp.pdfDisplayMode, .twoUp)

        let rect = PDFGeometryHelpers.boundingRect(for: [
            PdfPoint(x: 10, y: 20),
            PdfPoint(x: 40, y: 55),
        ])
        XCTAssertNotNil(rect)
        XCTAssertEqual(rect?.x ?? 0, 8, accuracy: 0.001)
        XCTAssertEqual(rect?.y ?? 0, 18, accuracy: 0.001)
        XCTAssertEqual(rect?.width ?? 0, 34, accuracy: 0.001)
        XCTAssertEqual(rect?.height ?? 0, 39, accuracy: 0.001)
    }

    func testAdditionalFormatDisplayNamesAndCBZSpreadLogic() {
        XCTAssertEqual(BookFormat.cbz.displayName, "CBZ")
        XCTAssertEqual(BookFormat.fb2.displayName, "FB2")
        XCTAssertEqual(BookFormat.rtf.displayName, "RTF")
        XCTAssertEqual(BookFormat.docx.displayName, "DOCX")
        XCTAssertEqual(BookFormat.odt.displayName, "ODT")

        XCTAssertEqual(CBZSpreadHelper.pageIndices(currentIndex: 0, twoPageMode: true, totalPages: 5), [0, 1])
        XCTAssertEqual(CBZSpreadHelper.pageIndices(currentIndex: 4, twoPageMode: true, totalPages: 5), [4])
        XCTAssertEqual(CBZSpreadHelper.step(from: 0, delta: 1, twoPageMode: true, totalPages: 5), 2)
        XCTAssertEqual(CBZSpreadHelper.step(from: 2, delta: -1, twoPageMode: true, totalPages: 5), 0)
    }

    func testSpeechChunkingDictionaryNormalizationAndOfflineTranslationGate() async {
        let chunks = SpeechService.chunkText("First sentence. Second sentence. Third sentence.", maxLength: 32)
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(OfflineDictionaryService.normalizeTerm("  \"hello,\" "), "hello")

        do {
            _ = try await TranslationAdapter.translate(
                text: "Hello",
                targetLanguage: "es",
                explicitNetworkEnabled: false,
                endpointURLString: "https://example.com/translate"
            )
            XCTFail("Expected networkDisabled error when explicit network opt-in is false")
        } catch let error as TranslationAdapterError {
            XCTAssertEqual(error, .networkDisabled)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCatalogNetworkGateAndURLValidation() async {
        XCTAssertThrowsError(try CatalogClient.validateCatalogURL("file:///etc/passwd"))
        XCTAssertNoThrow(try CatalogClient.validateCatalogURL("http://localhost:8080"))

        do {
            _ = try await CatalogClient.fetchOPDS(
                urlString: "https://catalog.example.org/opds",
                explicitNetworkEnabled: false
            )
            XCTFail("Expected networkDisabled error when explicit catalog opt-in is false")
        } catch let error as CatalogClientError {
            XCTAssertEqual(error, .networkDisabled)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testNavigationAccessibilityMetadataIsComplete() {
        for item in NavigationItem.allCases {
            XCTAssertFalse(item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(item.symbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    func testReaderSessionCapturesBookIdentity() {
        let book = BookRecord(
            id: "book-99",
            title: "Sample Novel",
            format: .epub,
            filePath: "/tmp/sample.epub",
            fileSize: 1024,
            contentHash: "abc",
            importedAt: 1,
            author: "Author",
            publisher: nil,
            description: nil,
            coverPath: nil
        )
        let session = ReaderSession(id: book.id, book: book)
        XCTAssertEqual(session.id, "book-99")
        XCTAssertEqual(session.book.title, "Sample Novel")
        XCTAssertEqual(session.book.format, .epub)
    }

    func testDesignSystemTokensAndPublisherFormattingToggle() {
        XCTAssertNil(AppAppearancePreference.system.preferredColorScheme)
        XCTAssertEqual(AppAppearancePreference.light.preferredColorScheme, .light)
        XCTAssertEqual(AppAppearancePreference.dark.preferredColorScheme, .dark)

        for category in SettingsCategory.allCases {
            XCTAssertFalse(category.rawValue.isEmpty)
            XCTAssertFalse(category.symbol.isEmpty)
        }

        var appearance = EPUBReaderAppearance(
            defaultThemeRaw: "Sepia",
            defaultLayoutRaw: "Two-Page",
            defaultFontScale: 130
        )
        XCTAssertEqual(appearance.theme, .sepia)
        XCTAssertEqual(appearance.layoutMode, .twoPage)
        XCTAssertEqual(appearance.fontScale, 130)

        appearance.fontFamily = .mono
        appearance.usePublisherFormatting = true
        XCTAssertFalse(appearance.css.contains("font-family: 'SF Mono'"))
        XCTAssertTrue(appearance.css.contains("#f4ecd8"))
    }
}
