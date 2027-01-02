import CryptoKit
import Foundation
import UIKit
import WebKit

extension AccountAPI {
    // MARK: - Tower Versus

    /// A challenge from a friend, from its notification. Tower does the rest.
    func answerChallenge(_ matchID: String, accept: Bool) async throws {
        guard GameQuery.isMatchID(matchID) else { throw AccountError.unavailable("not_found") }
        try await withToken { csrf in
            var request = URLRequest(url: SiteURLs.appVersus)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody([("action", "respond"), ("id", matchID), ("accept", accept ? "1" : "0"),
                                              ("csrf", csrf)])
            let (data, response) = try await self.send(request)
            _ = try Self.versusBody(data, status: response.statusCode)
        }
    }

    nonisolated static func versusBody(_ data: Data, status: Int) throws -> Data {
        let reply = nativeReply(data)
        if reply?.ok == false, reply?.reason == "bad_csrf" { throw AccountError.staleToken }
        return try nativeBody(data, reply: reply, status: status)
    }

    // MARK: - Push notifications

    /// A token another account had here becomes this one's.
    /// timeZone: the device's IANA zone, for the site's 8PM daily reward reminder. language: what the site words notifications in.
    func registerPush(token: String, environment: String, timeZone: String = TimeZone.current.identifier,
                      language: String = PushToken.language, off: Set<PushKind> = []) async throws {
        try await withToken { csrf in
            var request = URLRequest(url: SiteURLs.appPush)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody([("action", "register"), ("token", token),
                                              ("environment", environment), ("timezone", timeZone),
                                              ("language", language), ("groups", "1"), ("csrf", csrf)]
                                             + PushKind.allCases.map { ($0.rawValue, off.contains($0) ? "0" : "1") })
            let (data, response) = try await self.sendNative(request)
            _ = try Self.messagesBody(data, status: response.statusCode)
        }
    }

    func unregisterPush(token: String) async throws {
        var request = URLRequest(url: SiteURLs.appPush)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody([("action", "unregister"), ("token", token)])
        let (data, response) = try await sendNative(request)
        _ = try Self.messagesBody(data, status: response.statusCode)
    }

    /// For the widgets to ask the site with (WidgetSite). The last this sign-in had ends.
    func widgetKey() async throws -> String {
        try await withToken { csrf in
            var request = URLRequest(url: WidgetSite.page)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody([("action", "key"), ("csrf", csrf)])
            let (data, response) = try await self.send(request)
            let object = try JSONSerialization.jsonObject(with: Self.messagesBody(data, status: response.statusCode)) as? [String: Any]
            guard let key = object?["key"] as? String, !key.isEmpty else { throw AccountError.unavailable("unexpected reply") }
            return key
        }
    }

    /// A MessageRefusal for the reasons the screens explain.
    nonisolated static func messagesBody(_ data: Data, status: Int) throws -> Data {
        let reply = nativeReply(data)
        if status == 429 && reply == nil { throw AccountError.rateLimited }
        guard let reply, !reply.ok, let reason = reply.reason else {
            return try nativeBody(data, reply: reply, status: status)
        }
        switch reason {
        case "no_session": throw AccountError.signedOut
        case "csrf": throw AccountError.staleToken
        case _ where MessageRefusal.reasons.contains(reason):
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let extra = try? JSONDecoder().decode(RefusalKeys.self, from: data)
            throw MessageRefusal(reason: reason, maxLength: intValue(object?["max_length"]) ?? MessageText.maxLength,
                                 keys: extra?.keys, e2ee: extra?.e2ee, sealed: extra?.sealed ?? false,
                                 attemptsLeft: intValue(object?["attempts_left"]), status: status,
                                 retryAfter: intValue(object?["retry_after"]), kept: object?["kept"] as? Bool ?? false,
                                 group: extra?.group, who: (extra?.who ?? []).compactMap(PlayerID.raw))
        default:
            if (500...599).contains(status) { throw AccountError.server(serverErrorMessage(status)) }
            throw AccountError.unavailable(reason)
        }
    }

