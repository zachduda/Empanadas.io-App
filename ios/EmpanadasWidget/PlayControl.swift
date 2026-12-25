import SwiftUI
import WidgetKit

/// Control Center, the Lock Screen and the Action button: the game played last.
@available(iOS 18.0, *)
struct PlayControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "Play", provider: PlayControlProvider()) { game in
            ControlWidgetButton(action: PlayLastGameIntent()) {
                Label(game.title, systemImage: game.systemImage)
            }
        }
        .displayName("Jump Back In")
        .description("Opens the game you played last.")
    }
}

@available(iOS 18.0, *)
struct PlayControlProvider: ControlValueProvider {
    struct Value: Sendable {
        var title = String(localized: "Play a Game")
        var systemImage = "gamecontroller.fill"
    }

    var previewValue: Value { Value() }

    func currentValue() async throws -> Value {
        guard let game = GamesSnapshot.load()?.featured else { return Value() }
        return Value(title: game.title, systemImage: game.systemImage)
    }
}
