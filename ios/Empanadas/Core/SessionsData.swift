import Foundation

struct AccountSessions: Decodable, Equatable, Sendable {
    var sessions: [AccountSession] = []
    var trustedBrowsers = 0
    var activity: [AccountActivity] = []
    var csrf = ""
    var signedOut: Int?
    var forgotBrowsers: Int?

    enum CodingKeys: String, CodingKey {
        case sessions, activity, csrf
        case trustedBrowsers = "trusted_browsers"
        case signedOut = "signed_out"
        case forgotBrowsers = "forgot_browsers"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessions = c.lenient(.sessions, [Lenient<AccountSession>]()).compactMap(\.value)
        trustedBrowsers = c.lenient(.trustedBrowsers, 0)
        activity = c.lenient(.activity, [Lenient<AccountActivity>]()).compactMap(\.value)
        csrf = c.lenient(.csrf, "")
        signedOut = try? c.decodeIfPresent(Int.self, forKey: .signedOut)
        forgotBrowsers = try? c.decodeIfPresent(Int.self, forKey: .forgotBrowsers)
    }

    var current: AccountSession? { sessions.first(where: \.current) }
    var others: [AccountSession] { sessions.filter { !$0.current } }
    var hasOtherApps: Bool { others.contains(where: \.app) }
    var nothingToSignOut: Bool { others.isEmpty && trustedBrowsers == 0 }
}

struct AccountSession: Decodable, Equatable, Identifiable, Sendable {
    var id: Int
    var name: String
    var kind: String
    var app: Bool
    var ip: String
    var secondsAgo: Int?
    var current: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, kind, app, ip, current
        case secondsAgo = "seconds_ago"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = c.lenient(.name, String(localized: "Unknown Device"))
        kind = c.lenient(.kind, "")
        app = c.lenient(.app, false)
        ip = c.lenient(.ip, "")
        secondsAgo = try? c.decodeIfPresent(Int.self, forKey: .secondsAgo)
        current = c.lenient(.current, false)
    }

    var systemImage: String {
        switch kind {
        case "ios": return name.hasSuffix("iPad") ? "ipad" : "iphone"
        case "desktop": return "desktopcomputer"
        case "phone": return "iphone"
        case "tablet": return "ipad.landscape"
        default: return "laptopcomputer"
        }
    }
}

struct AccountActivity: Decodable, Equatable, Identifiable, Sendable {
    var id: Int
    var action: String
    var secondsAgo: Int?

    enum CodingKeys: String, CodingKey {
        case id, action
        case secondsAgo = "seconds_ago"
    }
}

enum SessionTime {
    static func ago(_ seconds: Int?, now: Date = Date()) -> String {
        guard let seconds else { return "" }
        if seconds < 60 { return String(localized: "Just now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: now.addingTimeInterval(-Double(seconds)), relativeTo: now)
    }
}