    nonisolated static func unreadCount(_ data: Data) -> Int? {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return intValue(object?["unread"])
    }

    // MARK: - Sessions

    func sessions() async throws -> AccountSessions {
        let generation = OfflineStore.generation
        let (data, response) = try await sendNative(URLRequest(url: SiteURLs.appSessions))
        let sessions = try Self.decode(AccountSessions.self, Self.messagesBody(data, status: response.statusCode))
        remember(sessions.csrf, asked: generation)
        return sessions
    }

    func signOutSession(_ id: Int) async throws -> AccountSessions {
        try await sessionsPost([("action", "sign_out"), ("session", String(id))])
    }

    /// This device keeps its push token and message key; every one signed out loses theirs.
    func signOutEverywhere(includingApps apps: Bool) async throws -> AccountSessions {
        let device = await ownMessageDevice() ?? ""
        return try await sessionsPost([("action", "sign_out_all"), ("apps", apps ? "1" : "0"),
                                       ("keep_push", PushNotifications.shared.deviceToken ?? ""),
                                       ("keep_device", device)])
    }

    func ownMessageDevice() async -> String? {
        if let messageKey { return messageKey.key.device }
        guard let account = try? await accountID() else { return nil }
        return MessageKeychain.existing(for: account)?.device
    }

    private func sessionsPost(_ fields: [(String, String)]) async throws -> AccountSessions {
        let generation = OfflineStore.generation
        let sessions = try await withToken { csrf in
            var request = URLRequest(url: SiteURLs.appSessions)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody(fields + [("csrf", csrf)])
            let (data, response) = try await self.sendNative(request)
            return try Self.decode(AccountSessions.self, Self.messagesBody(data, status: response.statusCode))
        }
        remember(sessions.csrf, asked: generation)
        return sessions
    }

    // MARK: - Feedback

    func feedbackForm() async throws -> FeedbackForm {
        if let kept = keptForm, let token, !token.isEmpty, kept.at.isFresh(for: CacheAge.feedbackForm) {
            var form = kept.form
            form.csrf = token
            return form
        }
        let generation = OfflineStore.generation
        let (data, response) = try await sendNative(URLRequest(url: SiteURLs.appFeedback))
        let reply = Self.nativeReply(data)
        var form: FeedbackForm
        if response.statusCode == 404 && reply == nil {
            form = FeedbackForm.builtIn
            form.csrf = try await snapshot().csrf
        } else {
            let body = try Self.nativeBody(data, reply: reply, status: response.statusCode)
            form = try Self.decode(FeedbackForm.self, body)
            remember(form.csrf, asked: generation)
        }
        if generation == OfflineStore.generation { keptForm = (form, Date()) }
        return form
    }

    /// As the web form's feedback.js does.
    func sendFeedback(subject: Int, message: String, wantsReply: Bool) async throws {
        let message = FeedbackForm.cleaned(message)
        try await withToken { csrf in
            try await self.change("feedback", [
                ("s", String(subject)),
                ("m", message),
                ("nr", wantsReply ? "1" : "0"),
                ("sso", "0"),
            ], csrf: csrf)
        }
    }

    // MARK: - Daily reward

    /// A day already claimed (website, another device) is not an error: it pays nothing and returns the reward as it stands.
    func claimDailyReward() async throws -> DailyClaim {
        try await withToken { csrf in
            var request = URLRequest(url: SiteURLs.appDaily)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody([("csrf", csrf)])
            let (data, response) = try await self.sendNative(request)
            return try Self.dailyClaimReply(data, status: response.statusCode)
        }
    }

