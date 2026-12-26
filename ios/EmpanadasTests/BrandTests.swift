import SwiftUI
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

    /// Without it every button, link and the selected tab is the system's blue.
    func testTheAccentIsTheSites() throws {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "NSAccentColorName") as? String, "AccentColor")
        let brand = try XCTUnwrap(UIColor(named: "AccentColor"))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let own = try XCTUnwrap(scene.windows.first?.tintColor)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            XCTAssertEqual(own.resolvedColor(with: traits), brand.resolvedColor(with: traits))
        }
    }

    override nonisolated class func setUp() {
        super.setUp()
        MainActor.assumeIsolated { XCTestObservationCenter.shared.addTestObserver(TintLog.shared) }
    }

    func testNoWordIsBrokenAtTheLargestTextSize() {
        func height(_ view: some View) -> CGFloat {
            UIHostingController(rootView: view.font(.brand(.headline, .semibold)).dynamicTypeSize(.accessibility5))
                .sizeThatFits(in: CGSize(width: 240, height: 10_000)).height
        }
        let line = height(Text("Go"))
        XCTAssertGreaterThan(height(Text("Leaderboards")), line * 1.5, "not too long for the line, so it tests nothing")
        XCTAssertLessThanOrEqual(height(WholeWords("Leaderboards")), line)
        XCTAssertLessThan(height(WholeWords("Leaderboards Go")), line * 2, "both words smaller, one to a line")
        XCTAssertEqual(height(WholeWords("Go")), line)
        XCTAssertLessThanOrEqual(height(WholeWords("10:25:00\u{202F}AM")), line, "a time keeps its AM on the line")
    }

    func testTheEndsOfARowGoOneUnderTheOtherWhenTheyDontFit() {
        func height(_ trailing: String?) -> CGFloat {
            UIHostingController(rootView: EndsRow { Text("Experience") } trailing: { if let trailing { Text(trailing).lineLimit(1) } })
                .sizeThatFits(in: CGSize(width: 240, height: 10_000)).height
        }
        let line = height(nil)
        XCTAssertEqual(height("733 XP"), line)
        XCTAssertGreaterThan(height("733 XP to Eldest Empanada"), line * 1.8)
    }
}

/// TEMPORARY: finds what turns the accent into the system's blue in the screenshots.
@MainActor
final class TintLog: NSObject, XCTestObservation {
    static let shared = TintLog()

    nonisolated func testCaseWillStart(_ testCase: XCTestCase) { log(testCase.name) }

    nonisolated func log(_ name: String) {
        MainActor.assumeIsolated {
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: Text("x"))
            window.isHidden = false
            let light = UITraitCollection(userInterfaceStyle: .light)
            let made = window.tintColor.map { "\($0.resolvedColor(with: light))" } ?? "nil"
            let own = scene.windows.map { $0.tintColor.map { "\($0.resolvedColor(with: light))" } ?? "nil" }
            window.isHidden = true
            window.rootViewController = nil
            print("TINTLOG \(name) made=\(made) own=\(own)")
        }
    }
}
