import SwiftUI

extension View {
    /// Report a Problem is opened by each screen its own way (`reportProblem`). `cornerRadius` is the card's, for the lifted preview.
    func gameMenu(_ game: Game, cornerRadius: CGFloat, reportProblem: @escaping () -> Void) -> some View {
        modifier(GameMenu(game: game, cornerRadius: cornerRadius, reportProblem: reportProblem))
    }
}

private struct GameMenu: ViewModifier {
    @Environment(AppModel.self) private var model
    let game: Game
    let cornerRadius: CGFloat
    let reportProblem: () -> Void

    func body(content: Content) -> some View {
        content
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .contextMenu {
                Button {
                    Haptics.play("light")
                    model.navigate(to: .game(game))
                } label: {
                    Label("Play \(game.title)", systemImage: "play.fill")
                }
                if game == .tower {
                    Button {
                        Haptics.play("light")
                        model.navigate(to: .game(.tower, .friends))
                    } label: {
                        Label("Versus", systemImage: "bolt.fill")
                    }
                }
                Button { model.showLeaderboard(for: game) } label: {
                    Label("Leaderboard", systemImage: "trophy")
                }
                if let card = ScoreCard(game, dashboard: model.dashboard.data) {
                    ShareScoreButton(card: card)
                }
                if model.gameCenter.isSignedIn {
                    Button { model.gameCenter.showLeaderboard(for: game) } label: {
                        Label("Game Center", systemImage: "gamecontroller")
                    }
                }
                Divider()
                Button(action: reportProblem) {
                    Label("Report a Problem", systemImage: "exclamationmark.bubble")
                }
            }
    }
}

/// In a menu about a friend.
struct ChallengeButton: View {
    @Environment(AppModel.self) private var model
    let playerID: String

    var body: some View {
        Button {
            if let id = PlayerID.raw(playerID) { model.navigate(to: .game(.tower, .challenge(id))) }
        } label: {
            Label("Challenge in Tower", systemImage: "bolt.fill")
        }
        .disabled(!PlayerID.isValid(playerID) || !model.isOnline)
    }
}
