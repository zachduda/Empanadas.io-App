import UIKit

/// Without these WebKit answers every confirm() with false, and the account page asks one before disconnecting a provider.
@MainActor
enum Dialogs {
    /// `title`: who is asking, when it isn't the site (WebPage.dialogAsker).
    static func alert(_ message: String, title: String? = nil) async {
        await withCheckedContinuation { continuation in
            let answer = Answer(continuation, otherwise: ())
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { _ in answer.give(()) })
            if !present(alert) { answer.give(()) }
        }
    }

    static func confirm(_ message: String, title: String? = nil) async -> Bool {
        await withCheckedContinuation { continuation in
            let answer = Answer(continuation, otherwise: false)
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in answer.give(false) })
            alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { _ in answer.give(true) })
            if !present(alert) { answer.give(false) }
        }
    }

    static func prompt(_ message: String, defaultText: String?, title: String? = nil) async -> String? {
        await withCheckedContinuation { continuation in
            let answer = Answer<String?>(continuation, otherwise: nil)
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addTextField { $0.text = defaultText }
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in answer.give(nil) })
            alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { [weak alert] _ in
                answer.give(alert?.textFields?.first?.text ?? "")
            })
            if !present(alert) { answer.give(nil) }
        }
    }

    @discardableResult
    static func present(_ controller: UIViewController) -> Bool {
        guard let top = frontmost() else { return false }
        top.present(controller, animated: true)
        return true
    }

    /// A sheet, cover or alert is up over the app, or on its way off.
    static var isPresenting: Bool { root?.presentedViewController != nil }

    /// Waits for what is up to close: the app's own sheets by themselves, an alert once answered (for 10 seconds).
    static func closed() async {
        for _ in 0..<100 where isPresenting { try? await Task.sleep(for: .milliseconds(100)) }
    }

    static var window: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }

    private static var root: UIViewController? { window?.rootViewController }

    static func frontmost() -> UIViewController? {
        guard var top = root else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}

private final class Answer<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?
    private let otherwise: Value

    init(_ continuation: CheckedContinuation<Value, Never>, otherwise: Value) {
        self.continuation = continuation
        self.otherwise = otherwise
    }

    func give(_ value: Value) {
        continuation?.resume(returning: value)
        continuation = nil
    }

    deinit {
        continuation?.resume(returning: otherwise)
    }
}
