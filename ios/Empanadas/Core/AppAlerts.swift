import Foundation

/// An admin's banner for the top of Home, Games or Settings (the site's /v2/admin/alerts), sent with the dashboard, so it is kept for offline with it. Shown as text.
struct AppAlert: Decodable, Equatable, Identifiable, Sendable {
    /// Least to most important.
    enum Style: String, Sendable {
        case info, success, warning, critical
    }

    enum Screen: String, Sendable {
        case home, games, settings
    }

    struct Link: Equatable, Sendable {
        let url: URL
        let label: String
    }

    var id: Int
    /// What a dismissal is kept by. The site changes it when the admin wants an edited alert seen again.
    var key: String
    var title = ""
    var message: String
    var style = Style.info
    var screens: Set<Screen> = [.home, .games, .settings]
    var dismissible = true
    var link: Link?
    /// So a kept copy shown offline comes down on time.
    var ends: Date?

    enum CodingKeys: String, CodingKey { case id, key, title, message, style, screens, dismissible, link, ends }

    private struct RawLink: Decodable {
        let url: String?
        let label: String?
    }

    init(id: Int, title: String = "", message: String, style: Style = .info,
         screens: Set<Screen> = [.home, .games, .settings], dismissible: Bool = true, link: Link? = nil, ends: Date? = nil) {
        self.id = id
        key = String(id)
        self.title = title
        self.message = message
        self.style = style
        self.screens = screens
        self.dismissible = dismissible
        self.link = link
        self.ends = ends
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        message = try c.decode(String.self, forKey: .message)
        key = c.lenient(.key, String(id))
        title = c.lenient(.title, "")
        style = Style(rawValue: c.lenient(.style, "")) ?? .info
        screens = Set(c.lenient(.screens, [String]()).compactMap(Screen.init(rawValue:)))
        dismissible = c.lenient(.dismissible, true)
        if let raw = try? c.decodeIfPresent(RawLink.self, forKey: .link) {
            link = Self.link(raw.url, label: raw.label)
        }
        if let seconds = try? c.decodeIfPresent(Double.self, forKey: .ends) {
            ends = Date(timeIntervalSince1970: seconds)
        }
    }

    /// https only, as the site allows.
    static func link(_ string: String?, label: String?) -> Link? {
        guard let string, let url = URL(string: string), url.scheme?.lowercased() == "https",
              let host = url.host(), !host.isEmpty, url.user == nil else { return nil }
        let label = (label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Link(url: url, label: label.isEmpty ? "Learn More" : label)
    }

    func isShowing(now: Date = Date()) -> Bool {
        guard let ends else { return true }
        return ends > now
    }
}

/// The alerts the player dismissed on this device, by key. Not per account: an alert is for everyone.
@MainActor
@Observable
final class AlertCenter {
    private(set) var dismissed: Set<String>
    @ObservationIgnored private let defaults: UserDefaults

    /// The tests give it their own `defaults`.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        dismissed = Set(defaults.stringArray(forKey: Preferences.alertsDismissedKey) ?? [])
    }

    /// In the order the site sent them: the most important first.
    func showing(on screen: AppAlert.Screen, from alerts: [AppAlert], now: Date = Date()) -> [AppAlert] {
        alerts.filter { alert in
            alert.screens.contains(screen) && alert.isShowing(now: now) && !(alert.dismissible && dismissed.contains(alert.key))
        }
    }

    /// `current`: every alert the site sends now. Only those are remembered, so the list doesn't grow.
    func dismiss(_ alert: AppAlert, current: [AppAlert]) {
        guard alert.dismissible else { return }
        let sent = Set(current.map(\.key))
        dismissed = dismissed.filter { sent.contains($0) }.union([alert.key])
        defaults.set(Array(dismissed), forKey: Preferences.alertsDismissedKey)
    }
}
