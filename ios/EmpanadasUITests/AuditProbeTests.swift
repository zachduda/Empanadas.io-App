import ObjectiveC
import XCTest

/// Temporary: what the audit's findings without an element are about.
final class AuditProbeTests: XCTestCase {
    @MainActor func testMessages() throws { try probe("messages") }
    @MainActor func testMessagesLargest() throws { try probe("messages", size: "UICTContentSizeCategoryAccessibilityXXXL") }
    @MainActor func testHome() throws { try probe("home") }
    @MainActor func testHomeLargest() throws { try probe("home", size: "UICTContentSizeCategoryAccessibilityXXXL") }
    @MainActor func testHomeMedium() throws { try probe("home", size: "UICTContentSizeCategoryAccessibilityM") }

    @MainActor
    private func probe(_ screen: String, size: String? = nil) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demoScreen", screen] + (size.map { ["-UIPreferredContentSizeCategoryName", $0] } ?? [])
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        Thread.sleep(forTimeInterval: 3)
        let name = "\(screen) \(size?.suffix(18) ?? "usual")"
        print("PROBE \(name): starts")
        do {
            try app.performAccessibilityAudit(for: .textClipped) { issue in
                let element = issue.element.map { "'\($0.label)' \($0.frame)" } ?? "no element"
                print("PROBE \(name): \(issue.compactDescription): \(element)")
                Self.dump(issue, as: "PROBE \(name):   ", depth: 0)
                return true
            }
        } catch {
            print("PROBE \(name): \(error)")
        }
        print("PROBE \(name): ends")
    }

    private static func dump(_ object: NSObject, as prefix: String, depth: Int) {
        var type: AnyClass? = object_getClass(object)
        while let current = type, current != NSObject.self {
            var count: UInt32 = 0
            if let properties = class_copyPropertyList(current, &count) {
                for index in 0..<Int(count) {
                    let key = String(cString: property_getName(properties[index]))
                    guard object.responds(to: NSSelectorFromString(key)) else { continue }
                    let value = object.value(forKey: key)
                    print("\(prefix)\(current).\(key) = \(String(describing: value).replacingOccurrences(of: "\n", with: " ").prefix(500))")
                    if depth < 2, let next = value as? NSObject, String(describing: Swift.type(of: next)).contains("Audit") {
                        dump(next, as: prefix + "  ", depth: depth + 1)
                    }
                }
                free(properties)
            }
            type = class_getSuperclass(current)
        }
    }
}
