import UIKit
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
        let tabBar = app.tabBars.firstMatch
        let bottom = tabBar.exists ? tabBar.frame.minY - 24 : app.windows.firstMatch.frame.maxY
        let screenshot = app.screenshot()
        var issues: [String] = []
        var frames: [CGRect] = []
        try app.performAccessibilityAudit { issue in
            if self.isFalsePositive(issue, on: screen, above: bottom) { return true }
            let element = issue.element.map { "type \($0.elementType.rawValue) '\($0.label)' \($0.frame)" } ?? "no element"
            issues.append("\(screen): \(issue.compactDescription): \(element): \(issue.detailedDescription)"
                .replacingOccurrences(of: "\n", with: " "))
            if let frame = issue.element?.frame { frames.append(frame) }
            return true
        }
        if !issues.isEmpty { try save(screenshot, marking: frames, as: screen) }
        for issue in issues { XCTFail(issue) }
    }

    /// Only findings checked by eye or measured on the screenshots.
    @MainActor
    private func isFalsePositive(_ issue: XCUIAccessibilityAuditIssue, on screen: String, above bottom: CGFloat) -> Bool {
        let label = issue.element?.label ?? ""
        // An email address and the site's name are what VoiceOver should say.
        if issue.compactDescription.contains("human-readable") {
            return label.contains("@") || label == "Empanadas.io"
        }
        switch issue.auditType {
        case .contrast:
            // Under the see-through tab bar, or scrolled out of sight: the audit measures the bar's pixels.
            if let frame = issue.element?.frame, frame.maxY > bottom { return true }
            // White and near-white on navy, 7:1 or better.
            return screen == "welcome"
                && ["Welcome!", "An account saves", "Privacy Policy", "Terms", "Nope."].contains { label.hasPrefix($0) }
        case .textClipped:
            // System controls that draw their whole text.
            return (screen == "messages" && label == "Search Messages") || (screen == "settings" && label == "Match Device")
        default:
            return false
        }
    }

    private func save(_ screenshot: XCUIScreenshot, marking frames: [CGRect], as name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["SCREENSHOTS_DIR"], !path.isEmpty else { return }
        let image = screenshot.image
        let marked = UIGraphicsImageRenderer(size: image.size).pngData { context in
            image.draw(at: .zero)
            UIColor.magenta.setStroke()
            for frame in frames { context.stroke(frame) }
        }
        let folder = URL(fileURLWithPath: path).appendingPathComponent("audit", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try marked.write(to: folder.appendingPathComponent("\(name).png"))
    }
}
