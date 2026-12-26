import SwiftUI
import WidgetKit

/// The daily reward: the streak, and whether today's is claimed. Home and Lock Screen; the Home Screen's has a button that claims it, and a tap elsewhere opens Home.
struct StreakWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Streak", provider: StreakProvider()) { entry in
            StreakWidgetView(entry: entry)
        }
        .configurationDisplayName("Daily Streak")
        .description("Your streak, and whether today's reward is claimed.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct StreakEntry: TimelineEntry {
    let date: Date
    let snapshot: StreakSnapshot?
}

struct StreakProvider: TimelineProvider {
    func placeholder(in context: Context) -> StreakEntry {
        StreakEntry(date: Date(), snapshot: .sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (StreakEntry) -> Void) {
        completion(StreakEntry(date: Date(), snapshot: StreakSnapshot.load() ?? (context.isPreview ? .sample : nil)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StreakEntry>) -> Void) {
        let snapshot = StreakSnapshot.load()
        let now = Date()
        let dates = [now] + (snapshot?.changes(after: now) ?? [])
        completion(Timeline(entries: dates.map { StreakEntry(date: $0, snapshot: snapshot) }, policy: .never))
    }
}

struct StreakWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StreakEntry

    private var state: StreakSnapshot.State? { entry.snapshot?.state(at: entry.date) }
    private var streak: Int { entry.snapshot?.streak(at: entry.date) ?? 0 }
    private var days: String { String(localized: "\(streak) Days") }

    private var status: String {
        switch state {
        case .claimed: String(localized: "Claimed today")
        case .due: String(localized: "Claim \(entry.snapshot?.reward ?? 0) peppers")
        case .lapsed: String(localized: "Claim today's reward")
        case nil: String(localized: "Open the app")
        }
    }

    private var canClaim: Bool { state == .due || state == .lapsed }

    private var icon: String { state == .claimed ? "checkmark.circle.fill" : "flame.fill" }

    private var spoken: String {
        entry.snapshot == nil ? String(localized: "Daily streak. Open the app") : String(localized: "Daily streak, \(days). \(status)")
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular: circular
            case .accessoryRectangular: rectangular
            case .accessoryInline: Label(entry.snapshot == nil ? status : "\(days), \(status)", systemImage: icon)
            default: small
            }
        }
        .accessibilityElement(children: canClaim && family == .systemSmall ? .contain : .ignore)
        .accessibilityLabel(spoken)
        .widgetURL(GamesSnapshot.homeURL)
    }

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: icon)
                    .font(entry.snapshot == nil ? .title2 : .caption.weight(.semibold))
                    .widgetAccentable()
                if entry.snapshot != nil {
                    Text(streak, format: .number)
                        .font(.brand(.title3, .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .padding(4)
        }
        .containerBackground(.clear, for: .widget)
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            Label("Daily Streak", systemImage: icon)
                .font(.caption.weight(.semibold))
                .widgetAccentable()
            if entry.snapshot != nil {
                Text(days)
                    .font(.brand(.headline, .bold))
            }
            Text(status)
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .containerBackground(.clear, for: .widget)
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 2) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 38, height: 38)
                .background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .accessibilityHidden(true)
            Spacer(minLength: 6)
            Text("Daily Streak")
                .font(.caption2.weight(.bold))
                .textCase(.uppercase)
            if entry.snapshot != nil {
                Text(days)
                    .font(.brand(.title2, .extraBold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            if canClaim {
                Button(intent: ClaimRewardIntent()) {
                    Text(state == .due ? String(localized: "Claim \(entry.snapshot?.reward ?? 0)") : String(localized: "Claim"))
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(.white.opacity(0.25), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(status)
            } else {
                Text(status)
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .containerBackground(for: .widget) { GameBackground(tint: state == .claimed ? 0x0F7A55 : 0xB5382F) }
    }
}

private extension StreakSnapshot {
    static let sample = StreakSnapshot(streak: 5, reward: 10, claimed: false, dueAt: nil, lapsesAt: nil)
}