    nonisolated static func dailyClaimReply(_ data: Data, status: Int) throws -> DailyClaim {
        let reply = nativeReply(data)
        switch reply?.reason {
        case "csrf": throw AccountError.staleToken
        case "review": throw AccountError.server(String(localized: "This is a demo account for App Review, so rewards aren't saved."))
        case "claimed":
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let raw = object["daily"],
                  let json = try? JSONSerialization.data(withJSONObject: raw) else {
                throw AccountError.server(String(localized: "Today's reward is already yours. Come back tomorrow!"))
            }
            let daily = try decode(Dashboard.Daily.self, json)
            return DailyClaim(granted: 0, peppers: nil, daily: daily)
        default:
            let body = try nativeBody(data, reply: reply, status: status)
            return try decode(DailyClaim.self, body)
        }
    }

    // MARK: - Gifts from Jeff

    /// One already claimed (website, another device) or taken back is not an error: it gives nothing.
    func claimGift(_ id: Int) async throws -> JeffGiftClaim {
        try await withToken { csrf in
            var request = URLRequest(url: SiteURLs.appRewards)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody([("csrf", csrf), ("id", String(id))])
            let (data, response) = try await self.sendNative(request)
            return try Self.giftClaimReply(data, status: response.statusCode)
        }
    }

    nonisolated static func giftClaimReply(_ data: Data, status: Int) throws -> JeffGiftClaim {
        let reply = nativeReply(data)
        switch reply?.reason {
        case "csrf": throw AccountError.staleToken
        case "review": throw AccountError.server(String(localized: "This is a demo account for App Review, so rewards aren't saved."))
        case "claimed": return JeffGiftClaim(outcome: .taken)
        case "gone": return JeffGiftClaim(outcome: .gone)
        default:
            let body = try nativeBody(data, reply: reply, status: status)
            let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            return JeffGiftClaim(outcome: .claimed, peppers: (object?["peppers"] as? NSNumber)?.intValue)
        }
    }

    // MARK: - Updates

    /// Public, so it goes without the session's cookies (SiteURLs.updatesAPI).
    func announcement(page: Int = 0, id: String? = nil, fresh: Bool = false) async throws -> AnnouncementReply {
        var request = URLRequest(url: SiteURLs.updatesAPI(page: page, post: id, fresh: fresh))
        request.setValue(await WebEnvironment.userAgent(), forHTTPHeaderField: "User-Agent")
        let (data, response) = try await transfer(request)
        guard let http = response as? HTTPURLResponse else { throw AccountError.network }
        guard http.statusCode == 200 else { throw AccountError.unavailable("HTTP \(http.statusCode)") }
        return try Self.decode(AnnouncementReply.self, data)
    }

    // MARK: - Save points

    /// The site's own endpoint for its dashboard's "Manage game data" dialog, not one of /v2/app/: answers {"result": Bool, "reason": String?}. `before` gives the page older than that one.
    func savePoints(before: Int? = nil) async throws -> SavePointsPage {
        let (data, response) = try await send(URLRequest(url: SiteURLs.gameHistory(before: before)))
        return try Self.decode(SavePointsPage.self, Self.gameHistoryBody(data, status: response.statusCode))
    }

    /// The site first keeps what it replaces as a save point, so the restore can be undone from the same list.
    func restoreSavePoint(_ id: Int) async throws -> RestoredSave {
        try await withToken { csrf in
            var request = URLRequest(url: SiteURLs.gameHistory)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.formBody([("id", String(id)), ("csrf", csrf)])
            let (data, response) = try await self.send(request)
            return try Self.decode(RestoredSave.self, Self.gameHistoryBody(data, status: response.statusCode))
        }
    }

    /// Its reasons are the ones the dashboard explains (SavePointsReason).
    nonisolated static func gameHistoryBody(_ data: Data, status: Int) throws -> Data {
        guard let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let result = reply["result"] as? Bool else {
            if status == 429 { throw AccountError.rateLimited }
            if (500...599).contains(status) { throw AccountError.server(serverErrorMessage(status)) }
            throw AccountError.unavailable("HTTP \(status)")
        }
        if result { return data }
        let reason = reply["reason"] as? String ?? ""
        switch reason {
        case "no_session": throw AccountError.signedOut
        case "csrf": throw AccountError.staleToken
        case "cooldown": throw AccountError.server(SavePointsReason.cooldown(intValue(reply["wait"]) ?? 30))
        default: throw AccountError.server(SavePointsReason.message(reason))
        }
    }

