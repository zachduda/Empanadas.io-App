import Foundation

/// Low Power Mode: games capped at 30 FPS, screens refresh less often, looping animations held still.
enum PowerMode {
    static var isLow: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }

    static let gameFrameRate = 30

    /// Home, Leaderboard, the inbox and server status: a third as often.
    static func paced(_ seconds: TimeInterval) -> TimeInterval {
        isLow ? seconds * 3 : seconds
    }

    /// An open conversation: half as often, so replies still come along.
    static func paced(_ duration: Duration) -> Duration {
        isLow ? duration * 2 : duration
    }
}
