import XCTest

/// Apple's accessibility audit of each main screen, with the made-up account (DemoData).
final class AccessibilityAuditTests: XCTestCase {
    @MainActor func testHome() throws { try audit("home") }
    @MainActor func testGames() throws { try audit("games") }
    @MainActor func testMessages() throws { try audit("messages") }
    @MainActor func testLeaderboard() throws { try audit("leaderboard") }
    @MainActor func testSettings() throws { try audit("settings") }
    @MainActor func testProfile() throws { try audit("profile") }
    @MainActor func testUpdates() throws { try audit("updates") }
    @MainActor func testSavePoints() throws { try audit("save-points") }
    @MainActor func testWelcome() throws { try audit("welcome") }

    @MainActor
    private func audit(_ screen: String) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demoScreen", screen]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        Thread.sleep(forTimeInterval: 3)

        var issues: [String] = []
        try app.performAccessibilityAudit { issue in
            let element = issue.element.map { "type \($0.elementType.rawValue) '\($0.label)' \($0.frame)" } ?? "no element"
            issues.append("\(screen): \(issue.compactDescription): \(element)".replacingOccurrences(of: "\n", with: " "))
            return true
        }
        for issue in issues {
            XCTFail(issue)
        }
    }
}
