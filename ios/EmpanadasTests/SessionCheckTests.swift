import XCTest
@testable import Empanadas

/// The site ties a session to the user agent it signed in with, so the
/// native requests must never send a different one, and a "no" from them
/// alone never signs the app out.
final class SessionCheckTests: XCTestCase {
    func testTheSessionAnswerIsReadAsThePlainTextGetdataSends() {
        XCTAssertEqual(SessionCheck.signedIn("1"), true)
        XCTAssertEqual(SessionCheck.signedIn(" 1\n"), true)
        XCTAssertEqual(SessionCheck.signedIn("no_session"), false)
        XCTAssertNil(SessionCheck.signedIn(""))
        XCTAssertNil(SessionCheck.signedIn("<html>Just a moment...</html>"), "a Cloudflare challenge is no answer")
        XCTAssertNil(SessionCheck.signedIn(nil))
    }

    func testAnEstimateKeepsTheLastAgentReadWithThisVersionsToken() {
        let saved = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 EmpanadasiOS/1.4.0 native-app"
        XCTAssertEqual(
            WebEnvironment.estimatedUserAgent(saved: saved, suffix: "EmpanadasiOS/1.5.0 native-app", systemVersion: "18.5", isPad: false),
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 EmpanadasiOS/1.5.0 native-app")
    }

    func testWithNothingSavedTheEstimateNamesTheSystemVersion() {
        XCTAssertEqual(
            WebEnvironment.estimatedUserAgent(saved: nil, suffix: "EmpanadasiOS/1.5.0 native-app", systemVersion: "18.5", isPad: false),
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 EmpanadasiOS/1.5.0 native-app")
        XCTAssertEqual(
            WebEnvironment.estimatedUserAgent(saved: nil, suffix: "EmpanadasiOS/1.5.0 native-app", systemVersion: "17.4.1", isPad: true),
            "Mozilla/5.0 (iPad; CPU OS 17_4_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 EmpanadasiOS/1.5.0 native-app")
    }
}
