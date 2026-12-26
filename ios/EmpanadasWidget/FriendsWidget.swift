import AppIntents
import SwiftUI
import WidgetKit

/// Who's online, the last seen first. A friend opens their profile, and the rest Home.
struct FriendsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: FriendsSnapshot.kind, intent: FriendsSettings.self, provider: FriendsProvider()) { entry in
            FriendsEntryView(entry: entry)
        }
        .configurationDisplayName("Friends")
        .description("See which of your friends are online.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

/// Nothing to set. The other kind of provider can't wait for the site.
struct FriendsSettings: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Friends"
}

struct FriendsEntry: TimelineEntry {
    let date: Date
    let snapshot: FriendsSnapshot?
    var signedIn = true
    var pictures: [URL: UIImage] = [:]
}

struct FriendsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> FriendsEntry {
        FriendsEntry(date: Date(), snapshot: .sample)
    }

    func snapshot(for settings: FriendsSettings, in context: Context) async -> FriendsEntry {
        let now = Date()
        guard context.isPreview else { return await entry(at: now) }
        let kept = FriendsSnapshot.load(FriendsSnapshot.key).flatMap { $0.friends.isEmpty ? nil : $0 }
        return FriendsEntry(date: now, snapshot: kept ?? .sample, pictures: await WidgetPictures.load(kept?.friends.compactMap(\.picture) ?? []))
    }

    func timeline(for settings: FriendsSettings, in context: Context) async -> Timeline<FriendsEntry> {
        let now = Date()
        let entry = await entry(at: now)
        guard entry.signedIn else { return Timeline(entries: [entry], policy: .never) }
        // Should the site not be asked again for a while, "Online" goes, and how long ago that was moves on.
        let later = [0.5, 1, 2, 3, 6, 12, 24].compactMap { entry.snapshot?.asOf.addingTimeInterval($0 * 3600) }.filter { $0 > now }
        return Timeline(entries: [entry] + later.map { FriendsEntry(date: $0, snapshot: entry.snapshot, pictures: entry.pictures) },
                        policy: .after(now.addingTimeInterval(20 * 60)))
    }

    private func entry(at now: Date) async -> FriendsEntry {
        guard GamesSnapshot.load() != nil else { return FriendsEntry(date: now, snapshot: nil, signedIn: false) }
        let snapshot = await WidgetSite.friends(now: now)
        return FriendsEntry(date: now, snapshot: snapshot, pictures: await WidgetPictures.load(snapshot?.friends.compactMap(\.picture) ?? []))
    }
}

private struct FriendsEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: FriendsEntry

    var body: some View {
        FriendsWidgetView(snapshot: entry.snapshot, signedIn: entry.signedIn, pictures: entry.pictures, now: entry.date, large: family == .systemLarge)
            .containerBackground(for: .widget) { GameBackground(tint: FriendsWidgetView.tint) }
    }
}

private extension FriendsSnapshot {
    static let sample = FriendsSnapshot(total: 5, online: 2, friends: [
        Friend(id: "1", name: "ana", state: "online", label: "Online"),
        Friend(id: "2", name: "leo", state: "online", label: "Online"),
        Friend(id: "3", name: "mia", state: "idle", label: "Idle"),
        Friend(id: "4", name: "sam", state: "offline", label: "2 hours ago"),
        Friend(id: "5", name: "zoe", state: "offline", label: "3 days ago"),
    ], asOf: Date())
}
