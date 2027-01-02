import XCTest
@testable import Empanadas

@MainActor
final class JeffGiftsTests: XCTestCase {
    private func gift(_ id: Int) -> JeffGift {
        JeffGift(id: id, items: [.init(kind: "peppers", amount: 500)])
    }

    func testReadsTheDashboardsGifts() throws {
        let dashboard = try JSONDecoder().decode(Dashboard.self, from: Data("""
            {"ok":true,"account":{"username":"tester"},"rewards":[
              {"id":7,"title":"","message":"Have a snack on me.","items":[
                {"kind":"peppers","amount":500,"label":"Peppers","game":null},
                {"kind":"spins","amount":2500,"label":"Spins","game":"spin"},
                {"kind":"hats","amount":1,"label":"Hat","game":null},{"kind":"spins"}]},
              {"id":8,"title":"Empty","items":[]},{"title":"no id","items":[{"kind":"peppers","amount":1}]},
              {"id":9,"title":"Sorry about the outage","items":[{"kind":"auto_spinners","amount":1,"label":"Auto Spinner","game":"spin"}]}]}
            """.utf8))
        XCTAssertEqual(dashboard.gifts.map(\.id), [7, 9], "one with nothing in it or no id is dropped alone")
        let first = dashboard.gifts[0]
        XCTAssertEqual(first.heading, "Jeff sent you a gift!")
        XCTAssertEqual(first.message, "Have a snack on me.")
        XCTAssertEqual(first.items.map(\.label), ["Peppers", "Spins", "Hat"], "a kind newer than the app goes by the site's name")
        XCTAssertEqual(first.items.map(\.isForSpin), [false, true, false])
        XCTAssertEqual(dashboard.gifts[1].heading, "Sorry about the outage")
        XCTAssertEqual(dashboard.gifts[1].items[0].label, "Auto Spinner")

        let older = try JSONDecoder().decode(Dashboard.self, from: Data(#"{"ok":true,"account":{"username":"tester"}}"#.utf8))
        XCTAssertTrue(older.gifts.isEmpty)
    }

    func testOneAtATimeAndLaterIsNotAskedAgain() async throws {
        let gifts = JeffGifts()
        let now = Date()
        gifts.offer([gift(1), gift(2)], now: now)
        XCTAssertEqual(gifts.shown?.id, 1)
        gifts.offer([gift(1), gift(2)], now: now)
        XCTAssertEqual(gifts.shown?.id, 1, "a refresh leaves the one that is up")

        gifts.close(now: now)
        XCTAssertNil(gifts.shown)
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(gifts.shown?.id, 2, "the next comes once the first is gone")

        gifts.close(now: now)
        gifts.offer([gift(1), gift(2)], now: now.addingTimeInterval(60))
        XCTAssertNil(gifts.shown)
        gifts.offer([gift(1), gift(2)], now: now.addingTimeInterval(JeffGifts.later + 1))
        XCTAssertEqual(gifts.shown?.id, 1)

        gifts.reset()
        XCTAssertNil(gifts.shown)
        gifts.offer([gift(1)], now: now)
        XCTAssertEqual(gifts.shown?.id, 1, "another account starts over")
    }

    func testClaimReplies() throws {
        func reply(_ json: String, _ status: Int) throws -> JeffGiftClaim {
            try AccountAPI.giftClaimReply(Data(json.utf8), status: status)
        }
        XCTAssertEqual(try reply(#"{"ok":true,"api":1,"reward":{"id":7},"peppers":638}"#, 200), JeffGiftClaim(outcome: .claimed, peppers: 638))
        XCTAssertEqual(try reply(#"{"ok":false,"api":1,"reason":"claimed"}"#, 409), JeffGiftClaim(outcome: .taken))
        XCTAssertEqual(try reply(#"{"ok":false,"api":1,"reason":"gone"}"#, 410), JeffGiftClaim(outcome: .gone))
        XCTAssertThrowsError(try reply(#"{"ok":false,"api":1,"reason":"csrf"}"#, 403)) { XCTAssertEqual($0 as? AccountError, .staleToken) }
        XCTAssertThrowsError(try reply(#"{"ok":false,"api":1,"reason":"no_session"}"#, 401)) { XCTAssertEqual($0 as? AccountError, .signedOut) }
        XCTAssertThrowsError(try reply("<html>", 404))
    }

    func testAClaimWhoseAnswerWasLostIsTheirs() async throws {
        LongSite.reset()
        UserDefaults.standard.set(true, forKey: Preferences.signedInKey)
        defer { UserDefaults.standard.removeObject(forKey: Preferences.signedInKey) }
        let app = AppModel(account: AccountAPI(protocolClasses: [LongSite.self]))
        let taken: (status: Int, body: String)? = (409, #"{"ok":false,"api":1,"reason":"claimed"}"#)
        LongSite.claims = [nil, taken, taken]
        app.gifts.offer([gift(1)])
        await app.gifts.claim(app: app)
        guard case .failed = app.gifts.phase else { return XCTFail("\(app.gifts.phase)") }
        await app.gifts.claim(app: app)
        XCTAssertEqual(app.gifts.phase, .claimed)

        app.gifts.reset()
        app.gifts.offer([gift(2)])
        await app.gifts.claim(app: app)
        guard case .over = app.gifts.phase else { return XCTFail("claimed on another device") }
    }

    func testJeffIsInTheApp() {
        XCTAssertGreaterThan(JeffPicture.frames(of: "JeffHat").count, 1)
        XCTAssertGreaterThan(JeffPicture.frames(of: "JeffHearts").count, 1)
    }
}
