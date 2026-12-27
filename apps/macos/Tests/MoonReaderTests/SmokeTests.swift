import MoonReaderCore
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

    func testEPUBOnlyDisplayHelpers() {
        XCTAssertEqual(BookFormat.epub.displayName, "EPUB")
        XCTAssertEqual(MoonReaderFormatters.symbol(for: .epub), "book.closed")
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

    func testPhase2FoundationTokensExtendedPreferencesAndErrorFormatting() {
        XCTAssertFalse(MoonReaderFormatters.isFinished(progressFraction: 0.97))
        XCTAssertTrue(MoonReaderFormatters.isFinished(progressFraction: 0.98))
        XCTAssertTrue(MoonReaderFormatters.isFinished(progressFraction: 1.0))

        XCTAssertNil(MoonReaderMotion.quickTransition(reduceMotion: true))
        XCTAssertNotNil(MoonReaderMotion.quickTransition(reduceMotion: false))
        XCTAssertNil(MoonReaderMotion.layoutTransition(reduceMotion: true))
        XCTAssertNotNil(MoonReaderMotion.layoutTransition(reduceMotion: false))

        let coreMsg = MoonReaderErrorFormatter.message(for: CoreError.InvalidInput("Bad EPUB archive"))
        XCTAssertEqual(coreMsg, "Bad EPUB archive")

        let suiteName = "moonreader.extprefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = BookExtendedPreferencesStore(defaults: defaults)
        XCTAssertEqual(store.load(bookID: "missing-book"), .default)

        // Corrupted payload falls back safely to defaults.
        defaults.set(Data("not-json".utf8), forKey: "moonreader.bookExtendedPreferences.corrupt")
        XCTAssertEqual(store.load(bookID: "corrupt"), .default)

        // Out-of-range values clamp safely on save/load.
        let custom = BookExtendedPreferences(
            usePublisherFormatting: true,
            textAlignmentRaw: "Justify",
            paragraphSpacingEm: 9.0,
            brightness: 0.1
        )
        store.save(custom, bookID: "book-ext-1")
        let loaded = store.load(bookID: "book-ext-1")
        XCTAssertTrue(loaded.usePublisherFormatting)
        XCTAssertEqual(loaded.textAlignmentRaw, "Justify")
        XCTAssertEqual(loaded.paragraphSpacingEm, 1.60, accuracy: 0.001)
        XCTAssertEqual(loaded.brightness, 0.55, accuracy: 0.001)
    }

    func testPhase3CollectionsOverlayAndSmartRuleValidation() {
        let suiteName = "moonreader.phase3.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let overlay = UserCollectionOverlayStore(defaults: defaults)
        let c1 = CollectionRecord(id: "col-1", name: "Fiction", createdAt: 10)
        let c2 = CollectionRecord(id: "col-2", name: "History", createdAt: 20)

        overlay.rename(collectionID: "col-1", to: "Zebra Classics")
        XCTAssertEqual(overlay.displayName(for: c1), "Zebra Classics")
        let sortedVisible = overlay.visibleCollections(from: [c1, c2])
        XCTAssertEqual(sortedVisible.map(\.id), ["col-2", "col-1"])

        overlay.hide(collectionID: "col-2")
        XCTAssertEqual(overlay.visibleCollections(from: [c1, c2]).map(\.id), ["col-1"])

        overlay.unhide(collectionID: "col-2", displayName: "Ancient History")
        XCTAssertEqual(overlay.visibleCollections(from: [c1, c2]).map(\.id), ["col-2", "col-1"])
        XCTAssertEqual(overlay.displayName(for: c2), "Ancient History")

        XCTAssertNotNil(SmartCollectionValidation.validate(name: "   ", existingNames: ["Unread"]))
        XCTAssertNotNil(SmartCollectionValidation.validate(name: "unread", existingNames: ["Unread"]))
        XCTAssertNil(SmartCollectionValidation.validate(name: "Sci-Fi", existingNames: ["Unread"]))

        XCTAssertTrue(NavigationItem.library.supportsSearch)
        XCTAssertTrue(NavigationItem.collections.supportsSearch)
        XCTAssertFalse(NavigationItem.statistics.supportsSearch)
        XCTAssertFalse(NavigationItem.settings.supportsSearch)
        XCTAssertFalse(NavigationItem.catalogs.supportsSearch)
    }

    func testPhase4EPUBPersistencePreservesFontAndAtomicAnnotationsRecovery() throws {
        // 1. Publisher formatting must never overwrite the user's chosen custom font.
        var appearance = EPUBReaderAppearance()
        appearance.fontFamily = .serif
        appearance.usePublisherFormatting = true
        appearance.textAlignment = .justify
        appearance.paragraphSpacingEm = 1.25
        appearance.brightness = 0.85

        let corePrefs = appearance.toCorePreferences(bookId: "epub-1")
        XCTAssertEqual(corePrefs.fontFamily, EPUBFontFamily.serif.rawValue)

        let ext = appearance.toExtendedPreferences()
        let restored = EPUBReaderAppearance(corePreferences: corePrefs, extendedPreferences: ext)
        XCTAssertEqual(restored.fontFamily, .serif)
        XCTAssertTrue(restored.usePublisherFormatting)
        XCTAssertEqual(restored.textAlignment, .justify)
        XCTAssertEqual(restored.paragraphSpacingEm, 1.25, accuracy: 0.001)
        XCTAssertEqual(restored.brightness, 0.85, accuracy: 0.001)

        // 2. Atomic EPUBAnnotationsStore persistence + .bak corruption recovery.
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("moonreader-annotations-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = EPUBAnnotationsStore(directoryURL: tempDir)
        let a1 = EPUBAnnotation(
            id: "ann-1",
            bookId: "epub-1",
            chapterHref: "ch1.xhtml",
            chapterTitle: "Chapter 1",
            spineIndex: 0,
            quote: "The lantern glowed across the harbor.",
            prefixContext: "At dusk, ",
            suffixContext: " Her footsteps",
            anchor: "/0/2",
            scrollFraction: 0.25,
            color: .amber,
            note: "Opening motif",
            createdAt: 100,
            updatedAt: 100
        )
        let a2 = EPUBAnnotation(
            id: "ann-2",
            bookId: "epub-1",
            chapterHref: "ch2.xhtml",
            chapterTitle: "Chapter 2",
            spineIndex: 1,
            quote: "Salt spray clung to the brass astrolabe.",
            prefixContext: "",
            suffixContext: "",
            anchor: "/0/4",
            scrollFraction: 0.50,
            color: .sage,
            note: "",
            createdAt: 200,
            updatedAt: 200
        )

        try store.save([a1], bookID: "epub-1")
        try store.save([a1, a2], bookID: "epub-1")
        let loaded = store.load(bookID: "epub-1")
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded.first?.id, "ann-2")

        // Corrupt primary JSON; store should quarantine it and recover cleanly from .bak.
        let primaryURL = tempDir.appendingPathComponent("epub-1.json")
        try Data("{corrupt".utf8).write(to: primaryURL, options: .atomic)
        let recovered = store.load(bookID: "epub-1")
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(recovered.first?.id, "ann-1")

        let renderJS = EPUBAnnotationScripts.renderHighlightsScript(annotations: recovered, theme: .sepia)
        XCTAssertTrue(renderJS.contains("data-moonreader-annotation"))
        XCTAssertTrue(renderJS.contains("The lantern glowed across the harbor."))
    }

    func testPhase5StatisticsDatesAndSettingsCategories() {
        XCTAssertEqual(SettingsCategory.allCases.count, 5)
        for category in SettingsCategory.allCases {
            XCTAssertFalse(category.rawValue.isEmpty)
            XCTAssertFalse(category.symbol.isEmpty)
        }

        // Verify UTC calendar date buckets map to weekday+day labels without D-13 jargon.
        let dec26 = DailyReadingBucket(dayEpoch: 1_766_707_200, totalSeconds: 1800, sessions: 2)
        let dec27 = DailyReadingBucket(dayEpoch: 1_766_793_600, totalSeconds: 900, sessions: 1)
        let points = ReadingStatisticsPresenter.dayPoints(from: [dec26, dec27])
        XCTAssertEqual(points.count, 2)
        XCTAssertFalse(points[0].shortLabel.hasPrefix("D-"))
        XCTAssertEqual(points[1].shortLabel, "Today")
        XCTAssertEqual(points[0].minutes, 30.0, accuracy: 0.001)
        XCTAssertEqual(ReadingStatisticsPresenter.fourteenDayTotalSeconds([dec26, dec27]), 2700)
        XCTAssertEqual(ReadingStatisticsPresenter.activeDayCount([dec26, dec27]), 2)
        XCTAssertEqual(ReadingStatisticsPresenter.completionRate(completed: 3, totalBooks: 10), 0.3, accuracy: 0.001)
        XCTAssertEqual(ReadingStatisticsPresenter.completionRate(completed: 0, totalBooks: 0), 0.0, accuracy: 0.001)
    }
}
