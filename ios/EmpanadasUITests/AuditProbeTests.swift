import ObjectiveC
import XCTest

/// Temporary: what the audit's findings hold, and what the screen shows as they come in.
final class AuditProbeTests: XCTestCase {
    private var shot = 0

    @MainActor func testClippedText() throws {
        for screen in ["home", "messages", "leaderboard", "profile", "updates"] {
            try probe(screen, size: nil, for: .textClipped, rounds: 2)
        }
    }

    @MainActor func testClippedLargeText() throws {
        for screen in ["home", "messages", "leaderboard", "updates"] {
            try probe(screen, size: "UICTContentSizeCategoryAccessibilityL", for: .textClipped, rounds: 1)
        }
    }

    @MainActor func testContrast() throws {
        for screen in ["save-points", "leaderboard", "settings"] {
            try probe(screen, size: nil, for: .contrast, rounds: 2)
        }
    }

    @MainActor
    private func probe(_ screen: String, size: String?, for types: XCUIAccessibilityAuditType, rounds: Int) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demoScreen", screen] + (size.map { ["-UIPreferredContentSizeCategoryName", $0] } ?? [])
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        Thread.sleep(forTimeInterval: 3)
        for round in 1...rounds {
            var count = 0
            let started = Date()
            log("\(screen) \(size ?? "L") round \(round) begins")
            do {
                try app.performAccessibilityAudit(for: types) { issue in
                    count += 1
                    let element = issue.element.map { "type \($0.elementType.rawValue) '\($0.label)' \($0.frame)" } ?? "no element"
                    self.log("\(screen) round \(round) #\(count) \(issue.compactDescription) | \(element) | \(((issue as AnyObject) as? NSObject).map { Self.fields(of: $0) } ?? ""))")
                    if count <= 2 { self.save("\(screen)-\(size == nil ? "l" : "ax")-\(round)-\(count)") }
                    return true
                }
            } catch {
                log("\(screen) round \(round) threw \(error)")
            }
            log("\(screen) round \(round) ends: \(count) in \(Date().timeIntervalSince(started)) s")
        }
        if size == nil, let tree = try? app.snapshot() { walk(tree, screen) }
    }

    private func log(_ text: String) {
        print("PROBE " + text.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(1800))
    }

    @MainActor
    private func walk(_ node: any XCUIElementSnapshot, _ screen: String) {
        if node.elementType == .staticText { log("\(screen) text '\(node.label)' \(node.frame)") }
        for child in node.children { walk(child, screen) }
    }

    private static func fields(of object: NSObject) -> String {
        var out: [String] = []
        var current: AnyClass? = type(of: object)
        while let owner = current, owner != NSObject.self {
            var count: UInt32 = 0
            if let ivars = class_copyIvarList(owner, &count) {
                for index in 0..<Int(count) {
                    guard let name = ivar_getName(ivars[index]) else { continue }
                    let kind = ivar_getTypeEncoding(ivars[index]).map { String(cString: $0) } ?? "?"
                    let value = kind.hasPrefix("@") ? object_getIvar(object, ivars[index]).map { "\($0)" } ?? "nil" : kind
                    out.append("\(String(cString: name))=\(value.prefix(500))")
                }
                free(ivars)
            }
            current = class_getSuperclass(owner)
        }
        return out.joined(separator: "; ")
    }

    @MainActor
    private func save(_ name: String) {
        guard let path = ProcessInfo.processInfo.environment["SCREENSHOTS_DIR"], !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path).appendingPathComponent("probe", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent("\(name).png"))
    }
}
