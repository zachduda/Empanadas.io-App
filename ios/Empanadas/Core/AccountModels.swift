import CryptoKit
import Foundation
import UIKit
import WebKit

/// The defaults are the site's own (accountSettingFields()), for one it doesn't send.
struct AccountSettings: Decodable, Equatable {
    var publicaccount: Int
    var starsign: Int
    var allownf: Int
    var analytics: Int
    var theme: Int
    var promoemails: Int
    var otheremails: Int
    var recapemails: Int
    var newsignins: Int

    enum CodingKeys: String, CodingKey {
        case publicaccount, starsign, allownf, analytics, theme, promoemails, otheremails, recapemails, newsignins
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        publicaccount = c.lenient(.publicaccount, 1)
        starsign = c.lenient(.starsign, 1)
        allownf = c.lenient(.allownf, 1)
        analytics = c.lenient(.analytics, 1)
        theme = c.lenient(.theme, 0)
        promoemails = c.lenient(.promoemails, 1)
        otheremails = c.lenient(.otheremails, 1)
        recapemails = c.lenient(.recapemails, 1)
        newsignins = c.lenient(.newsignins, 1)
    }
}

struct AccountProfile: Decodable, Equatable {
    var id: Int
    var username: String
    var email: String
    var emailVerified: Bool
    var pendingEmail: String?
    /// Usually a path.
    var pfp: String?
    var pfpSmall: String?
    var hasCustomPfp: Bool
    var createdAt: String?
    var birthday: String?
    var starSign: String?
    /// Lowercased: "apple", "google", "github", "discord".
    var connections: [String]
    var twoFactor: Bool
    var passkeys: Int

    enum CodingKeys: String, CodingKey {
        case id, username, email, pfp, birthday, connections, passkeys
        case emailVerified = "email_verified"
        case pendingEmail = "pending_email"
        case pfpSmall = "pfp_small"
        case hasCustomPfp = "has_custom_pfp"
        case createdAt = "created_at"
        case starSign = "star_sign"
        case twoFactor = "two_factor"
    }

    // Lenient: a field the site adds or drops later must not cost the whole Settings screen; only the name is required.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        username = try c.decode(String.self, forKey: .username)
        id = (try? c.decodeIfPresent(Int.self, forKey: .id)) ?? 0
        email = (try? c.decodeIfPresent(String.self, forKey: .email)) ?? ""
        emailVerified = (try? c.decodeIfPresent(Bool.self, forKey: .emailVerified)) ?? false
        pendingEmail = try? c.decodeIfPresent(String.self, forKey: .pendingEmail)
        pfp = try? c.decodeIfPresent(String.self, forKey: .pfp)
        pfpSmall = try? c.decodeIfPresent(String.self, forKey: .pfpSmall)
        hasCustomPfp = (try? c.decodeIfPresent(Bool.self, forKey: .hasCustomPfp)) ?? (pfp != nil)
        createdAt = try? c.decodeIfPresent(String.self, forKey: .createdAt)
        birthday = try? c.decodeIfPresent(String.self, forKey: .birthday)
        starSign = try? c.decodeIfPresent(String.self, forKey: .starSign)
        connections = (try? c.decodeIfPresent([String].self, forKey: .connections)) ?? []
        twoFactor = (try? c.decodeIfPresent(Bool.self, forKey: .twoFactor)) ?? false
        passkeys = (try? c.decodeIfPresent(Int.self, forKey: .passkeys)) ?? 0
    }

    init(username: String, email: String, pfp: String?) {
        id = 0
        self.username = username
        self.email = email
        emailVerified = false
        pendingEmail = nil
        self.pfp = pfp
        pfpSmall = pfp
        hasCustomPfp = pfp != nil
        createdAt = nil
        birthday = nil
        starSign = nil
        connections = []
        twoFactor = false
        passkeys = 0
    }
}

/// GET /v2/app/account.php. Also reads the older /v2/getdata.php?type=app_settings answer (username, email and pfp at the top level) for a site with neither /v2/app/ nor /v2/ios/.
struct AccountSnapshot: Decodable {
    var account: AccountProfile
    let hasBirthday: Bool
    var settings: AccountSettings
    var csrf: String

    var username: String { account.username }
    var email: String { account.email }

    var pictureURL: URL? {
        account.pfp.flatMap { URL(string: $0, relativeTo: SiteURLs.site)?.absoluteURL }
    }

    enum CodingKeys: String, CodingKey {
        case account, settings, csrf
        case username, email, pfp
        case hasBirthday = "has_birthday"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if c.contains(.account) {
            account = try c.decode(AccountProfile.self, forKey: .account)
        } else {
            account = AccountProfile(
                username: try c.decode(String.self, forKey: .username),
                email: (try? c.decodeIfPresent(String.self, forKey: .email)) ?? "",
                pfp: try? c.decodeIfPresent(String.self, forKey: .pfp)
            )
        }
        hasBirthday = (try? c.decodeIfPresent(Bool.self, forKey: .hasBirthday)) ?? false
        settings = try c.decode(AccountSettings.self, forKey: .settings)
        csrf = try c.decode(String.self, forKey: .csrf)
    }
}

enum AccountError: LocalizedError, Equatable {
    case signedOut
    case needsCaptcha
    /// The sign-in is too old for this change: the site's confirm page renews it.
    case needsConfirmation
    case rateLimited
    case staleToken
    /// The detail (site's reason or HTTP status) is shown so a report says what went wrong.
    case unavailable(String)
    case server(String)
    case network

    /// The site can't be reached or is in trouble of its own, so what shows may be out of date.
    static func isOutage(_ error: Error) -> Bool {
        switch error as? AccountError {
        case .network?, .server?: true
        default: ((error as? MessageRefusal)?.status ?? 0) >= 500
        }
    }

    var errorDescription: String? {
        switch self {
        case .signedOut: String(localized: "You've been signed out.")
        case .needsCaptcha: String(localized: "Please complete a quick check first.")
        case .needsConfirmation: String(localized: "Confirm it's you first, then try again.")
        case .rateLimited: String(localized: "That's a lot at once. Try again in a minute.")
        case .staleToken: String(localized: "Your session needs refreshing. Try again.")
        case .unavailable(let detail): detail.isEmpty
            ? String(localized: "Something went wrong on our end. Try again!")
            : String(localized: "Something went wrong on our end (\(detail)). Try again!")
        case .server(let reason): reason.isEmpty ? String(localized: "Something went wrong on our end. Try again!") : reason
        case .network: String(localized: "Couldn't reach Empanadas.io. Check your connection.")
        }
    }
}

struct SignInError: LocalizedError, Equatable {
    /// "expired" (code used, too old or not for this request), "deactivated" (account deleted meanwhile), or the HTTP status of a non-JSON answer.
    let reason: String

    var errorDescription: String? {
        switch reason {
        case "expired": String(localized: "That sign-in took too long or was already used. Try again.")
        case "deactivated": String(localized: "That account was deleted. Contact us if you'd like it back.")
        case "unavailable": String(localized: "Accounts are switched off right now. Try again later.")
        case "rate_limited": String(localized: "That's a lot of tries. Wait a minute and try again.")
        case "attestation_required": String(localized: "We couldn't confirm this is the Empanadas app on a real device. Try again!")
        default: String(localized: "Something went wrong on our end (\(reason)). Try again!")
        }
    }
}