    func legacySnapshot() async throws -> AccountSnapshot {
        let generation = OfflineStore.generation
        let (data, response) = try await send(URLRequest(url: getDataURL("app_settings")))
        let text = plainText(data)
        switch text {
        case "no_session": throw AccountError.signedOut
        case "no_type", "unavailable", "wrong_method": throw AccountError.unavailable(text)
        default: break
        }
        do {
            let snapshot = try JSONDecoder().decode(AccountSnapshot.self, from: data)
            // As snapshot() does, so changes don't each fetch the account again for a token.
            remember(snapshot.csrf, asked: generation)
            OfflineStore.save(data, as: .settings, generation: generation, strippingToken: true)
            return snapshot
        } catch {
            throw AccountError.unavailable("HTTP \(response.statusCode)")
        }
    }

    /// As the account page's bindSettingSelect() sends it.
    func update(_ field: String, to value: Int, csrf: String) async throws {
        try await change("settings", [(field, String(value))], csrf: csrf)
    }

    /// The site checks the typed phrase (DELETE) itself; the Settings screen asks for it.
    func deleteAccount(confirmation: String, csrf: String) async throws {
        var account = messageKey?.account
        if account == nil { account = try? await accountID() }
        try await change("delete_account", [("cp", confirmation)], csrf: csrf)
        // Both of the account's keys: the backup's synced secret and this device's own private key, which would otherwise outlive the account (and a reinstall).
        if let account {
            MessageCloudKeychain.forget(account)
            MessageKeychain.forget(account)
            MessagePreviews.forget()
        }
        dropMessageKey()
    }

