import CryptoKit
import DeviceCheck
import Foundation

/// App Attest (the site's _appattest.php): a Secure Enclave key, attested by Apple once per install, signs the sign-in so the site knows it came from this app on a real device.
@MainActor
enum AppAttest {
    struct Proof: Equatable {
        let keyID: String
        let assertion: String
    }

    static let keyHeader = "X-App-Attest-Key"
    static let assertionHeader = "X-App-Attest-Assertion"
    private static let keyDefault = "AppAttestKeyID"

    /// What the site rebuilds for a sign-in: appAttestSigninData(). The code is single use, so the assertion is too.
    nonisolated static func signInData(code: String) -> Data {
        Data("empanadas-signin:\(code)".utf8)
    }

    nonisolated static func hash(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    /// Nil when the device can't (Simulator, older hardware) or a step fails: the site decides whether that matters.
    static func proof(for clientData: Data,
                      challenge: () async throws -> String,
                      register: (_ keyID: String, _ attestation: Data, _ challenge: String) async throws -> Void) async -> Proof? {
        guard DCAppAttestService.shared.isSupported else { return nil }
        for _ in 0..<2 {
            do {
                let keyID = try await registeredKey(challenge: challenge, register: register)
                let assertion = try await generateAssertion(keyID, clientDataHash: hash(clientData))
                return Proof(keyID: keyID, assertion: assertion.base64EncodedString())
            } catch let error as DCError where error.code == .invalidKey {
                // Restored from another device's backup, or reinstalled: once more with a new key.
                forget()
            } catch {
                return nil
            }
        }
        return nil
    }

    /// The site no longer knows the key: it is registered again on the next sign-in.
    static func forget() {
        UserDefaults.standard.removeObject(forKey: keyDefault)
    }

    private static func registeredKey(challenge: () async throws -> String,
                                      register: (_ keyID: String, _ attestation: Data, _ challenge: String) async throws -> Void) async throws -> String {
        if let saved = UserDefaults.standard.string(forKey: keyDefault), !saved.isEmpty {
            return saved
        }
        let keyID = try await generateKey()
        let issued = try await challenge()
        let attestation = try await attestKey(keyID, clientDataHash: hash(Data(issued.utf8)))
        try await register(keyID, attestation, issued)
        UserDefaults.standard.set(keyID, forKey: keyDefault)
        return keyID
    }

    // The completion-handler forms: the closures are @Sendable so they never assume the main actor when DeviceCheck calls them on its own queue.

    private nonisolated static func generateKey() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DCAppAttestService.shared.generateKey { @Sendable keyID, error in
                if let keyID {
                    continuation.resume(returning: keyID)
                } else {
                    continuation.resume(throwing: error ?? DCError(.unknownSystemFailure))
                }
            }
        }
    }

    private nonisolated static func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DCAppAttestService.shared.attestKey(keyID, clientDataHash: clientDataHash) { @Sendable attestation, error in
                if let attestation {
                    continuation.resume(returning: attestation)
                } else {
                    continuation.resume(throwing: error ?? DCError(.unknownSystemFailure))
                }
            }
        }
    }

    private nonisolated static func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DCAppAttestService.shared.generateAssertion(keyID, clientDataHash: clientDataHash) { @Sendable assertion, error in
                if let assertion {
                    continuation.resume(returning: assertion)
                } else {
                    continuation.resume(throwing: error ?? DCError(.unknownSystemFailure))
                }
            }
        }
    }
}
