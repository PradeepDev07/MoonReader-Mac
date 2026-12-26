import XCTest
@testable import MoonReader

final class SmokeTests: XCTestCase {
    func testNavigationHasCoreSections() {
        XCTAssertTrue(NavigationItem.allCases.contains(.library))
        XCTAssertTrue(NavigationItem.allCases.contains(.settings))
    }
}
