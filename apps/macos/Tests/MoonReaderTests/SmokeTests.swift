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
}
