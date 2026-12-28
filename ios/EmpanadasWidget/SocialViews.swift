import AppIntents
import SwiftUI
import WidgetKit
#if WIDGET_PICTURES
@testable import Empanadas
#endif

// What the Friends and Leaderboard widgets draw, apart from the widgets so that the screenshots can draw it too.

struct FriendsWidgetView: View {
    static let tint: UInt32 = 0x6741A5

    let snapshot: FriendsSnapshot?
    let signedIn: Bool
    let pictures: [URL: UIImage]
    let now: Date
    let large: Bool

    var body: some View {
        Group {
            if !signedIn {
                note(String(localized: "Sign in to see which friends are online."))
            } else if let snapshot, snapshot.friends.isEmpty {
                note(String(localized: "Nobody here yet. Tap to find your friends."))
            } else if let snapshot {
                VStack(spacing: large ? 10 : 8) {
                    header(snapshot)
                    if large { list(snapshot) } else { row(snapshot) }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            } else {
                note(String(localized: "Open the app to see which friends are online."))
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .widgetURL(signedIn && snapshot?.friends.isEmpty == true ? FriendsSnapshot.findURL : GamesSnapshot.homeURL)
    }

    private func note(_ text: String) -> some View {
        WidgetNote(icon: "person.2.fill", title: String(localized: "Friends"), text: text)
    }

    private func header(_ snapshot: FriendsSnapshot) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "person.2.fill")
                .font(.footnote.weight(.semibold))
                .accessibilityHidden(true)
            Text("Friends")
                .font(.brand(.subheadline, .bold))
            if snapshot.isCurrent(at: now) {
                HStack(spacing: 4) {
                    Circle().fill(Presence.online).frame(width: 7, height: 7)
                    Text("\(snapshot.online) online")
                }
                .font(.caption.weight(.semibold))
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 4)
            RefreshButton(asOf: snapshot.asOf, now: now)
        }
        .lineLimit(1)
    }

    private func row(_ snapshot: FriendsSnapshot) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(snapshot.friends.prefix(4)) { friend in
                let seen = friend.seen(at: now, asOf: snapshot.asOf)
                Link(destination: FriendsSnapshot.profileURL(friend.id)) {
                    VStack(spacing: 1) {
                        picture(friend, 42, in: snapshot)
                            .padding(.bottom, 3)
                        Text(friend.name)
                            .font(.caption2.weight(.semibold))
                        Text(seen)
                            .font(.system(size: 10))
                            .minimumScaleFactor(0.7)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                }
                .accessibilityLabel("\(friend.name), \(seen)")
            }
            if snapshot.friends.count < 4 {
                Link(destination: FriendsSnapshot.findURL) {
                    VStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.body.weight(.semibold))
                            .frame(width: 42, height: 42)
                            .background(.white.opacity(0.2), in: Circle())
                        Text("Find")
                            .font(.caption2.weight(.semibold))
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                }
                .accessibilityLabel("Find Friends")
                ForEach(0..<(3 - snapshot.friends.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
            }
        }
        .privacySensitive()
    }

    private func list(_ snapshot: FriendsSnapshot) -> some View {
        FilledRows(count: snapshot.friends.count, least: 32, most: 46) { index in
            let friend = snapshot.friends[index]
            let seen = friend.seen(at: now, asOf: snapshot.asOf)
            Link(destination: FriendsSnapshot.profileURL(friend.id)) {
                HStack(spacing: 10) {
                    picture(friend, 28, in: snapshot)
                    Text(friend.name)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(seen)
                        .font(.caption)
                        .layoutPriority(1)
                }
                .lineLimit(1)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("\(friend.name), \(seen)")
        }
        .privacySensitive()
    }

    private func picture(_ friend: FriendsSnapshot.Friend, _ size: CGFloat, in snapshot: FriendsSnapshot) -> some View {
        PlayerPicture(name: friend.name, image: friend.picture.flatMap { pictures[$0] }, size: size)
            .overlay(alignment: .bottomTrailing) {
                if snapshot.isCurrent(at: now), let color = Presence.color(friend.state) {
                    Circle()
                        .fill(color)
                        .frame(width: size * 0.27, height: size * 0.27)
                        .overlay { Circle().stroke(Color(hex: Self.tint), lineWidth: 2) }
                }
            }
    }
}

struct LeaderboardWidgetView: View {
    let board: WidgetBoard
    let friends: Bool
    let snapshot: BoardsSnapshot?
    let signedIn: Bool
    let pictures: [URL: UIImage]
    let now: Date
    let large: Bool

