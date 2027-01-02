import CryptoKit
import Foundation
import UIKit
import WebKit

extension AccountAPI {
    /// 32 hex digits, no dashes.
    nonisolated static func uuidField(_ playerID: String) throws -> String {
        guard let raw = PlayerID.raw(playerID) else { throw AccountError.server(String(localized: "That player couldn't be found.")) }
        return raw
    }

    /// `asked`: OfflineStore.generation when it was asked for. One that comes after a sign-out is the old session's.
    func remember(_ csrf: String, asked generation: Int) {
        if !csrf.isEmpty, generation == OfflineStore.generation { token = csrf }
    }

    func forgetSession() async {
        token = nil
        keptForm = nil
        cookieJar = nil
        cookieEpoch += 1
        sessionEpoch += 1
        forgetMessages()
        for cookie in await cookieStore.allCookies() where Self.isAccountCookie(cookie) {
            await cookieStore.deleteCookie(cookie)
        }
    }

    nonisolated static func isAccountCookie(_ cookie: HTTPCookie) -> Bool {
        let name = cookie.name.lowercased()
        if name.hasPrefix("__cf") || name.hasPrefix("cf_") { return false }
        var domain = cookie.domain.lowercased()
        if domain.hasPrefix(".") { domain.removeFirst() }
        return domain == SiteURLs.appHost || domain.hasSuffix("." + SiteURLs.appHost)
    }

    func forgetToken() {
        token = nil
        keptForm = nil
    }

    func withToken<T: Sendable>(_ body: (String) async throws -> T) async throws -> T {
        let csrf: String
        if let token, !token.isEmpty {
            csrf = token
        } else {
            csrf = try await snapshot().csrf
        }
        do {
            return try await body(csrf)
        } catch AccountError.staleToken {
            token = nil
            let fresh = try await snapshot().csrf
            return try await body(fresh)
        }
    }

    func nativeGet<T: Decodable>(_ url: URL, as type: T.Type, keep key: OfflineStore.Key) async throws -> T {
        let generation = OfflineStore.generation
        let (data, response) = try await sendNative(URLRequest(url: url))
        let body = try Self.nativeBody(data, reply: Self.nativeReply(data), status: response.statusCode)
        let value = try Self.decode(T.self, body)
        OfflineStore.save(body, as: key, generation: generation)
        return value
    }

    nonisolated static func nativeBody(_ data: Data, reply: (ok: Bool, reason: String?)?, status: Int) throws -> Data {
        guard let reply else {
            if status == 429 { throw AccountError.rateLimited }
            if (500...599).contains(status) { throw AccountError.server(serverErrorMessage(status)) }
            throw AccountError.unavailable("HTTP \(status)")
        }
        if reply.ok { return data }
        switch reply.reason {
        case "no_session": throw AccountError.signedOut
        case "rate_limited": throw AccountError.rateLimited
        default: throw AccountError.unavailable(reply.reason ?? "HTTP \(status)")
        }
    }

    nonisolated static func serverErrorMessage(_ status: Int) -> String {
        String(localized: "Empanadas.io is having trouble right now (error \(String(status))). Try again in a bit.")
    }

