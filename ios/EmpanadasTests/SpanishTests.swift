import XCTest
@testable import Empanadas

/// Spanish keeps up with the English.
final class SpanishTests: XCTestCase {
    /// A string added without its Spanish would be English in the middle of it.
    func testEveryStringHasItsSpanish() throws {
        let ios = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for name in ["Empanadas/Resources/Localizable", "Empanadas/Resources/InfoPlist", "EmpanadasWidget/Localizable", "EmpanadasNotifications/Localizable"] {
            // Not there when run on a real device.
            guard let data = try? Data(contentsOf: ios.appending(path: name + ".xcstrings")) else { throw XCTSkip("no \(name).xcstrings") }
            let catalog = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let strings = try XCTUnwrap(catalog["strings"] as? [String: [String: Any]])
            for (key, entry) in strings where entry["shouldTranslate"] as? Bool != false && entry["extractionState"] as? String != "stale" {
                let languages = entry["localizations"] as? [String: [String: Any]] ?? [:]
                guard let spanish = languages["es"], !texts(spanish).isEmpty else {
                    XCTFail("\(name) has no Spanish for \"\(key)\"")
                    continue
                }
                let english = languages["en"] ?? ["stringUnit": ["value": key]]
                XCTAssertEqual(arguments(spanish), arguments(english), "\(name): \"\(key)\"")
            }
        }
    }

    /// In every plural form.
    private func texts(_ language: [String: Any]) -> [String] {
        let plural = (language["variations"] as? [String: Any])?["plural"] as? [String: [String: Any]] ?? [:]
        return ([language] + plural.values).compactMap { ($0["stringUnit"] as? [String: Any])?["value"] as? String }
    }

    /// What it's given, by place: "1@", "2lld".
    private func arguments(_ language: [String: Any]) -> Set<String> {
        var taken: Set<String> = []
        for text in texts(language) {
            for (index, match) in text.matches(of: #/%(?:(\d+)\$)?(lld|@)/#).enumerated() {
                taken.insert("\(match.1.map(String.init) ?? String(index + 1))\(match.2)")
            }
        }
        for one in (language["substitutions"] as? [String: [String: Any]] ?? [:]).values {
            taken.insert("\(one["argNum"] as? Int ?? 1)\(one["formatSpecifier"] as? String ?? "")")
        }
        return taken
    }

    func testTheBuiltAppAndItsExtensionsHaveIt() throws {
        let spanish = try XCTUnwrap(Bundle.main.path(forResource: "es", ofType: "lproj").flatMap(Bundle.init(path:)))
        func string(_ key: String, _ given: any CVarArg...) -> String {
            String(format: spanish.localizedString(forKey: key, value: nil, table: nil), locale: Locale(identifier: "es"), arguments: given)
        }
        XCTAssertEqual(string("Leaderboards"), "Clasificación")
        XCTAssertEqual(string("%lld-Day Streak", 1), "Racha de 1 día")
        XCTAssertEqual(string("%lld-Day Streak", 4), "Racha de 4 días")
        XCTAssertEqual(string("Claim today's %@ peppers to keep your %lld\u{2011}day streak alive.", "20", 1), "Reclama los 20 chiles de hoy para mantener tu racha de 1 día.")
        XCTAssertEqual(string("%@ has %lld new devices. New messages are encrypted for them too.", "Ana", 2),
                       "Ana tiene 2 dispositivos nuevos. Los mensajes nuevos también se cifran para ellos.")
        XCTAssertEqual(string("Fierce and ready to win. Leos are fun."), "Feroces y listos para ganar. Los Leo son divertidos.")
        for name in ["EmpanadasWidget", "EmpanadasNotifications"] {
            let url = try XCTUnwrap(Bundle.main.builtInPlugInsURL?.appending(path: name + ".appex"))
            XCTAssertEqual(Bundle(url: url)?.localizations.contains("es"), true, name)
        }
    }

    func testWhenIsWordedForWhereItStands() {
        let spanish = Locale(identifier: "es_MX")
        XCTAssertEqual(PresenceWords.of("3 days ago", state: "offline", locale: spanish), "Hace 3 días")
        XCTAssertEqual(PresenceWords.ago("2 Hours Ago", locale: spanish), "hace 2 horas", "within a sentence, as a post's is")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let friend = FriendsSnapshot.Friend(id: "a", name: "ana", state: "online", label: "Online")
        XCTAssertEqual(friend.seen(at: now.addingTimeInterval(45 * 60), asOf: now, locale: spanish), "Hace 45 minutos")
    }

    func testTheSitesNamesAreLookedUp() {
        XCTAssertEqual(SiteNames.localized("Seasoned Empanada"), "Seasoned Empanada")
        XCTAssertEqual(SiteNames.localized("Ascentions"), "Ascensions")
        XCTAssertEqual(SiteNames.localized("Something New"), "Something New")
        XCTAssertEqual(SiteNames.localized(""), "")
    }
}
