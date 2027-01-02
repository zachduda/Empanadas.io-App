import XCTest
@testable import Empanadas

final class NetworkLogTests: XCTestCase {
    func testEndpointMasksIdentifiersAndQueryValues() {
        let url = URL(string: "https://empanadas.io/v2/app/messages.php/12345?conversation=abc&page=2")!
        XCTAssertEqual(NetworkLog.endpoint(url), "/v2/app/messages/:id?conversation=…&page=…")
    }

    func testEndpointKeepsThirdPartyHost() {
        let url = URL(string: "https://9c0yt9mrrj7l.statuspage.io/api/v2/status.json")!
        XCTAssertEqual(NetworkLog.endpoint(url), "9c0yt9mrrj7l.statuspage.io/api/v2/status.json")
    }

    func testEndpointMasksLongTokensInPath() {
        let url = URL(string: "https://empanadas.io/v2/auth/aB3dE5fG7hJ9kL1mN3pQ")!
        XCTAssertEqual(NetworkLog.endpoint(url), "/v2/auth/:id")
    }

    func testSensitiveKeysAreRedacted() {
        for key in ["csrf", "access_token", "publicKey", "pin", "email", "message_cipher", "sealed", "franking", "text", "deviceId", "preview", "note", "m", "photo", "photo_seed", "photo_info"] {
            XCTAssertTrue(NetworkLog.isSensitive(key), key)
        }
        for key in ["ok", "reason", "username", "status", "message", "keyboard", "score", "mode"] {
            XCTAssertFalse(NetworkLog.isSensitive(key), key)
        }
    }

    func testWhatWasSearchedForIsRedacted() throws {
        let body = try XCTUnwrap(NetworkLog.body(Data(#"{"ok":true,"terms":["surprise","party"]}"#.utf8), contentType: "application/json"))
        XCTAssertFalse(body.contains("surprise"))
    }

    func testJSONBodyIsRedactedRecursively() throws {
        let json = #"{"ok":true,"csrf":"abc","items":[{"name":"jeff","token":"x"}],"blob":"\#(String(repeating: "aB3", count: 20))"}"#
        let rendered = try XCTUnwrap(NetworkLog.body(Data(json.utf8), contentType: "application/json"))
        XCTAssertTrue(rendered.contains("\"name\" : \"jeff\""))
        XCTAssertFalse(rendered.contains("\"abc\""))
        XCTAssertFalse(rendered.contains("\"x\""))
        XCTAssertFalse(rendered.contains("aB3aB3"))
        XCTAssertTrue(rendered.contains(NetworkLog.redacted))
    }

    func testFormBodyIsRedacted() throws {
        let form = AccountAPI.formBody([("action", "send"), ("csrf", "secret123"), ("pin", "1234")])
        let rendered = try XCTUnwrap(NetworkLog.body(form, contentType: "application/x-www-form-urlencoded"))
        XCTAssertTrue(rendered.contains("\"send\""))
        XCTAssertFalse(rendered.contains("secret123"))
        XCTAssertFalse(rendered.contains("1234"))
    }

    func testJSONInsideAFormFieldIsRedacted() throws {
        let secret = "q83vEjRWeJCrze8SNFZ4kKvN7xI0VniQq83vEjRWeJA"
        let form = AccountAPI.formBody([("action", "seal_history"), ("items", #"[{"id":7,"key":"\#(secret)","cipher":"{}"}]"#)])
        let shown = try XCTUnwrap(NetworkLog.body(form, contentType: "application/x-www-form-urlencoded"))
        XCTAssertFalse(shown.contains(secret))
        XCTAssertTrue(shown.contains("\"id\" : 7"), shown)
    }

    func testNonJSONBodyIsNotShown() {
        let rendered = NetworkLog.body(Data("<html>hi</html>".utf8), contentType: "text/html; charset=utf-8")
        XCTAssertEqual(rendered?.hasSuffix("text/html, not shown>"), true)
    }

    @MainActor
    func testDisabledLogRecordsNothingAndDisablingClears() {
        let log = NetworkLog.shared
        let request = URLRequest(url: URL(string: "https://empanadas.io/v2/app/account")!)
        log.isEnabled = false
        log.record(request, response: nil, data: nil, error: URLError(.timedOut), started: .now)
        XCTAssertTrue(log.entries.isEmpty)
        log.isEnabled = true
        log.record(request, response: nil, data: nil, error: URLError(.timedOut), started: .now)
        XCTAssertEqual(log.entries.count, 1)
        log.isEnabled = false
        XCTAssertTrue(log.entries.isEmpty)
    }
}
