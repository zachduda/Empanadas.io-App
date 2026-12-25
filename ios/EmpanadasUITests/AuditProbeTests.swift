import XCTest

/// Temporary: what the audit's findings without an element are about.
final class AuditProbeTests: XCTestCase {
    @MainActor func testControl() throws { try probe("clipped") }
    @MainActor func testControlLargest() throws { try probe("clipped", size: "UICTContentSizeCategoryAccessibilityXXXL") }
    @MainActor func testControlExtraLarge() throws { try probe("clipped", size: "UICTContentSizeCategoryXXXL") }
    @MainActor func testEachLargest() throws {
        for screen in ["home", "games", "messages", "leaderboard", "settings", "profile", "updates", "save-points", "welcome",
                       "conversation", "find-friends", "feedback", "player"] {
            try probe(screen, size: "UICTContentSizeCategoryAccessibilityXXXL")
        }
    }

    @MainActor
    private func probe(_ screen: String, size: String? = nil) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demoScreen", screen] + (size.map { ["-UIPreferredContentSizeCategoryName", $0] } ?? [])
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        Thread.sleep(forTimeInterval: 3)
        let name = "\(screen) \(size?.suffix(18) ?? "usual")"
        for text in app.staticTexts.allElementsBoundByIndex.prefix(screen == "clipped" ? 40 : 0) {
            print("PROBE \(name): text '\(text.label)' \(text.frame)")
        }
        if let path = ProcessInfo.processInfo.environment["SCREENSHOTS_DIR"], !path.isEmpty {
            let folder = URL(fileURLWithPath: path).appendingPathComponent("samples", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try app.screenshot().pngRepresentation.write(to: folder.appendingPathComponent("\(name).png"))
        }
        print("PROBE \(name): starts")
        do {
            try app.performAccessibilityAudit(for: .textClipped) { issue in
                let element = issue.element.map { "'\($0.label)' \($0.frame)" } ?? "no element"
                print("PROBE \(name): \(issue.compactDescription): \(element)")
                print("PROBE \(name):   \(issue.detailedDescription)")
                return true
            }
        } catch {
            print("PROBE \(name): \(error)")
        }
        print("PROBE \(name): ends")
    }
}
