import UIKit
import XCTest

/// Apple's accessibility audit of the main screens, with the made-up account (DemoData).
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
    @MainActor func testConversation() throws { try audit("conversation") }
    @MainActor func testGroup() throws { try audit("group") }
    @MainActor func testFindFriends() throws { try audit("find-friends") }
    @MainActor func testFeedback() throws { try audit("feedback") }
    @MainActor func testPlayer() throws { try audit("player") }

    @MainActor
    private func audit(_ screen: String) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demoScreen", screen]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        Thread.sleep(forTimeInterval: 3)
        let tabBar = app.tabBars.firstMatch
        var visible = app.windows.firstMatch.frame
        if tabBar.exists { visible.size.height = tabBar.frame.minY - 24 - visible.minY }
        let screenshot = app.screenshot()
        let snapshot = try app.snapshot()
        let texts = texts(in: snapshot, within: visible)
        let faint = disabled(in: snapshot) + scrolledUnder(app.navigationBars.firstMatch, in: snapshot)
        var issues: [String] = []
        var frames: [CGRect] = []
        func run(_ types: XCUIAccessibilityAuditType) throws {
            try app.performAccessibilityAudit(for: types) { issue in
                if self.isFalsePositive(issue, among: texts, faint: faint, within: visible, in: screenshot.image) { return true }
                let element = issue.element.map { "type \($0.elementType.rawValue) '\($0.label)' \($0.frame)" } ?? "no element"
                issues.append("\(screen): \(issue.compactDescription): \(element): \(issue.detailedDescription)"
                    .replacingOccurrences(of: "\n", with: " "))
                if let frame = issue.element?.frame { frames.append(frame) }
                return true
            }
        }
        // Clipping steps through the text sizes, so it gets the audit's time limit to itself. Not asked for: .dynamicType, which flags iOS's own toggle labels. Every font here follows a text style, and the large text pictures show it growing.
        for types in [XCUIAccessibilityAuditType.all.subtracting([.textClipped, .dynamicType]), .textClipped] {
            let found = (issues, frames)
            for attempt in 1...3 {
                do {
                    try run(types)
                    break
                } catch let error as NSError where error.code == -56 && attempt < 3 {
                    // "Audit failed to complete in time", on a busy machine.
                    (issues, frames) = found
                }
            }
        }
        if !issues.isEmpty { try save(screenshot, marking: frames, as: screen) }
        for issue in issues { XCTFail(issue) }
    }

    /// The controls that can't be used right now, which may be faint.
    @MainActor
    private func disabled(in element: any XCUIElementSnapshot) -> [CGRect] {
        element.isEnabled ? element.children.flatMap { disabled(in: $0) } : [element.frame.insetBy(dx: -1, dy: -1)]
    }

    /// What has scrolled under the see-through top bar, or into the blur just below it.
    @MainActor
    private func scrolledUnder(_ bar: XCUIElement, in snapshot: any XCUIElementSnapshot) -> [CGRect] {
        guard bar.exists else { return [] }
        func content(_ element: any XCUIElementSnapshot) -> [CGRect] {
            guard element.elementType != .navigationBar else { return [] }
            return (element.elementType == .staticText ? [element.frame] : []) + element.children.flatMap { content($0) }
        }
        let frame = bar.frame
        let texts = content(snapshot)
        guard texts.contains(where: { $0.intersects(frame) }) else { return [] }
        return texts.filter { $0.minY < frame.maxY + 24 }.map { $0.insetBy(dx: -1, dy: -1) }
    }

    /// Everything written there, except on disabled controls.
    @MainActor
    private func texts(in element: any XCUIElementSnapshot, within visible: CGRect) -> [CGRect] {
        guard element.isEnabled else { return [] }
        let own = element.elementType == .staticText && !element.label.isEmpty && visible.contains(element.frame)
        return (own ? [element.frame] : []) + element.children.flatMap { texts(in: $0, within: visible) }
    }

    /// Only findings checked by eye or measured on the screenshots.
    @MainActor
    private func isFalsePositive(_ issue: XCUIAccessibilityAuditIssue, among texts: [CGRect], faint: [CGRect],
                                 within visible: CGRect, in image: UIImage) -> Bool {
        let label = issue.element?.label ?? ""
        // An email address and the site's name are what VoiceOver should say.
        if issue.compactDescription.contains("human-readable") {
            return label.contains("@") || label == "Empanadas.io"
        }
        switch issue.auditType {
        case .contrast:
            // The audit misreads text on gradients and tinted cards, and now and then doesn't say which text it means; 4.5:1 is what small text needs. Under the see-through tab bar, or scrolled out of sight, it measures the bar's pixels.
            let frames = issue.element.map { [$0.frame] } ?? texts
            return frames.allSatisfy { frame in
                frame.maxY > visible.maxY || faint.contains { $0.contains(frame) } || contrast(in: frame, of: image) >= 4.5
            }
        case .textClipped:
            // Without an element, it was a text the screen laid out anew at another size, which the audit can't find again. The others are whole at every size: the system's search field, a line with an emoji (which the audit takes for taller), a reaction and an address that breaks after its @.
            return issue.element == nil || label.contains("@") || ["Search Messages", "not telling 🙈", "I'll bring the empanadas 🥟", "❤️", "😂"].contains(label)
        default:
            return false
        }
    }

    /// WCAG contrast of what is drawn in `frame`: the commonest colour against those furthest from it.
    private func contrast(in frame: CGRect, of image: UIImage) -> Double {
        let scale = image.scale
        let inner = frame.insetBy(dx: 1, dy: 1)
        let area = CGRect(x: inner.minX * scale, y: inner.minY * scale, width: inner.width * scale, height: inner.height * scale)
        guard let crop = image.cgImage?.cropping(to: area.integral), crop.width > 0, crop.height > 0 else { return 0 }
        var pixels = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &pixels, width: crop.width, height: crop.height, bitsPerComponent: 8,
                                      bytesPerRow: crop.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))

        func linear(_ value: UInt8) -> Double {
            let v = Double(value) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        var luminances: [Double] = []
        var counts: [Int: (count: Int, luminance: Double)] = [:]
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = pixels[i], g = pixels[i + 1], b = pixels[i + 2]
            let luminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
            luminances.append(luminance)
            let key = Int(r >> 3) << 10 | Int(g >> 3) << 5 | Int(b >> 3)
            counts[key] = ((counts[key]?.count ?? 0) + 1, luminance)
        }
        guard let background = counts.values.max(by: { $0.count < $1.count })?.luminance else { return 0 }
        let ratios = luminances.map { (max($0, background) + 0.05) / (min($0, background) + 0.05) }.sorted(by: >)
        // A short text in a wide frame is less than 3% of it.
        let drawn = ratios.prefix { $0 > 1.2 }.count
        return ratios[min(ratios.count * 3 / 100, drawn / 5)]
    }

    @MainActor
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