    func change(_ action: String, _ fields: [(String, String)], csrf: String) async throws {
        var request = URLRequest(url: SiteURLs.page("/v2/account_edit.php"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody([("account_change", action)] + fields + [("csrf", csrf)])

        let (data, response) = try await send(request)
        if response.statusCode == 429 { throw AccountError.rateLimited }
        if (500...599).contains(response.statusCode) { throw AccountError.server(Self.serverErrorMessage(response.statusCode)) }
        guard response.statusCode == 200 else { throw AccountError.server(String(localized: "Error \(String(response.statusCode))")) }

        let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if Self.intValue(reply["result"]) == 1 { return }
        if reply["reauth_required"] as? Bool == true { throw AccountError.needsConfirmation }
        let reason = reply["reason"] as? String ?? ""
        switch reason {
        case "no_session": throw AccountError.signedOut
        case "needs_captcha": throw AccountError.needsCaptcha
        case _ where Self.isStaleToken(reason): throw AccountError.staleToken
        default: throw AccountError.server(Self.stripTags(reason))
        }
    }

    nonisolated static func isStaleToken(_ reason: String) -> Bool {
        reason == "csrf" || reason.hasPrefix("Your request has expired or was invalid")
    }

    // MARK: - Signing in

    @discardableResult
    func redeemSignIn(code: String, verifier: String) async throws -> String? {
        do {
            return try await redeem(code: code, verifier: verifier)
        } catch let error as SignInError where error.reason == "attestation_required" {
            // Asked before the code is spent: once more, with a new key.
            return try await redeem(code: code, verifier: verifier)
        }
    }

    private func redeem(code: String, verifier: String) async throws -> String? {
        var request = URLRequest(url: SiteURLs.appSignIn)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody([("code", code), ("verifier", verifier)])
        if let proof = await AppAttest.proof(for: AppAttest.signInData(code: code),
                                             challenge: { try await self.attestChallenge() },
                                             register: { try await self.registerAttestKey(keyID: $0, attestation: $1, challenge: $2) }) {
            request.setValue(proof.keyID, forHTTPHeaderField: AppAttest.keyHeader)
            request.setValue(proof.assertion, forHTTPHeaderField: AppAttest.assertionHeader)
        }

        let (data, response) = try await sendNative(request)
        if response.statusCode == 429 { throw SignInError(reason: "rate_limited") }
        guard let reply = Self.nativeReply(data) else {
            throw SignInError(reason: "HTTP \(response.statusCode)")
        }
        if reply.reason == "attestation_required" || Self.attestStatus(data) == "unknown_key" {
            AppAttest.forget()
        }
        guard reply.ok else { throw SignInError(reason: reply.reason ?? "HTTP \(response.statusCode)") }
        token = nil
        return Self.signedInUsername(data)
    }

    /// What the site made of the sign-in's App Attest assertion: valid, invalid, none or unknown_key.
    nonisolated static func attestStatus(_ data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["attest"] as? String
    }

    private func attestChallenge() async throws -> String {
        let (data, response) = try await send(URLRequest(url: SiteURLs.appAttest))
        guard response.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let challenge = object["challenge"] as? String, !challenge.isEmpty else {
            throw SignInError(reason: "HTTP \(response.statusCode)")
        }
        return challenge
    }

    private func registerAttestKey(keyID: String, attestation: Data, challenge: String) async throws {
        var request = URLRequest(url: SiteURLs.appAttest)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody([("key_id", keyID), ("attestation", attestation.base64EncodedString()),
                                          ("challenge", challenge)])
        let (data, response) = try await send(request)
        guard Self.nativeReply(data)?.ok == true else {
            throw SignInError(reason: Self.nativeReply(data)?.reason ?? "HTTP \(response.statusCode)")
        }
    }

    nonisolated static func signedInUsername(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = object["account"] as? [String: Any],
              let username = account["username"] as? String, !username.isEmpty else { return nil }
        return username
    }

    /// Nil when it could not be asked.
    func isSignedIn() async -> Bool? {
        guard let result = try? await send(URLRequest(url: getDataURL("session"))) else { return nil }
        let (data, response) = result
        guard response.statusCode == 200 else { return nil }
        switch plainText(data) {
        case "1": return true
        case "no_session": return false
        default: return nil
        }
    }

    /// Friends see the player online for the next ten minutes, as from the website (sendPing() in _core.js). When the site took it: it keeps one from the last five minutes. Nil if it couldn't be asked.
    func markSeen() async -> Date? {
        var request = URLRequest(url: SiteURLs.page("/v2/account_edit.php"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody([("account_change", "ping")])
        guard let (data, response) = try? await send(request, retries: 0), response.statusCode == 200,
              let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if Self.intValue(reply["result"]) == 1 { return Date() }
        return Self.intValue(reply["last"]).map { Date().addingTimeInterval(-60 * Double($0 + 1)) }
    }

    struct Ping { var ok: Bool; var status: Int; var pong: Bool }

    /// As pingSite() in the desktop app.
    func ping() async -> Ping {
        var components = URLComponents(url: SiteURLs.page("/v2/ping.php"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "usingnativeapp", value: "1"),
            URLQueryItem(name: "_", value: String(Int(Date().timeIntervalSince1970 * 1000))),
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 8
        guard let result = try? await send(request, retries: 1) else {
            return Ping(ok: false, status: 0, pong: false)
        }
        let (data, response) = result
        let ok = (200..<300).contains(response.statusCode)
        return Ping(ok: ok, status: response.statusCode, pong: ok && plainText(data) == "Pong!")
    }

    /// Whether anything answers there, whatever it says: one try, for AppModel.confirmOffline.
    func reachesSite() async -> Bool {
        var request = URLRequest(url: SiteURLs.page("/v2/ping.php"))
        request.timeoutInterval = 8
        return (try? await send(request, retries: 0)) != nil
    }
}

private struct RefusalKeys: Decodable {
    var keys: MessageKeys?
    var e2ee: ConversationEncryption?
    var sealed: Bool?
    var group: MessageGroup?
    var who: [String]?
}
