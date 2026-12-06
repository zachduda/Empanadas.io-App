import SwiftUI
import UIKit

/// As the card on the site's homepage and dashboard shows it (daily.js there). What it pays and whether today is claimed are the site's (Dashboard.Daily); the claim goes through DashboardModel.claimDaily(app:).
struct DailyRewardCard: View {
    let daily: Dashboard.Daily
    /// When `daily` came, for the countdown to the next day.
    let asOf: Date?
    let isOnline: Bool
    let isClaiming: Bool
    let claim: () -> Void

    @ScaledMetric(relativeTo: .headline) private var badgeSize: CGFloat = 36
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    private var flamesStill: Bool {
        reduceMotion || lowPower || scenePhase != .active || !daily.week.contains(where: \.done)
    }

    private func heat(_ day: Int) -> Double {
        let days = max(daily.streakDays, 1)
        return Double(min(max(day, 1), days)) / Double(days)
    }

    private var cardHeat: Double { daily.streak > 0 ? heat(daily.streak) : 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            TimelineView(.animation(minimumInterval: 1.0 / 24, paused: flamesStill)) { context in
                let time = flamesStill ? nil : context.date.timeIntervalSinceReferenceDate
                HStack(spacing: 6) {
                    ForEach(Array(daily.week.enumerated()), id: \.element.id) { index, day in
                        DayTile(day: day, isBig: day.reward >= daily.streakReward, heat: heat(day.day),
                                phase: Double(index) * 0.7, time: time)
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("This week of your streak")

            VStack(alignment: .leading, spacing: 12) {
                if let hint {
                    Text(hint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                TimelineView(.periodic(from: .now, by: 30)) { context in
                    claimButton(now: context.date)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
            ZStack {
                shape.fill(Color(uiColor: .secondarySystemGroupedBackground))
                shape.fill(EllipticalGradient(colors: [DailyColors.ember.opacity(0.05 + 0.13 * cardHeat), DailyColors.ember.opacity(0)],
                                              center: .topTrailing, startRadiusFraction: 0, endRadiusFraction: 0.8))
                if daily.isOnFire {
                    shape.strokeBorder(DailyColors.ember.opacity(0.35), lineWidth: 1)
                }
            }
            .allowsHitTesting(false)
        }
        .animation(.smooth, value: daily)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "gift.fill")
                .font(.system(size: badgeSize * 0.48, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: badgeSize, height: badgeSize)
                .background(DailyColors.fill, in: RoundedRectangle(cornerRadius: badgeSize * 0.3, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                // At large text sizes the chip goes under the title, which it used to squeeze to "Daily Re...".
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 8) {
                        title
                        Spacer(minLength: 8)
                        streakChip
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        title
                        streakChip
                    }
                }
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var title: some View {
        Text("Daily Reward")
            .font(.brand(.headline, .bold))
            .accessibilityAddTraits(.isHeader)
    }

    /// A whole day went by unclaimed since this answer (a copy kept on disk).
    private var lapsed: Bool { daily.isLapsed(asOf: asOf) }

    private var streakChip: some View {
        let lit = daily.streak > 0 && !lapsed
        return HStack(spacing: 4) {
            Image(systemName: "bolt.fill")
                .imageScale(.small)
            Text(verbatim: streakText)
                .monospacedDigit()
        }
        .font(.caption.weight(.bold))
        .lineLimit(1)
        .foregroundStyle(lit ? DailyColors.ink : Color.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(lit ? DailyColors.ember.opacity(0.14) : Color(uiColor: .tertiarySystemFill), in: Capsule())
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: lit ? "\(daily.streak) day streak" : "No streak yet"))
    }

    private var streakText: String {
        daily.streak > 0 && !lapsed ? "\(daily.streak.formatted())-day streak" : "No streak yet"
    }

    private var subtitle: String {
        if lapsed {
            return "Your streak went out. Light it back up today!"
        }
        if daily.isDueAgain(asOf: asOf) {
            return "A new day! Claim today's \(daily.tomorrow.formatted()) peppers to keep your streak going."
        }
        if daily.claimed {
            return "Today's \(daily.reward.formatted()) peppers are yours. Tomorrow pays \(daily.tomorrow.formatted())."
        }
        if daily.streak > 0 {
            return "Claim today's \(daily.reward.formatted()) peppers to keep your \(daily.streak.formatted())-day streak alive."
        }
        if daily.total > 0 {
            return "Your streak went out. Light it back up today!"
        }
        return "Today's reward is \(daily.reward.formatted()) peppers. Come back every day to build your streak."
    }

    private var hint: String? {
        let left = daily.streakDays - daily.day
        let reward = daily.streakReward.formatted()
        var out: String
        if daily.day >= daily.streakDays {
            out = "You're on fire! Keep the streak going for \(reward) peppers every day."
        } else if left == 1 {
            out = "Tomorrow is day \(daily.streakDays): \(reward) peppers, and every day after it!"
        } else {
            out = "Reach day \(daily.streakDays) for \(reward) peppers every day. \(left) days to go."
        }
        if daily.best > daily.streak {
            out += " Your best streak: \(daily.best.formatted()) days."
        }
        // It is midnight in New York for everyone: said in the player's own time.
        if let at = daily.resetsAt(asOf: asOf) {
            out += " A new day starts at \(at.formatted(date: .omitted, time: .shortened)) your time."
        }
        return out
    }

    @ViewBuilder
    private func claimButton(now: Date) -> some View {
        let dueAgain = daily.isDueAgain(asOf: asOf, now: now)
        if daily.claimed && !dueAgain {
            Label(nextRewardText(now: now), systemImage: "clock")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        } else {
            let amount = lapsed ? daily.baseReward : dueAgain ? daily.tomorrow : daily.reward
            Button(action: claim) {
                HStack(spacing: 8) {
                    if isClaiming {
                        ProgressView().tint(.white)
                    }
                    Text(isClaiming ? "Claiming..." : "Claim \(amount.formatted()) Peppers")
                }
                .font(.body.weight(.bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(DailyColors.button, in: Capsule())
                .contentShape(Capsule())
                .opacity(isOnline ? 1 : 0.6)
            }
            .buttonStyle(.plain)
            .disabled(isClaiming || !isOnline)
            .accessibilityHint(isOnline ? "Adds \(amount) peppers to your account" : "Needs a connection")
        }
    }

    private func nextRewardText(now: Date) -> String {
        guard let at = daily.nextRewardAt(asOf: asOf) else { return "Claimed today" }
        let seconds = max(0, Int(at.timeIntervalSince(now)))
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        if hours > 0 { return "Next reward in \(hours)h \(minutes)m" }
        if minutes > 0 { return "Next reward in \(minutes)m" }
        return "Next reward in less than a minute"
    }
}

private struct DayTile: View {
    let day: Dashboard.Daily.Day
    let isBig: Bool
    let heat: Double
    let phase: Double
    var time: Double?
    @ScaledMetric(relativeTo: .caption2) private var flameScale: CGFloat = 1

    var body: some View {
        VStack(spacing: 6) {
            Text(day.today ? "Today" : "Day \(day.day)")
                .font(.caption2.weight(day.today ? .bold : .semibold))
                .foregroundStyle(day.today ? DailyColors.ink : Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .allowsTightening(true)
            FlameView(lit: day.done, size: (13 + 13 * heat) * flameScale, heat: heat, phase: phase, time: time)
                .frame(height: 30 * flameScale)
            Text(day.reward, format: .number)
                .font(.caption.weight(.heavy))
                .monospacedDigit()
                .foregroundStyle(isBig ? DailyColors.gold : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 3)
        .frame(maxWidth: .infinity)
        .background {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            shape.fill(day.done ? DailyColors.ember.opacity(0.12) : Color(uiColor: .tertiarySystemFill))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(day.today ? DailyColors.ember : (day.done ? DailyColors.ember.opacity(0.32) : Color.clear),
                              lineWidth: day.today ? 2 : 1)
        }
        .overlay(alignment: .topTrailing) {
            if day.done {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption2.weight(.bold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, DailyColors.ink)
                    .offset(x: 4, y: -4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Day \(day.day), \(day.reward) peppers" + (day.done ? ", claimed" : day.today ? ", today" : ""))
    }
}

/// Still when `time` is nil (the card's clock is paused).
struct FlameView: View {
    let lit: Bool
    var size: CGFloat
    var heat: Double = 0.5
    var phase: Double = 0
    var time: Double?

    var body: some View {
        Group {
            if lit, let time {
                let t = time * (0.7 + 0.6 * heat) + phase
                flame
                    .scaleEffect(x: 1 + 0.04 * amp * sin(t * 7.1), y: 1 + 0.06 * amp * sin(t * 5.3 + 1), anchor: .bottom)
                    .rotationEffect(.degrees(2.5 * amp * sin(t * 4.1)), anchor: .bottom)
            } else {
                flame
            }
        }
        .accessibilityHidden(true)
    }

    private var amp: Double { 0.4 + 1.2 * heat }

    private var flame: some View {
        Image(systemName: "flame.fill")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(lit ? AnyShapeStyle(Self.fire) : AnyShapeStyle(Color(uiColor: .tertiaryLabel)))
            .shadow(color: lit ? Color(hex: 0xFFAA00).opacity(0.35 + 0.4 * heat) : .clear, radius: size * (0.12 + 0.22 * heat))
            .symbolEffect(.bounce.up, options: .speed(1.3), value: lit)
    }

    private static var fire: LinearGradient {
        LinearGradient(colors: [Color(hex: 0xFFE35C), Color(hex: 0xFF8A00), Color(hex: 0xFF3D00)],
                       startPoint: .bottom, endPoint: .top)
    }
}

enum DailyColors {
    static let ember = Color(hex: 0xFF7A2F)
    static var fill: LinearGradient {
        LinearGradient(colors: [Color(hex: 0xFF9A42), Color(hex: 0xFF5F36)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    /// Deep enough for its white words (4.6:1 and up).
    static var button: LinearGradient {
        LinearGradient(colors: [Color(hex: 0xD0450F), Color(hex: 0xB23409)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    static let ink = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0xFF / 255, green: 0xB3 / 255, blue: 0x7A / 255, alpha: 1)
        : UIColor(red: 0xC2 / 255, green: 0x41 / 255, blue: 0x0C / 255, alpha: 1) })
    static let gold = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0xFF / 255, green: 0xC8 / 255, blue: 0x61 / 255, alpha: 1)
        : UIColor(red: 0x8A / 255, green: 0x5A / 255, blue: 0x00 / 255, alpha: 1) })
}
