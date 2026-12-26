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
}
