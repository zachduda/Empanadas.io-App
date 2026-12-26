import XCTest
@testable import Empanadas

final class SessionsTests: XCTestCase {
    private let reply = """
        {"ok":true,"api":1,"sessions":[
          {"id":4,"name":"Empanadas.io for iPhone","kind":"ios","app":true,"ip":"203.0.113.9","seconds_ago":0,"current":true},
          {"id":9,"name":"Safari on Mac","kind":"computer","app":false,"ip":"198.51.100.2","seconds_ago":7200,"current":false},
          {"id":12,"name":"Empanadas.io App","kind":"desktop","app":true,"ip":"198.51.100.3","seconds_ago":null,"current":false}],
         "trusted_browsers":1,
         "activity":[{"id":77,"action":"SIGNED IN [iOS App, Browser]","seconds_ago":30}],
         "csrf":"abc"}
        """

    func testReadsTheSessions() throws {
        let data = try JSONDecoder().decode(AccountSessions.self, from: Data(reply.utf8))
        XCTAssertEqual(data.current?.id, 4)
        XCTAssertEqual(data.others.map(\.id), [9, 12])
        XCTAssertTrue(data.hasOtherApps)
        XCTAssertFalse(data.nothingToSignOut)
        XCTAssertEqual(data.trustedBrowsers, 1)
        XCTAssertEqual(data.activity.first?.action, "SIGNED IN [iOS App, Browser]")
        XCTAssertEqual(data.csrf, "abc")
        XCTAssertNil(data.others[1].secondsAgo)
        XCTAssertEqual(data.others[1].systemImage, "desktopcomputer")
    }

    func testAMalformedSessionIsDroppedAlone() throws {
        let json = """
            {"ok":true,"sessions":[{"id":4,"name":"iPhone","kind":"ios","app":true,"ip":"","seconds_ago":0,"current":true},
              {"id":9,"name":null,"ip":null},{"name":"no id"}],
             "activity":[{"id":77,"action":"SIGNED IN"},{"id":78,"action":null}]}
            """
        let data = try JSONDecoder().decode(AccountSessions.self, from: Data(json.utf8))
        XCTAssertEqual(data.current?.id, 4)
        XCTAssertEqual(data.others.map(\.id), [9], "one without an id can't be signed out")
        XCTAssertEqual(data.others.first?.name, "Unknown Device")
        XCTAssertEqual(data.activity.map(\.id), [77])
    }

    func testOnlyThisDeviceHasNothingToSignOut() throws {
        let json = """
            {"ok":true,"sessions":[{"id":1,"name":"x","kind":"ios","app":true,"ip":"","seconds_ago":0,"current":true}],
             "trusted_browsers":0}
            """
        let data = try JSONDecoder().decode(AccountSessions.self, from: Data(json.utf8))
        XCTAssertTrue(data.nothingToSignOut)
        XCTAssertTrue(data.activity.isEmpty)
    }

    func testSaysWhoWasSignedOut() {
        let all = SessionsModel.signedOutNotice(includingApps: true, keptApps: true, trusted: 1)
        XCTAssertEqual(all.title, "Signed Out Everywhere")
        XCTAssertTrue(all.message.contains("Every other device"))
        XCTAssertTrue(all.message.contains("2FA"))
        let web = SessionsModel.signedOutNotice(includingApps: false, keptApps: true, trusted: 0)
        XCTAssertEqual(web.title, "Browsers Signed Out")
        XCTAssertTrue(web.message.contains("apps are still signed in"))
        XCTAssertFalse(web.message.contains("device"))
    }

    func testFriendlyFailures() {
        XCTAssertEqual(SessionsModel.message(for: .unavailable("not_found")), "That session has already signed out.")
        XCTAssertEqual(SessionsModel.message(for: .unavailable("current")), "To sign out this device, use Sign Out in Settings.")
        XCTAssertTrue(SessionsModel.message(for: .unavailable("tfa_required")).contains("Two-Factor Authentication"))
        XCTAssertEqual(SessionTime.ago(5), "Just now")
        XCTAssertEqual(SessionTime.ago(3 * 3600), "3 hours ago")
        XCTAssertEqual(SessionTime.ago(8 * 86400), "1 week ago")
        XCTAssertEqual(SessionTime.ago(nil), "")
    }
}
