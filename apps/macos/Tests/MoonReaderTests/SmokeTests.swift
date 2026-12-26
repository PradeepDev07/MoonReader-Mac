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
        XCTAssertTrue(appearance.css.contains("column-width: calc(100vw - 6rem)"))
        XCTAssertTrue(appearance.css.contains("column-gap: 6rem"))

        appearance.layoutMode = .twoPage
        XCTAssertTrue(appearance.css.contains("column-width: calc((100vw - 9rem) / 2)"))
        XCTAssertTrue(appearance.css.contains("column-gap: 3rem"))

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

    func testFullWindowRouteAndResponsiveTwoPageAdaptation() {
        let book = BookRecord(
            id: "book-route",
            title: "Route Book",
            format: .epub,
            filePath: "/tmp/route.epub",
            fileSize: 2048,
            contentHash: "hash",
            importedAt: 10,
            author: nil,
            publisher: nil,
            description: nil,
            coverPath: nil
        )
        let session = ReaderSession(id: book.id, book: book)
        let route: AppRoute = .reader(session)
        XCTAssertNotEqual(route, .library)

        XCTAssertEqual(ReaderSizeClass(width: 680), .compact)
        XCTAssertEqual(ReaderSizeClass(width: 900), .medium)
        XCTAssertEqual(ReaderSizeClass(width: 1280), .wide)

        var appearance = EPUBReaderAppearance()
        appearance.layoutMode = .twoPage
        appearance.paragraphSpacingEm = 1.15
        appearance.textAlignment = .justify
        XCTAssertEqual(appearance.effectiveLayoutMode(forWidth: 700), .paginated)
        XCTAssertEqual(appearance.effectiveLayoutMode(forWidth: 950), .paginated)
        XCTAssertEqual(appearance.effectiveLayoutMode(forWidth: 1280), .twoPage)
        XCTAssertTrue(appearance.css.contains("margin-bottom: 1.15em;"))
        XCTAssertTrue(appearance.css.contains("text-align: justify !important;"))
    }

    func testHighlightPresetsHexValidationContrastAndPersistence() {
        XCTAssertEqual(HighlightAppearance.default.highlightHex, "#6B5428")
        XCTAssertEqual(HighlightPreset.allPresets.count, 6)
        XCTAssertEqual(HighlightPreset.mutedGold.hex, "#756126")
        XCTAssertEqual(HighlightPreset.teal.hex, "#245B58")
        XCTAssertEqual(HighlightPreset.mutedIndigo.hex, "#454477")
        XCTAssertEqual(HighlightPreset.dustyRose.hex, "#70424F")
        XCTAssertEqual(HighlightPreset.olive.hex, "#515D32")

        if case .valid(let hex3, _) = HighlightHexValidator.validate("#f80") {
            XCTAssertEqual(hex3, "#FF8800")
        } else {
            XCTFail("Expected #RGB to expand cleanly")
        }
        if case .valid(let hex8, let rgba8) = HighlightHexValidator.validate("#245B5880") {
            XCTAssertEqual(hex8, "#245B5880")
            XCTAssertEqual(rgba8.a, 128.0 / 255.0, accuracy: 0.01)
        } else {
            XCTFail("Expected #RRGGBBAA to parse")
        }
        if case .invalid = HighlightHexValidator.validate("6B5428") {} else {
            XCTFail("Expected missing # to be rejected")
        }
        if case .invalid = HighlightHexValidator.validate("#12ZZ88") {} else {
            XCTFail("Expected non-hex chars to be rejected")
        }

        // Verify luminance contrast across Light, Sepia, Dark, and High Contrast themes
        for theme in EPUBReaderTheme.allCases {
            var hl = HighlightAppearance.default
            hl.selectPreset(.softAmber)
            let fgHex = hl.resolvedForegroundHex(themeBackgroundHex: theme.colors.background)
            if case .valid(_, let fgRGBA) = HighlightHexValidator.validate(fgHex),
               case .valid(_, let bgRGBA) = HighlightHexValidator.validate(theme.colors.background) {
                let surface = HighlightContrastCalculator.composite(
                    hl.highlightRGBA,
                    alpha: hl.effectiveAlpha,
                    over: bgRGBA
                )
                XCTAssertGreaterThan(HighlightContrastCalculator.contrastRatio(between: surface, and: fgRGBA), 3.0)
            } else {
                XCTFail("Expected valid resolved foreground and theme background hex")
            }
        }

        // Global vs per-book override persistence
        let suiteName = "moonreader.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HighlightAppearanceStore(bookID: "book-1", defaults: defaults)
        var global = HighlightAppearance.default
        global.selectPreset(.teal)
        global.opacity = 0.70
        store.updateGlobal(global)

        var bookCustom = global
        bookCustom.highlightHex = "#454477"
        bookCustom.foregroundMode = .custom
        bookCustom.customForegroundHex = "#FFFFFF"
        store.updateForCurrentBook(bookCustom)

        let reloaded = HighlightAppearanceStore(bookID: "book-1", defaults: defaults)
        XCTAssertTrue(reloaded.isUsingBookOverride)
        XCTAssertEqual(reloaded.activeAppearance.highlightHex, "#454477")
        XCTAssertEqual(
            reloaded.activeAppearance.resolvedForegroundHex(themeBackgroundHex: EPUBReaderTheme.dark.colors.background),
            "#FFFFFF"
        )

        reloaded.resetBookOverrideToGlobal()
        XCTAssertFalse(reloaded.isUsingBookOverride)
        XCTAssertEqual(reloaded.activeAppearance.highlightHex, "#245B58")
    }

    func testSpeechSegmentsUnicodeOffsetsSpeedPersistenceAndWebKitScripts() {
        let sample = "First line with “quotes” and em—dash. Second sentence! 日本語テスト。"
        let segments = SpeechService.buildSentenceSegments(from: sample)
        XCTAssertGreaterThanOrEqual(segments.count, 3)

        let ns = sample as NSString
        for segment in segments {
            let extracted = ns.substring(with: NSRange(location: segment.startOffset, length: segment.endOffset - segment.startOffset))
            XCTAssertEqual(extracted, segment.text)
        }

        XCTAssertEqual(SpeechService.speedPresets, [0.75, 1.0, 1.25, 1.5, 1.75, 2.0])
        let suiteName = "moonreader.speech.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let speech = SpeechService(defaults: defaults)
        speech.applyRate(1.5)
        speech.selectedVoiceIdentifier = "com.apple.voice.compact.en-US.Samantha"
        let reloaded = SpeechService(defaults: defaults)
        XCTAssertEqual(reloaded.rate, 1.5, accuracy: 0.001)
        XCTAssertEqual(reloaded.selectedVoiceIdentifier, "com.apple.voice.compact.en-US.Samantha")
        reloaded.stop()
        XCTAssertFalse(reloaded.isSpeaking)
        XCTAssertNil(reloaded.activeHighlight)

        let applyJS = EPUBSpeechScripts.applyHighlightScript(
            startOffset: 0,
            endOffset: 10,
            backgroundCSS: "rgba(107, 84, 40, 0.820)",
            foregroundCSS: "#F7F5F0",
            scrollIntoView: true,
            smoothScroll: false
        )
        XCTAssertTrue(applyJS.contains("data-moonreader-speech"))
        XCTAssertFalse(applyJS.contains("Now reading"))
        XCTAssertFalse(applyJS.contains("Currently being read aloud"))
        XCTAssertTrue(EPUBSpeechScripts.clearHighlightScript.contains("normalize()"))
        XCTAssertTrue(EPUBSpeechScripts.updateHighlightStyleScript(backgroundCSS: "rgba(1, 2, 3, 0.5)", foregroundCSS: "#FFFFFF").contains("mark.style.backgroundColor"))
    }
}
