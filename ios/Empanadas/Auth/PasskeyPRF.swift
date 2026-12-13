import AuthenticationServices
import CryptoKit
import UIKit

/// One of the account's passkeys (webcredentials) asked for its PRF output at MessageCrypto.prfSalt: what unlocks Message Backup instead of the PIN. Nobody checks the challenge; the PRF output is the proof.
@available(iOS 18.0, *)
@MainActor
final class PasskeyPRF: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    struct Answer: Sendable {
        let credential: String
        let prf: Data
        /// Backup eligible (authenticator data flags, bit 3): it syncs, so it can restore on a new device.
        let synced: Bool
    }

    enum Failure: Error {
        case cancelled
        /// The passkey has no PRF (some security keys and password managers).
        case noPRF
        case failed
    }

    private var continuation: CheckedContinuation<Answer, Error>?
    private var controller: ASAuthorizationController?

    /// `allowing`: base64url credential ids, or empty for any of the account's passkeys.
    static func evaluate(allowing credentials: [String]) async throws -> Answer {
        try await PasskeyPRF().run(credentials)
    }

    private func run(_ credentials: [String]) async throws -> Answer {
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: SiteURLs.site.host ?? "empanadas.io")
        let request = provider.createCredentialAssertionRequest(challenge: MessageCrypto.newCloudSecret())
        request.userVerificationPreference = .required
        request.allowedCredentials = credentials.compactMap { MessageCrypto.data(base64URL: $0) }
            .map { ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: $0) }
        request.prf = .inputValues(.init(saltInput1: MessageCrypto.prfSalt))
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        self.controller = controller
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            controller.performRequests()
        }
    }

    private func finish(_ result: Result<Answer, Error>) {
        continuation?.resume(with: result)
        continuation = nil
        controller = nil
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        let assertion = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion
        let id = assertion?.credentialID
        let prf = assertion?.prf?.first.withUnsafeBytes { Data($0) }
        let synced = Self.synced(assertion?.rawAuthenticatorData)
        MainActor.assumeIsolated {
            guard let id else { return finish(.failure(Failure.failed)) }
            guard let prf, prf.count == 32 else { return finish(.failure(Failure.noPRF)) }
            finish(.success(Answer(credential: MessageCrypto.base64URL(id), prf: prf, synced: synced)))
        }
    }

    nonisolated static func synced(_ authenticatorData: Data?) -> Bool {
        guard let data = authenticatorData, data.count > 32 else { return false }
        return data[data.startIndex + 32] & 0x08 != 0
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        let cancelled = (error as? ASAuthorizationError)?.code == .canceled
        MainActor.assumeIsolated { finish(.failure(cancelled ? Failure.cancelled : Failure.failed)) }
    }

    nonisolated func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        }
    }
}
