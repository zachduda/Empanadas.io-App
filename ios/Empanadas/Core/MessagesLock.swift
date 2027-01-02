import LocalAuthentication
import SwiftUI

/// Messages behind Face ID, Touch ID or the passcode, if the player asks. Locks as the app goes to the background; the words then stay out of notifications too (MessagePreviews).
@MainActor
@Observable
final class MessagesLock {
    nonisolated static let key = "messages.locked"
    static var isChosen: Bool { UserDefaults.standard.bool(forKey: key) }

    private(set) var isOn = MessagesLock.isChosen
    private(set) var isLocked = MessagesLock.isChosen
    private(set) var isAsking = false
    /// Once a lock by itself; after that the player taps Unlock.
    @ObservationIgnored private var asked = false

    /// The tests answer for the system.
    @ObservationIgnored var authenticate: @MainActor (String) async -> Bool = MessagesLock.systemAuthenticate
    @ObservationIgnored var isAvailable: @MainActor () -> Bool = { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    /// Asks first: on, so it can't be by someone who couldn't open it; off, so a phone handed over unlocked keeps its lock. With no passcode left there is nothing to ask for.
    func setOn(_ on: Bool) async {
        guard on != isOn, !isAsking else { return }
        if on || isAvailable() {
            guard await ask(on ? String(localized: "Lock your messages") : String(localized: "Turn off the lock on your messages")) else { return }
        }
        isOn = on
        isLocked = false
        UserDefaults.standard.set(on, forKey: Self.key)
        MessagePreviews.sync()
        if on {
            Spotlight.clear(.chat)
            MessagePreviews.forgetSenders()
        }
    }

    func lock() {
        guard isOn else { return }
        isLocked = true
        asked = false
    }

    func unlock(byItself: Bool = false) async {
        guard isLocked, !isAsking, !(byItself && asked) else { return }
        asked = true
        // The passcode has been turned off since: nothing left to ask for.
        if !isAvailable() {
            isLocked = false
            return
        }
        if await ask(String(localized: "Unlock your messages")) { isLocked = false }
    }

    /// At sign-out.
    func reset() {
        isOn = false
        isLocked = false
        asked = false
        UserDefaults.standard.removeObject(forKey: Self.key)
    }

    private func ask(_ reason: String) async -> Bool {
        isAsking = true
        defer { isAsking = false }
        return await authenticate(reason)
    }

    private static func systemAuthenticate(_ reason: String) async -> Bool {
        // Kept until it answers: one let go of cancels.
        let context = LAContext()
        defer { withExtendedLifetime(context) {} }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { @Sendable done, _ in
                continuation.resume(returning: done)
            }
        }
    }

    /// "Face ID", or what this device has.
    static let method: String = {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        return switch context.biometryType {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .opticID: "Optic ID"
        default: String(localized: "Passcode")
        }
    }()
}

/// For the app switcher's picture. A sheet is over the cover of the screen behind it, so it has its own.
private struct MessagesCover: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.overlay {
            if model.messagesLock.isOn, scenePhase != .active {
                Color(uiColor: .systemBackground).ignoresSafeArea()
            }
        }
    }
}

extension View {
    func messagesCover() -> some View { modifier(MessagesCover()) }
}

/// Its content while unlocked. Locked, the content is gone rather than covered, so nothing is read or marked read behind it.
struct MessagesGate<Content: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    /// Asks by itself only while this tab is the one showing.
    var tab: AppTab?
    @ViewBuilder let content: () -> Content

    private var lock: MessagesLock { model.messagesLock }

    private var asks: Bool {
        scenePhase == .active && model.activeGame == nil && (tab == nil || model.selectedTab == tab)
    }

    var body: some View {
        if lock.isLocked {
            locked
                .task(id: asks) {
                    if asks { await lock.unlock(byItself: true) }
                }
        } else {
            content().messagesCover()
        }
    }

    private var locked: some View {
        ContentUnavailableView {
            Label("Messages Are Locked", systemImage: "lock.fill")
        } actions: {
            Button("Unlock") { Task { await lock.unlock() } }
                .buttonStyle(.readableProminent)
                .disabled(lock.isAsking)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }
}
