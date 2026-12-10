import Foundation

/// Low Power Mode: games capped at 30 FPS with fewer effects, screens refresh less often, looping animations held still.
/// On with the system's Low Power Mode, or with the app's own setting (Settings > App).
enum PowerMode {
    static var isSystemLow: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }

    static var isChosen: Bool {
        get { UserDefaults.standard.bool(forKey: Preferences.lowPowerKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Preferences.lowPowerKey)
            NotificationCenter.default.post(name: settingChanged, object: nil)
        }
    }

    static var isLow: Bool { isSystemLow || isChosen }

    static let settingChanged = Notification.Name("PowerMode.settingChanged")

    /// Either the system's or the app's changed.
    static var changes: AsyncStream<Void> {
        AsyncStream { continuation in
            let task = Task {
                await withTaskGroup(of: Void.self) { group in
                    for name in [Notification.Name.NSProcessInfoPowerStateDidChange, settingChanged] {
                        group.addTask {
                            for await _ in NotificationCenter.default.notifications(named: name) {
                                continuation.yield()
                            }
                        }
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static let gameFrameRate = 30

    /// Home, Leaderboard, the inbox and server status: a third as often.
    static func paced(_ seconds: TimeInterval) -> TimeInterval {
        isLow ? seconds * 3 : seconds
    }

    /// An open conversation: half as often, so replies still come along.
    static func paced(_ duration: Duration) -> Duration {
        isLow ? duration * 2 : duration
    }

    /// `<html data-app-low-power>` for the games, which hide their own effects switch while it is there.
    static var markSource: String { "(\(markScript))(\(isLow));" }

    static let markScript = """
    function (on) {
      function mark(root) {
        root.setAttribute('data-app-low-power', on ? 'on' : 'off');
        window.dispatchEvent(new Event('empanadas:lowpower'));
      }
      if (document.documentElement) { mark(document.documentElement); return; }
      new MutationObserver(function (_r, observer) {
        if (!document.documentElement) return;
        observer.disconnect();
        mark(document.documentElement);
      }).observe(document, { childList: true });
    }
    """
}
