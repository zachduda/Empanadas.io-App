import CryptoKit
import Foundation

enum SignInMode: String {
    case login
    case create
}

struct SignInRequest {
    let mode: SignInMode
    /// 32 random bytes, base64url.
    let verifier: String
    /// What the site is told.
    let challenge: String
    let startedAt: Date

    init(mode: SignInMode, verifier: String = SignInRequest.makeVerifier(), startedAt: Date = Date()) {
        self.mode = mode
        self.verifier = verifier
        challenge = Self.challenge(for: verifier)
        self.startedAt = startedAt
    }

    var url: URL { SiteURLs.appSignIn(challenge: challenge, mode: mode) }

    func isFresh(at now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(startedAt)
        return age >= 0 && age < AppConfig.signInTTL
    }

    static func makeVerifier() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return base64URL(Data(bytes))
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// RFC 7636, appendix A.
    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
