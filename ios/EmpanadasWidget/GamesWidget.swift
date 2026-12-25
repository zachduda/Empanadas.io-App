import SwiftUI
import WidgetKit

// The game played last to jump back into (small), or the three played last side by side (medium). Everything it draws comes from the app (GamesSnapshot, in the App Group); a tap opens empanadas-io://play/<game>.

@main
struct EmpanadasWidgets: WidgetBundle {
    var body: some Widget {
        GamesWidget()
        StreakWidget()
        if #available(iOS 18.0, *) {
            PlayControl()
        }
    }
}

struct GamesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Games", provider: GamesProvider()) { entry in
            GamesWidgetView(entry: entry)
        }
        .configurationDisplayName("Games")
        .description("Jump back into the game you played last, with your best scores.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct GamesEntry: TimelineEntry {
    let date: Date
    let snapshot: GamesSnapshot?
}

struct GamesProvider: TimelineProvider {
    func placeholder(in context: Context) -> GamesEntry {
        GamesEntry(date: Date(), snapshot: .sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (GamesEntry) -> Void) {
        let snapshot = GamesSnapshot.load() ?? (context.isPreview ? .sample : nil)
        completion(GamesEntry(date: Date(), snapshot: snapshot))
    }

    /// One entry every quarter of an hour so "Played 2 hours ago" moves on without the app, for a few hours; then a fresh read. The app reloads the widget itself whenever what it shows changes.
    func getTimeline(in context: Context, completion: @escaping (Timeline<GamesEntry>) -> Void) {
        let snapshot = GamesSnapshot.load()
        let now = Date()
        let entries = (0..<16).map { step in
            GamesEntry(date: now.addingTimeInterval(TimeInterval(step) * 15 * 60), snapshot: snapshot)
        }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

struct GamesWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: GamesEntry

    var body: some View {
        content
            // The tiles are a fixed size: larger text is cut off.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    @ViewBuilder
    private var content: some View {
        if let snapshot = entry.snapshot, let featured = snapshot.featured {
            switch family {
            case .systemMedium:
                AllGamesView(games: snapshot.games, now: entry.date)
            default:
                FeaturedGameView(game: featured, now: entry.date)
            }
        } else {
            SignedOutView()
        }
    }
}

private struct FeaturedGameView: View {
    /// A tinted or clear Home Screen draws every opaque colour white: only see-through ones still show what is on them.
    @Environment(\.widgetRenderingMode) private var renderingMode
    let game: GamesSnapshot.Entry
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top) {
                Image(systemName: game.systemImage)
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 38, height: 38)
                    .background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .accessibilityHidden(true)
                Spacer(minLength: 4)
                playBadge
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 6)
            Text(game.lastPlayed == nil ? String(localized: "Play") : String(localized: "Jump Back In"))
                .font(.caption2.weight(.bold))
                .textCase(.uppercase)
            Text(game.title)
                .font(.brand(.title3, .extraBold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let stat = game.stats.first {
                Text("\(stat.label) \(stat.text)")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
            }
            Text(game.lastPlayed.map { LastPlayed.label($0, now: now) } ?? game.subtitle)
                .font(.caption2)
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(for: .widget) { GameBackground(tint: game.tint) }
        .widgetURL(GamesSnapshot.playURL(game.id))
    }

    private var playBadge: some View {
        let inColor = renderingMode == .fullColor
        return Image(systemName: "play.fill")
            .font(.caption.weight(.bold))
            .foregroundStyle(inColor ? Color(hex: game.tint) : Color.white)
            .frame(width: 26, height: 26)
            .background(Color.white.opacity(inColor ? 1 : 0.2), in: Circle())
    }
}

private struct AllGamesView: View {
    let games: [GamesSnapshot.Entry]
    let now: Date

    /// Room for three: those played last, in the usual order.
    private var shown: [GamesSnapshot.Entry] {
        let ids = games.enumerated()
            .sorted { a, b in
                let (x, y) = (a.element.lastPlayed ?? .distantPast, b.element.lastPlayed ?? .distantPast)
                return x == y ? a.offset < b.offset : x > y
            }
            .prefix(3)
            .map(\.element.id)
        return games.filter { ids.contains($0.id) }
    }

    var body: some View {
        HStack(spacing: 8) {
            ForEach(shown) { game in
                Link(destination: GamesSnapshot.playURL(game.id)) {
                    GameTile(game: game, now: now)
                }
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

private struct GameTile: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    let game: GamesSnapshot.Entry
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Image(systemName: game.systemImage)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 30, height: 30)
                .background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            Spacer(minLength: 4)
            Text(game.title)
                .font(.brand(.subheadline, .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let stat = game.stats.first {
                Text(stat.text)
                    .font(.brand(.headline, .extraBold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(stat.label)
                    .font(.caption2)
            }
            Text(game.lastPlayed.map { LastPlayed.label($0, now: now) } ?? String(localized: "Not played here yet"))
                .font(.system(size: 10, weight: .medium))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(.white)
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            if renderingMode == .fullColor { GameBackground(tint: game.tint) } else { Color.white.opacity(0.15) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct SignedOutView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: "gamecontroller.fill")
                .font(.title2)
                .accessibilityHidden(true)
            Spacer(minLength: 4)
            Text("Empanadas.io")
                .font(.brand(.headline, .extraBold))
            Text("Sign in to see your games here.")
                .font(.caption)
                .opacity(0.85)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(for: .widget) {
            LinearGradient(colors: [Color(hex: 0x1E1E91), Color(hex: 0x111163)], startPoint: .top, endPoint: .bottom)
        }
        .widgetURL(GamesSnapshot.homeURL)
    }
}

struct GameBackground: View {
    let tint: UInt32

    var body: some View {
        ZStack {
            Color(hex: tint)
            LinearGradient(colors: [.clear, .black.opacity(0.18)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

private extension GamesSnapshot {
    static let sample = GamesSnapshot(games: [
        Entry(id: "spin", title: String(localized: "Spin"), subtitle: String(localized: "Spin the empanada"), systemImage: "arrow.triangle.2.circlepath",
              tint: 0x1F6AD0, stats: [Stat(label: "Spins", text: "12K")], lastPlayed: nil),
        Entry(id: "flappy", title: String(localized: "Flappy"), subtitle: String(localized: "Fly between the pipes"), systemImage: "bird.fill",
              tint: 0x0F7A55, stats: [Stat(label: "Best", text: "41")], lastPlayed: Date().addingTimeInterval(-7200)),
        Entry(id: "tower", title: String(localized: "Tower"), subtitle: String(localized: "Stack it as high as you can"), systemImage: "square.stack.3d.up.fill",
              tint: 0xA85A0C, stats: [Stat(label: "Tallest", text: "18")], lastPlayed: nil),
    ])
}