    private var ranked: BoardsSnapshot.Board? { snapshot?.boards[board.id] }
    private var place: Int? { ranked?.place }
    private var players: String { friends ? String(localized: "Friends") : String(localized: "Everyone") }

    var body: some View {
        Group {
            if !signedIn {
                note(String(localized: "Sign in to see where you rank."))
            } else if let snapshot, let ranked {
                if large { tall(ranked, asOf: snapshot.asOf) } else { wide(ranked, asOf: snapshot.asOf) }
            } else {
                note(String(localized: "Open the app to see where you rank."))
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .widgetURL(signedIn ? WidgetBoard.url(board.id, friends: friends) : GamesSnapshot.homeURL)
    }

    private func note(_ text: String) -> some View {
        WidgetNote(icon: "trophy.fill", title: String(localized: "Leaderboard"), text: text)
    }

    private func wide(_ ranked: BoardsSnapshot.Board, asOf: Date) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    chip(24)
                    Text(players).font(.caption2.weight(.medium))
                }
                title(.footnote)
                    .padding(.top, 3)
                Spacer(minLength: 0)
                standing(ranked, .largeTitle)
                Spacer(minLength: 0)
                RefreshButton(asOf: asOf, now: now)
            }
            .lineLimit(1)
            .frame(width: 98, alignment: .leading)
            rows(ranked, most: 3)
        }
    }

    private func tall(_ ranked: BoardsSnapshot.Board, asOf: Date) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                chip(38)
                VStack(alignment: .leading, spacing: 0) {
                    title(.headline)
                    Text(players).font(.caption.weight(.medium))
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 2) {
                    standing(ranked, .title2)
                    RefreshButton(asOf: asOf, now: now)
                }
            }
            rows(ranked, most: 8)
        }
    }

    private func chip(_ size: CGFloat) -> some View {
        Image(systemName: board.systemImage)
            .font(.system(size: size * 0.5, weight: .semibold))
            .frame(width: size, height: size)
            .background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: size * 0.29, style: .continuous))
            .accessibilityHidden(true)
    }

    private func title(_ style: Font.TextStyle) -> some View {
        Text(board.title)
            .font(.brand(style, .bold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    @ViewBuilder
    private func standing(_ ranked: BoardsSnapshot.Board, _ style: Font.TextStyle) -> some View {
        if let place {
            Text("#\(place)")
                .font(.brand(style, .extraBold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel("You're number \(place)")
        } else {
            Text("Not Ranked Yet")
                .font(.brand(.subheadline, .bold))
                .lineLimit(large ? 1 : 2)
                .minimumScaleFactor(0.7)
        }
    }

    @ViewBuilder
    private func rows(_ ranked: BoardsSnapshot.Board, most: Int) -> some View {
        if ranked.rows.isEmpty {
            Text("Nobody's on this board yet.")
                .font(.caption)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            FilledRows(count: min(most, ranked.rows.count), least: 28, most: 40) { count, index in
                let shown = ranked.shown(count)
                BoardRow(row: shown[index], skips: index > 0 && shown[index].rank - shown[index - 1].rank > 1,
                         image: shown[index].picture.flatMap { pictures[$0] })
            }
        }
    }
}

private struct BoardRow: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    let row: BoardsSnapshot.Row
    /// Places left out above it.
    let skips: Bool
    let image: UIImage?

    private var medal: Color? {
        guard renderingMode == .fullColor else { return nil }
        return switch row.rank {
        case 1: Color(hex: 0xF5B301)
        case 2: Color(hex: 0xA7B1BC)
        case 3: Color(hex: 0xC8834B)
        default: nil
        }
    }

    private var spoken: String {
        let who = row.isYou ? String(localized: "Number \(row.rank), you") : String(localized: "Number \(row.rank), \(row.name)")
        return [who, row.score?.formatted()].compactMap { $0 }.joined(separator: ", ")
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(row.rank, format: .number)
                .font(.system(size: 12, weight: .bold))
                .monospacedDigit()
                .minimumScaleFactor(0.5)
                .foregroundStyle(medal == nil ? Color.white : Color.black)
                .frame(width: 22, height: 22)
                .background { if let medal { Circle().fill(medal) } }
            PlayerPicture(name: row.name, image: image, size: 22)
            Text(row.name)
                .font(.footnote.weight(row.isYou ? .bold : .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
            if let score = row.score {
                Text(score, format: .number.notation(score < 10_000 ? .automatic : .compactName))
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .layoutPriority(1)
            } else {
                Image(systemName: "lock.fill").font(.caption2)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 6)
        .frame(maxHeight: .infinity)
        .background {
            if row.isYou { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.22)) }
        }
        .overlay(alignment: .top) {
            if skips {
                Line().stroke(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [0.1, 5]))
                    .frame(height: 1)
                    .padding(.horizontal, 10)
                    .offset(y: -2)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { $0.move(to: CGPoint(x: rect.minX, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) }
        }
    }
}

/// As many rows as there's height for, sharing all of it.
private struct FilledRows<Row: View>: View {
    let count: Int
    let least: CGFloat
    let most: CGFloat
    /// Given how many are shown, and which this is.
    @ViewBuilder let row: (Int, Int) -> Row
    private let spacing: CGFloat = 3

    init(count: Int, least: CGFloat, most: CGFloat, @ViewBuilder row: @escaping (Int, Int) -> Row) {
        (self.count, self.least, self.most, self.row) = (count, least, most, row)
    }

    init(count: Int, least: CGFloat, most: CGFloat, @ViewBuilder row: @escaping (Int) -> Row) {
        self.init(count: count, least: least, most: most) { _, index in row(index) }
    }

    var body: some View {
        GeometryReader { area in
            let shown = max(1, min(count, Int((area.size.height + spacing) / (least + spacing))))
            let height = min(most, (area.size.height + spacing) / CGFloat(shown) - spacing)
            VStack(spacing: spacing) {
                ForEach(0..<shown, id: \.self) { index in
                    row(shown, index).frame(height: height)
                }
            }
        }
    }
}

private struct PlayerPicture: View {
    let name: String
    let image: UIImage?
    let size: CGFloat

    var body: some View {
        Group {
            if let image {
                Self.inColor(Image(uiImage: image).resizable())
                    .scaledToFill()
            } else {
                Text(name.prefix(1).uppercased())
                    .font(.system(size: size * 0.45, weight: .bold, design: .rounded))
                    .frame(width: size, height: size)
                    .background(.white.opacity(0.25))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    /// On a tinted Home Screen too.
    @ViewBuilder
    private static func inColor(_ image: Image) -> some View {
        if #available(iOS 18.0, *) { image.widgetAccentedRenderingMode(.fullColor) } else { image }
    }
}

private struct RefreshButton: View {
    let asOf: Date
    let now: Date

    private var time: String {
        Calendar.current.isDate(asOf, inSameDayAs: now) ? asOf.formatted(date: .omitted, time: .shortened)
            : asOf.formatted(.dateTime.month(.abbreviated).day())
    }

    var body: some View {
        Button(intent: RefreshWidgetIntent()) {
            HStack(spacing: 3) {
                Text(time)
                Image(systemName: "arrow.clockwise")
            }
            .font(.system(size: 10, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(.white.opacity(0.2), in: Capsule())
            // More to press than there is to see.
            .padding(8)
            .contentShape(Rectangle())
            .padding(-8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Refresh")
        .accessibilityValue("Updated \(time)")
    }
}

private struct WidgetNote: View {
    let icon: String
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: icon)
                .font(.title2)
                .accessibilityHidden(true)
            Spacer(minLength: 4)
            Text(title)
                .font(.brand(.headline, .extraBold))
            Text(text)
                .font(.caption)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private enum Presence {
    static let online = Color(hex: 0x2DD67F)

    static func color(_ state: String) -> Color? {
        switch state {
        case "online": online
        case "idle": Color(hex: 0xF0AD4E)
        default: nil
        }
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
