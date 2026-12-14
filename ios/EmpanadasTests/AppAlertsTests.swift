import XCTest
@testable import Empanadas

@MainActor
final class AppAlertsTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "AppAlertsTests"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func dashboard(alerts: String) throws -> Dashboard {
        try JSONDecoder().decode(Dashboard.self, from: Data(#"{"ok":true,"account":{"username":"tester"},"alerts":\#(alerts)}"#.utf8))
    }

    func testReadsTheDashboardsAlerts() throws {
        let alerts = try dashboard(alerts: """
            [{"id":7,"key":"7.2","title":"Maintenance","message":"Down at 11.\\nGames play offline.","style":"warning",
              "screens":["home","games"],"dismissible":false,"link":{"url":"https://empanadas.io/updates","label":"Details"},
              "ends":1765760400},
             {"id":8,"message":"Hi"}]
            """).alerts
        XCTAssertEqual(alerts.count, 2)
        let first = alerts[0]
        XCTAssertEqual(first.key, "7.2")
        XCTAssertEqual(first.title, "Maintenance")
        XCTAssertEqual(first.message, "Down at 11.\nGames play offline.")
        XCTAssertEqual(first.style, .warning)
        XCTAssertEqual(first.screens, [.home, .games])
        XCTAssertFalse(first.dismissible)
        XCTAssertEqual(first.link, AppAlert.Link(url: URL(string: "https://empanadas.io/updates")!, label: "Details"))
        XCTAssertEqual(first.ends, Date(timeIntervalSince1970: 1765760400))

        let bare = alerts[1]
        XCTAssertEqual(bare.key, "8", "the id when the site sends no key")
        XCTAssertEqual(bare.style, .info)
        XCTAssertTrue(bare.dismissible)
        XCTAssertTrue(bare.screens.isEmpty, "shown nowhere rather than everywhere")
        XCTAssertNil(bare.link)
    }

    func testOddAlertsAreDroppedAlone() throws {
        let alerts = try dashboard(alerts: """
            [{"id":"x","message":"bad id"},{"message":"no id"},
             {"id":3,"message":"kept","style":"panic","screens":["home","moon"],"link":{"url":"http://insecure.example"}},
             {"id":4,"message":"named link","link":{"url":"https://me@evil.example/"}}]
            """).alerts
        XCTAssertEqual(alerts.map(\.id), [3, 4])
        XCTAssertEqual(alerts[0].style, .info)
        XCTAssertEqual(alerts[0].screens, [.home])
        XCTAssertNil(alerts[0].link, "https only")
        XCTAssertNil(alerts[1].link, "never a name before an @")
        XCTAssertEqual(AppAlert.link("https://empanadas.io", label: "  ")?.label, "Learn More")
    }

    func testADashboardWithoutAlerts() throws {
        let plain = try JSONDecoder().decode(Dashboard.self, from: Data(#"{"ok":true,"account":{"username":"tester"}}"#.utf8))
        XCTAssertTrue(plain.alerts.isEmpty)
        XCTAssertTrue(try dashboard(alerts: "null").alerts.isEmpty)
        XCTAssertTrue(try dashboard(alerts: #"{"id":1}"#).alerts.isEmpty)
    }

    func testWhichShowWhere() {
        let center = AlertCenter(defaults: defaults)
        let now = Date()
        let alerts = [
            AppAlert(id: 1, message: "home only", screens: [.home]),
            AppAlert(id: 2, message: "everywhere"),
            AppAlert(id: 3, message: "over", ends: now.addingTimeInterval(-1)),
            AppAlert(id: 4, message: "later", ends: now.addingTimeInterval(60)),
        ]
        XCTAssertEqual(center.showing(on: .home, from: alerts, now: now).map(\.id), [1, 2, 4])
        XCTAssertEqual(center.showing(on: .settings, from: alerts, now: now).map(\.id), [2, 4])
    }

    func testDismissedStayDismissed() {
        var edited = AppAlert(id: 2, message: "b")
        edited.key = "2.2"
        let alerts = [AppAlert(id: 1, message: "a"), AppAlert(id: 2, message: "b"), AppAlert(id: 3, message: "c", dismissible: false)]

        let center = AlertCenter(defaults: defaults)
        center.dismiss(alerts[1], current: alerts)
        center.dismiss(alerts[2], current: alerts)
        XCTAssertEqual(center.showing(on: .games, from: alerts).map(\.id), [1, 3], "one that can't be dismissed stays")

        let again = AlertCenter(defaults: defaults)
        XCTAssertEqual(again.showing(on: .games, from: alerts).map(\.id), [1, 3], "kept across launches")
        XCTAssertEqual(again.showing(on: .games, from: [edited]).map(\.id), [2], "shown again when the site asks")

        again.dismiss(alerts[0], current: [alerts[0]])
        XCTAssertEqual(again.dismissed, ["1"], "one no longer sent is forgotten")
    }
}
