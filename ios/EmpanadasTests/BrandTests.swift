import UIKit
import XCTest
@testable import Empanadas

@MainActor
final class BrandTests: XCTestCase {
    /// A name that isn't registered falls back to the system font without a word, so nothing else would notice.
    func testPoppinsIsRegistered() {
        for weight in Poppins.allCases {
            XCTAssertNotNil(UIFont(name: weight.rawValue, size: 17), "\(weight.rawValue) isn't registered")
        }
    }
}