    /// A long conversation is a large reply: decoded off the main thread.
    nonisolated static func decodeOffMain<T: Decodable & Sendable>(_ type: T.Type, _ data: Data) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try decode(T.self, data) }.value
    }

    nonisolated static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw AccountError.unavailable("unexpected reply")
        }
    }

    /// A token belongs to the session it was issued in; a blank one makes SettingsModel fetch a fresh one before changing anything.
    nonisolated static func withoutToken(_ data: Data) -> Data {
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return data }
        if object["csrf"] != nil { object["csrf"] = "" }
        return (try? JSONSerialization.data(withJSONObject: object)) ?? data
    }

    /// Nil when the body isn't that (an HTML error page, a proxy's answer).
    nonisolated static func nativeReply(_ data: Data) -> (ok: Bool, reason: String?)? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let ok = object["ok"] as? Bool else { return nil }
        return (ok, object["reason"] as? String)
    }

    // MARK: - Plumbing

    func getDataURL(_ type: String) -> URL {
        var components = URLComponents(url: SiteURLs.page("/v2/getdata.php"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "type", value: type)]
        return components.url!
    }

    func sendNative(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, let oldURL = SiteURLs.oldNativeAPI(url) else {
            return try await send(request)
        }
        var old = request
        old.url = oldURL
        if let until = oldAPIUntil, Date() < until {
            return try await send(old)
        }
        let (data, response) = try await send(request)
        guard response.statusCode == 404, Self.nativeReply(data) == nil else { return (data, response) }
        let (oldData, oldResponse) = try await send(old)
        if oldResponse.statusCode != 404 || Self.nativeReply(oldData) != nil {
            oldAPIUntil = Date().addingTimeInterval(Self.oldAPIRecheck)
        }
        return (oldData, oldResponse)
    }

    func send(_ request: URLRequest, retries: Int = AccountAPI.retryDelays.count) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw AccountError.network }
        var request = request
        let epoch = sessionEpoch
        let cookies = await siteCookies().filter { Self.cookie($0, appliesTo: url) }
        for (name, value) in HTTPCookie.requestHeaderFields(with: cookies) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue(await WebEnvironment.userAgent(), forHTTPHeaderField: "User-Agent")

        let (data, response) = try await transfer(request, retries: retries)
        guard let http = response as? HTTPURLResponse else { throw AccountError.network }
        reached?()

        // Not one from before a sign-out: its cookies would put the old session back.
        if epoch == sessionEpoch, let fields = http.allHeaderFields as? [String: String], let responseURL = http.url {
            // Only what changes: most replies send back the cookies they were sent.
            let jar = cookieJar?.cookies ?? []
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: responseURL)
            where !jar.contains(where: { Self.sameCookie($0, cookie) }) {
                // At once, not when WebKit says so: the next request (the first after a sign-in) must send it.
                cookieJar = nil
                cookieEpoch += 1
                await cookieStore.setCookie(cookie)
            }
        }
        return (data, http)
    }

    private func siteCookies() async -> [HTTPCookie] {
        guard sendsCookies else { return [] }
        if let jar = cookieJar, jar.at.isFresh(for: 60) { return jar.cookies }
        let epoch = cookieEpoch
        // WebKit's process may not answer at once in a launch for a notification's button, and the system gives that only so long: the last copy rather than nothing at all.
        guard let fetched = await Self.cookies(from: cookieStore, timeout: .seconds(4)) else {
            return cookieJar?.cookies ?? []
        }
        if epoch == cookieEpoch { cookieJar = (fetched, Date()) }
        return fetched
    }

    /// Nil if the store didn't answer in time.
    static func cookies(from store: WKHTTPCookieStore, timeout: Duration) async -> [HTTPCookie]? {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            Task { @MainActor in once.resume(await store.allCookies()) }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                once.resume(nil)
            }
        }
    }

    /// The same cookie with the same value and expiry: setting it again would change nothing.
    nonisolated static func sameCookie(_ a: HTTPCookie, _ b: HTTPCookie) -> Bool {
        a.name == b.name && a.domain.lowercased() == b.domain.lowercased() && a.path == b.path
            && a.value == b.value && a.expiresDate == b.expiresDate && a.isSecure == b.isSecure && a.isHTTPOnly == b.isHTTPOnly
    }

    /// Up to two silent retries of a read that failed or got a gateway error, so a passing blip (a VPN reconnecting, a stale pooled connection after a while away) isn't shown as a failed refresh; any failure to get an answer is AccountError.network.
    /// A cancelled task (a screen gone, the app sent to the back) throws CancellationError rather than AccountError.network, so callers don't show it as a failure.
    func transfer(_ request: URLRequest, retries: Int = AccountAPI.retryDelays.count) async throws -> (Data, URLResponse) {
        var attempt = 0
        let session = (request.httpBody?.count ?? 0) > 256 * 1024 ? patientSession : session
        while true {
            let canRetry = attempt < min(retries, Self.retryDelays.count)
            let started = ContinuousClock.now
            do {
                let result = try await session.data(for: request)
                NetworkLog.shared.record(request, response: result.1, data: result.0, error: nil, started: started)
                guard canRetry, !Task.isCancelled, Self.isWorthRetrying(result.1, request) else { return result }
            } catch let error where canRetry && Self.isWorthRetrying(error, request) && !Task.isCancelled {
                NetworkLog.shared.record(request, response: nil, data: nil, error: error, started: started)
            } catch {
                NetworkLog.shared.record(request, response: nil, data: nil, error: error, started: started)
                throw Self.failure(error)
            }
            try? await Task.sleep(for: Self.retryDelays[attempt])
            try Task.checkCancellation()
            attempt += 1
        }
    }

    nonisolated static let retryDelays: [Duration] = [.seconds(1), .seconds(2.5)]

    nonisolated static func failure(_ error: Error) -> Error {
        if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
            return CancellationError()
        }
        return AccountError.network
    }

    /// On a request that changes nothing (a change may have reached the site before the connection dropped).
    nonisolated static func isWorthRetrying(_ error: Error, _ request: URLRequest) -> Bool {
        guard isRead(request), let error = error as? URLError else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .timedOut,
                .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed].contains(error.code)
    }

    /// A gateway or server error page on a read, often a proxy or VPN hop rather than the site itself.
    nonisolated static func isWorthRetrying(_ response: URLResponse, _ request: URLRequest) -> Bool {
        guard isRead(request), let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        return [500, 502, 503, 504].contains(status) || (520...526).contains(status)
    }

    nonisolated private static func isRead(_ request: URLRequest) -> Bool {
        (request.httpMethod ?? "GET") == "GET"
    }

    nonisolated static func redirected(_ request: URLRequest) -> URLRequest {
        guard let url = request.url, !SiteURLs.isAppURL(url) else { return request }
        var request = request
        request.setValue(nil, forHTTPHeaderField: "Cookie")
        return request
    }

    nonisolated static func cookie(_ cookie: HTTPCookie, appliesTo url: URL) -> Bool {
        guard let host = url.host(percentEncoded: false)?.lowercased() else { return false }
        if let expires = cookie.expiresDate, expires < Date() { return false }
        if cookie.isSecure && url.scheme?.lowercased() != "https" { return false }

        var domain = cookie.domain.lowercased()
        let hostOnly = !domain.hasPrefix(".")
        if !hostOnly { domain.removeFirst() }
        let domainMatches = hostOnly ? host == domain : (host == domain || host.hasSuffix("." + domain))

        let path = url.path(percentEncoded: true).isEmpty ? "/" : url.path(percentEncoded: true)
        let folder = cookie.path.hasSuffix("/") ? cookie.path : cookie.path + "/"
        return domainMatches && (path == cookie.path || path.hasPrefix(folder))
    }

    nonisolated static func formBody(_ fields: [(String, String)]) -> Data {
        // ASCII only: CharacterSet.alphanumerics would let "é" through unencoded.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return fields
            .map { name, value in
                let name = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
                let value = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
                return name + "=" + value
            }
            .joined(separator: "&")
            .data(using: .utf8)!
    }

    func plainText(_ data: Data) -> String {
        String(decoding: data.prefix(64), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func intValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }

    /// The site's reasons are written for SweetAlert and may carry <br> and <b>.
    nonisolated static func stripTags(_ html: String) -> String {
        html.replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
private final class ResumeOnce<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: Value) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
