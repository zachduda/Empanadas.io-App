import SwiftUI
import UniformTypeIdentifiers

/// A best score to share: a picture drawn when it is asked for, with the game's link beside it.
struct ScoreCard: Transferable, Equatable {
    let game: Game
    let score: Int
    let username: String

    /// Nil before there is one.
    init?(_ game: Game, dashboard: Dashboard?) {
        guard let dashboard, dashboard.leaderboardScore(for: game) > 0 else { return nil }
        self.game = game
        score = dashboard.leaderboardScore(for: game)
        username = dashboard.account.username
    }

    var unit: String { Leaderboard.unit(for: Leaderboard.Board(game), count: score) }

    var message: String {
        String(localized: "I have \(score.formatted()) \(unit.lowercased()) in \(game.title) on Empanadas.io. Can you beat me? \(game.url.absoluteString)")
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { (card: ScoreCard) in try await card.png() }
    }

    @MainActor
    private func png() throws -> Data {
        let renderer = ImageRenderer(content: ScoreCardView(card: self))
        renderer.scale = 3
        guard let data = renderer.uiImage?.pngData() else { throw CocoaError(.fileWriteUnknown) }
        return data
    }
}

struct ShareScoreButton: View {
    let card: ScoreCard

    var body: some View {
        ShareLink(item: card, message: Text(card.message),
                  preview: SharePreview(String(localized: "My best in \(card.game.title)"), image: Image("LaunchLogo"))) {
            Label("Share My Best", systemImage: "square.and.arrow.up")
        }
    }
}

private struct ScoreCardView: View {
    let card: ScoreCard

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: card.game.systemImage)
                .font(.system(size: 34, weight: .semibold))
                .frame(width: 68, height: 68)
                .background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Text(card.game.title)
                .font(.brand(.title2, .bold))
            Text(card.score, format: .number)
                .font(.brand(.largeTitle, .extraBold, size: 72))
                .lineLimit(1)
                .minimumScaleFactor(0.4)
            Text(card.unit)
                .font(.brand(.title3, .semibold))
            Spacer(minLength: 0)
            Text(card.username)
                .font(.brand(.headline, .semibold))
                .lineLimit(1)
            Text("empanadas.io")
                .font(.subheadline.weight(.semibold))
                .opacity(0.85)
        }
        .foregroundStyle(.white)
        .padding(28)
        .frame(width: 360, height: 360)
        .background {
            LinearGradient(colors: [card.game.tint, card.game.deepTint], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .dynamicTypeSize(.large)
    }
}
