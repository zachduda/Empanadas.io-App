import Foundation

/// Off by default, kept in memory only, and cleared when turned off or on sign-out. Headers are never kept; bodies are redacted before they are stored.
@MainActor
@Observable
final class NetworkLog {
    static let shared = NetworkLog()

    struct Entry: Identifiable, Sendable {
        let id = UUID()
        let date: Date
        let method: String
        let endpoint: String
        let status: Int?
        let duration: Duration
        let requestBody: String?
        let responseBody: String?
        let responseBytes: Int
        let error: String?

        var succeeded: Bool { status.map { (200..<400).contains($0) } ?? false }
    }

    nonisolated static let limit = 150
    nonisolated static let bodyLimit = 128 * 1024
    nonisolated static let stringLimit = 300
    nonisolated static let redacted = "[redacted]"

    private(set) var entries: [Entry] = []

    var isEnabled = false {
        didSet { if !isEnabled { entries = [] } }
    }

    func clear() { entries = [] }

    private var latencies: [Double] = []
    private(set) var latencyCount = 0

    /// Milliseconds, averaged over the last 50 answered requests to the site this session.
    var averagePing: Int? {
        latencies.isEmpty ? nil : Int((latencies.reduce(0, +) / Double(latencies.count)).rounded())
    }

    private func recordLatency(_ url: URL, _ http: HTTPURLResponse?, _ duration: Duration) {
        guard http != nil, let host = url.host(percentEncoded: false)?.lowercased(),
              host == SiteURLs.appHost || host.hasSuffix("." + SiteURLs.appHost) else { return }
        let parts = duration.components
        latencies.append(Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15)
        if latencies.count > 50 { latencies.removeFirst() }
        latencyCount = latencies.count
    }

    func record(_ request: URLRequest, response: URLResponse?, data: Data?, error: Error?, started: ContinuousClock.Instant) {
        guard let url = request.url else { return }
        let http = response as? HTTPURLResponse
        let duration = ContinuousClock.now - started
        recordLatency(url, http, duration)
        guard isEnabled else { return }
        let entry = Entry(
            date: Date(),
            method: request.httpMethod ?? "GET",
            endpoint: Self.endpoint(url),
            status: http?.statusCode,
            duration: duration,
            requestBody: Self.body(request.httpBody, contentType: request.value(forHTTPHeaderField: "Content-Type")),
            responseBody: Self.body(data, contentType: http?.value(forHTTPHeaderField: "Content-Type")),
            responseBytes: data?.count ?? 0,
            error: error.map { Self.describe($0) }
        )
        entries.insert(entry, at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
    }

    // MARK: - Redaction

    /// The site's own host is left out, identifiers in the path are masked, ".php" is dropped and query values are hidden.
    nonisolated static func endpoint(_ url: URL) -> String {
        let host = url.host(percentEncoded: false)?.lowercased() ?? ""
        let segments = url.path(percentEncoded: false)
            .split(separator: "/")
            .map { segment -> String in
                let part = String(segment)
                if isIdentifier(part) { return ":id" }
                return part.hasSuffix(".php") ? String(part.dropLast(4)) : part
            }
        var result = "/" + segments.joined(separator: "/")
        if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, !items.isEmpty {
            result += "?" + items.map { "\($0.name)=…" }.joined(separator: "&")
        }
        let own = host == SiteURLs.appHost || host.hasSuffix("." + SiteURLs.appHost)
        return own ? result : host + result
    }

    nonisolated static func isIdentifier(_ segment: String) -> Bool {
        if !segment.isEmpty, segment.allSatisfy(\.isNumber) { return true }
        if UUID(uuidString: segment) != nil { return true }
        return segment.count >= 16 && !segment.contains(".") && looksLikeSecret(segment, minimum: 16)
    }

    nonisolated static func body(_ data: Data?, contentType: String?) -> String? {
        guard let data, !data.isEmpty else { return nil }
        let type = contentType?.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard data.count <= bodyLimit else {
            return "<\(Int64(data.count).formatted(.byteCount(style: .file))), not shown>"
        }
        if let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            return render(redact(json))
        }
        if type == "application/x-www-form-urlencoded", let text = String(data: data, encoding: .utf8) {
            var fields: [String: Any] = [:]
            for item in URLComponents(string: "?" + text)?.queryItems ?? [] {
                fields[item.name] = item.value ?? ""
            }
            return render(redact(fields))
        }
        return "<\(Int64(data.count).formatted(.byteCount(style: .file))) \(type ?? "unknown"), not shown>"
    }

    nonisolated static func redact(_ value: Any, key: String? = nil) -> Any {
        if let key, isSensitive(key) { return redacted }
        switch value {
        case let dictionary as [String: Any]:
            return dictionary.reduce(into: [String: Any]()) { $0[$1.key] = redact($1.value, key: $1.key) }
        case let array as [Any]:
            return array.map { redact($0, key: key) }
        case let string as String:
            // JSON as text, as a form carries it.
            if let first = string.first, "[{".contains(first), let inside = try? JSONSerialization.jsonObject(with: Data(string.utf8)) { return redact(inside, key: key) }
            if looksLikeSecret(string, minimum: 32) { return "[redacted \(string.count) chars]" }
            return string.count > stringLimit ? String(string.prefix(stringLimit)) + "… (\(string.count) chars)" : string
        default:
            return value
        }
    }

    nonisolated private static let sensitiveSubstrings = [
        "token", "csrf", "password", "passwd", "secret", "cookie", "cipher", "sealed", "signature",
        "franking", "passkey", "credential", "authorization", "plaintext", "recovery", "private",
    ]

    nonisolated private static let sensitiveWords: Set<String> = [
        "key", "keys", "pin", "prf", "otp", "totp", "iv", "salt", "mac", "nonce", "sig", "auth", "session",
        "email", "phone", "ip", "challenge", "assertion", "attestation", "hash", "text", "body", "words",
        "content", "seal", "jwt", "sid", "device", "preview", "note", "bio", "query", "terms", "m", "photo",
    ]

    /// Matched on the whole key and on each of its words (snake_case, kebab-case or camelCase).
    nonisolated static func isSensitive(_ key: String) -> Bool {
        let lower = key.lowercased()
        if sensitiveSubstrings.contains(where: lower.contains) { return true }
        return words(in: key).contains(where: sensitiveWords.contains)
    }

    nonisolated static func words(in key: String) -> [String] {
        var words: [String] = []
        var current = ""
        for character in key {
            if !character.isLetter && !character.isNumber {
                if !current.isEmpty { words.append(current) }
                current = ""
            } else if character.isUppercase, let last = current.last, last.isLowercase {
                words.append(current)
                current = String(character)
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { words.append(current) }
        return words.map { $0.lowercased() }
    }

    nonisolated private static let secretCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789+/=-_")

    /// A long unbroken run of base64, base64url or hex, whatever key it came under.
    nonisolated static func looksLikeSecret(_ string: String, minimum: Int) -> Bool {
        guard string.count >= minimum else { return false }
        guard string.unicodeScalars.allSatisfy(secretCharacters.contains) else { return false }
        return string.contains(where: \.isNumber) && string.contains(where: \.isLetter)
    }

    nonisolated private static func render(_ value: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(value) else { return value as? String ?? "\(value)" }
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    nonisolated private static func describe(_ error: Error) -> String {
        if error is CancellationError { return "Cancelled" }
        if let url = error as? URLError { return "URLError \(url.code.rawValue)" }
        return String(describing: type(of: error))
    }
}
