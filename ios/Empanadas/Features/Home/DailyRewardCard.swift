import SwiftUI
import UIKit

/// As the card on the site's homepage and dashboard shows it (daily.js there). What it pays and whether today is claimed are the site's (Dashboard.Daily); the claim goes through DashboardModel.claimDaily(app:).
struct DailyRewardCard: View {
    let daily: Dashboard.Daily
    /// When `daily` came, for the countdown to the next day.
    let asOf: Date?
    let isOnline: Bool
    let isClaiming: Bool
    var isCovered = false
    let claim: () -> Void

    @ScaledMetric(relativeTo: .headline) private var badgeSize: CGFloat = 36
    @ScaledMetric(relativeTo: .caption) private var chipFlame: CGFloat = 14
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var lowPower = PowerMode.isLow
    @State private var shower: Date?
    @State private var claims = 0
    @State private var isScrolledAway = false

    /// Still in demo mode too: the UI tests wait for the app to go idle.
    private var calm: Bool { reduceMotion || lowPower || scenePhase != .active || DemoLaunch.isActive }

    /// The flames redraw 30 times a second: not while nobody can see them.
    private var hidden: Bool { isCovered || isScrolledAway }

    private var flamesStill: Bool {
        calm || hidden || !daily.week.contains { $0.done || $0.today }
    }

    private func heat(_ day: Int) -> Double {
        let days = max(daily.streakDays, 1)
        return Double(min(max(day, 1), days)) / Double(days)
    }

    private func streak(_ now: Date) -> Int { daily.isLapsed(asOf: asOf, now: now) ? 0 : daily.streak }

    private func cardHeat(_ now: Date) -> Double { streak(now) > 0 ? heat(streak(now)) : 0 }

    var body: some View {
        // The day can turn over with the card on screen.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            card(now: context.date)
        }
    }

    private func card(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            header(now: now)

            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: flamesStill)) { context in
                let time = flamesStill ? nil : context.date.timeIntervalSinceReferenceDate
                HStack(spacing: 6) {
                    ForEach(Array(daily.shownDays().enumerated()), id: \.element.id) { index, day in
                        DayTile(day: day, isBig: day.reward >= daily.streakReward, heat: heat(day.day),
                                phase: Double(index) * 0.7, time: day.done || day.today ? time : nil)
                    }
                }
            }
            .task {
                for await _ in PowerMode.changes {
                    lowPower = PowerMode.isLow
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("This week of your streak")

            VStack(alignment: .leading, spacing: 12) {
                Text(hint(now: now))
                    .font(.footnote)
                    .foregroundStyle(Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                claimButton(now: now)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
            ZStack {
                shape.fill(Color(uiColor: .secondarySystemGroupedBackground))
                shape.fill(EllipticalGradient(colors: [DailyColors.ember.opacity(0.05 + 0.13 * cardHeat(now)), DailyColors.ember.opacity(0)],
                                              center: .topTrailing, startRadiusFraction: 0, endRadiusFraction: 0.8))
                if daily.isOnFire, streak(now) > 0 {
                    shape.strokeBorder(DailyColors.ember.opacity(0.35), lineWidth: 1)
                }
            }
            .allowsHitTesting(false)
        }
        .overlay {
            if let shower {
                EmberShower(start: shower)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .animation(.smooth, value: daily)
        .modifier(ScrollVisibility(isScrolledAway: $isScrolledAway))
        .onChange(of: daily) { was, now in
            // Past midnight with the card open, `was` is yesterday's claim.
            guard isClaiming, now.claimed, !was.claimed || now.total > was.total else { return }
            claims += 1
            if !calm { shower = .now }
        }
        .task(id: shower) {
            guard shower != nil else { return }
            do { try await Task.sleep(for: .seconds(2.4)) } catch { return }
            shower = nil
        }
    }

    private func header(now: Date) -> some View {
        RowOrStack(alignment: .top, spacing: 12, stacked: 10) {
            Image(systemName: "gift.fill")
                .font(.system(size: badgeSize * 0.48, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: badgeSize, height: badgeSize)
                .symbolEffect(.bounce, value: claims)
                .background(DailyColors.fill, in: RoundedRectangle(cornerRadius: badgeSize * 0.3, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                // At large text sizes the chip goes under the title, which it used to squeeze to "Daily Re...".
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 8) {
                        title
                        Spacer(minLength: 8)
                        streakChip(now: now)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        title
                        streakChip(now: now)
                    }
                }
                Text(subtitle(now: now))
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var title: some View {
        Text("Daily Reward")
            .font(.brand(.headline, .bold))
            .accessibilityAddTraits(.isHeader)
    }

    private func streakChip(now: Date) -> some View {
        let lit = streak(now) > 0
        return HStack(spacing: 4) {
            let still = calm || hidden || !lit
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still)) { context in
                FlameView(lit: lit, size: chipFlame, heat: max(cardHeat(now), 0.3), phase: 2.1,
                          time: still ? nil : context.date.timeIntervalSinceReferenceDate, sparks: false)
            }
            .frame(width: chipFlame * 0.8, height: chipFlame)
            Text(lit ? String(localized: "\(daily.streak)-Day Streak") : String(localized: "No Streak Yet"))
                .monospacedDigit()
        }
        .font(.caption.weight(.bold))
        .oneLineUntilLargeText(2, scale: 0.5)
        .foregroundStyle(lit ? DailyColors.ink : Palette.secondaryText)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(lit ? DailyColors.ember.opacity(0.14) : Color(uiColor: .tertiarySystemFill), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(lit ? String(localized: "\(daily.streak) day streak") : String(localized: "No Streak Yet")))
    }

    private func subtitle(now: Date) -> String {
        if daily.isLapsed(asOf: asOf, now: now) {
            return String(localized: "You missed a day, so your streak slipped back. Claim today's peppers to build it up again.")
        }
        if daily.isDueAgain(asOf: asOf, now: now) {
            return String(localized: "A new day! Claim today's \(daily.tomorrow.formatted()) peppers to keep your streak going.")
        }
        if daily.claimed {
            return String(localized: "Today's \(daily.reward.formatted()) peppers are yours. Tomorrow pays \(daily.tomorrow.formatted()).")
        }
        if daily.streak > 0 {
            return String(localized: "Claim today's \(daily.reward.formatted()) peppers to keep your \(daily.streak)\u{2011}day streak alive.")
        }
        if daily.total > 0 {
            return String(localized: "Your streak went out. Light it back up today!")
        }
        return String(localized: "Today's reward is \(daily.reward.formatted()) peppers. Come back every day to build your streak.")
    }

    private func hint(now: Date) -> String {
        let day = daily.currentDay(asOf: asOf, now: now)
        let left = daily.streakDays - day
        let reward = daily.streakReward.formatted()
        var out: String
        if day >= daily.streakDays {
            out = String(localized: "You're on fire! Keep the streak going for \(reward) peppers every day.")
        } else if left == 1 {
            out = String(localized: "Tomorrow is day \(daily.streakDays): \(reward) peppers, and every day after it!")
        } else {
            out = String(localized: "Reach day \(daily.streakDays) for \(reward) peppers every day. \(left) days to go.")
        }
        if daily.best > streak(now) {
            out += " " + String(localized: "Your best streak: \(daily.best) days.")
        }
        // It is midnight in New York for everyone: said in the player's own time.
        if let at = daily.resetsAt(asOf: asOf) {
            out += " " + String(localized: "A new day starts at \(at.formatted(date: .omitted, time: .shortened)) your time.")
        }
        return out
    }

    @ViewBuilder
    private func claimButton(now: Date) -> some View {
        let dueAgain = daily.isDueAgain(asOf: asOf, now: now)
        if daily.claimed && !dueAgain {
            Label(nextRewardText(now: now), systemImage: "clock")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.secondaryText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        } else {
            let lapsed = daily.isLapsed(asOf: asOf, now: now)
            let amount = (dueAgain ? daily.tomorrow : daily.reward).formatted()
            Button(action: claim) {
                HStack(spacing: 8) {
                    if isClaiming {
                        ProgressView().tint(.white)
                    }
                    Text(isClaiming ? String(localized: "Claiming…") : lapsed ? String(localized: "Claim Today's Peppers") : String(localized: "Claim \(amount) Peppers"))
                }
                .font(.body.weight(.bold))
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(DailyColors.button, in: Capsule())
                .contentShape(Capsule())
                .opacity(isOnline ? 1 : 0.6)
            }
            .buttonStyle(.plain)
            .disabled(isClaiming || !isOnline)
            .accessibilityHint(!isOnline ? String(localized: "Needs a connection") : lapsed ? String(localized: "Adds today's peppers to your account") : String(localized: "Adds \(amount) peppers to your account"))
        }
    }

    private func nextRewardText(now: Date) -> String {
        guard let at = daily.nextRewardAt(asOf: asOf) else { return String(localized: "Claimed Today") }
        let seconds = max(0, Int(at.timeIntervalSince(now)))
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        if hours > 0 { return String(localized: "Next reward in \(hours)h \(minutes)m") }
        if minutes > 0 { return String(localized: "Next reward in \(minutes)m") }
        return String(localized: "Next reward in less than a minute")
    }
}

private struct DayTile: View {
    let day: Dashboard.Daily.Day
    let isBig: Bool
    let heat: Double
    let phase: Double
    var time: Double?
    @ScaledMetric(relativeTo: .caption2) private var textScale: CGFloat = 1

    var body: some View {
        // No wider than the tile, which doesn't grow with the text.
        let flameScale = min(textScale, 1.8)
        VStack(spacing: 6) {
            Text(day.today ? String(localized: "Today") : String(localized: "Day \(day.day)"))
                .font(.caption2.weight(day.today ? .bold : .semibold))
                .foregroundStyle(day.today ? DailyColors.ink : Palette.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .allowsTightening(true)
            FlameView(lit: day.done, size: (13 + 13 * heat) * flameScale, heat: heat, phase: phase, time: time,
                      smolders: day.today && !day.done)
                .frame(height: 38 * flameScale)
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
            if day.done {
                shape.fill(LinearGradient(colors: [DailyColors.ember.opacity(0.06), DailyColors.ember.opacity(0.16 + 0.08 * heat)],
                                          startPoint: .top, endPoint: .bottom))
            } else {
                shape.fill(Color(uiColor: .tertiarySystemFill))
            }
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
                    // Larger, it covers the day.
                    .dynamicTypeSize(...DynamicTypeSize.large)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, DailyColors.ink)
                    .offset(x: 4, y: -5)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Day \(day.day), \(day.reward) peppers") + (day.done ? ", " + String(localized: "claimed") : day.today ? ", " + String(localized: "today") : ""))
    }
}

/// A round flame like the site's, with tongues and embers; grey when unlit, smoking when `smolders`. Still when `time` is nil.
struct FlameView: View {
    let lit: Bool
    var size: CGFloat
    var heat: Double = 0.5
    var phase: Double = 0
    var time: Double?
    var smolders = false
    /// Embers, glow and the burst on lighting.
    var sparks = true

    @State private var litAt: Double?

    var body: some View {
        Canvas { context, canvas in
            draw(&context, in: canvas)
        }
        .padding(-overflow)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: lit) { was, now in
            litAt = now && !was && time != nil ? Date.timeIntervalSinceReferenceDate : nil
        }
    }

    private var overflow: CGFloat { size * (sparks ? 0.5 : 0.25) }

    private func draw(_ context: inout GraphicsContext, in canvas: CGSize) {
        let r = size * 0.4
        let cx = canvas.width / 2
        let base = canvas.height - overflow - 1
        let cy = base - r
        let h = CGFloat(heat)
        let moving = lit && time != nil
        let m: CGFloat = moving ? 1 : 0
        let clock = CGFloat(time ?? 0)
        let t = clock * (0.8 + 0.5 * h) + CGFloat(phase)
        let amp = 0.4 + h

        let wave = 0.6 * sin(t * 3.1) + 0.4 * sin(t * 7.7 + 1.3)
        let sway = r * m * 0.22 * amp * wave
        let jitter = 0.6 * sin(t * 5.3 + 0.7) + 0.4 * sin(t * 11.9)
        let flick = 1 + m * 0.1 * amp * jitter
        let tip = CGPoint(x: cx + sway, y: cy - size * 0.66 * flick)
        let ceiling = overflow + 2

        guard lit else {
            let grey = Color(uiColor: .tertiaryLabel)
            context.drawLayer { layer in
                var outline = Fire.drop(cx: cx, cy: cy, r: r, tip: tip)
                outline.addPath(tongue(-1, reach: 0.45, cx: cx, cy: cy, r: r))
                outline.addPath(tongue(1, reach: 0.45, cx: cx, cy: cy, r: r))
                layer.fill(outline, with: .color(grey))
                layer.blendMode = .destinationOut
                layer.opacity = 0.45
                let coreY = cy + r * 0.3
                layer.fill(Fire.drop(cx: cx, cy: coreY, r: r * 0.5, tip: CGPoint(x: cx + sway * 0.4, y: coreY - r * 0.95)),
                           with: .color(.black))
            }
            if smolders, time != nil {
                let smoke = Color(uiColor: .secondaryLabel)
                for i in 0..<3 {
                    let life = Fire.fract(clock / 2.8 + CGFloat(i) / 3)
                    let start = tip.y - 1
                    let y = start - (start - ceiling) * life
                    let x = cx + sin(life * 5 + CGFloat(i) * 2) * r * 0.4 * life
                    var puff = context
                    let fade = sin(life * .pi) * (1 - life * 0.5)
                    puff.opacity = Double(0.55 * fade)
                    puff.fill(Fire.circle(CGPoint(x: x, y: y), r * (0.16 + 0.34 * life)), with: .color(smoke))
                }
            }
            return
        }

        if sparks {
            let pulse = 1 + m * 0.12 * sin(t * 6.7)
            let glowR = r * (1.8 + 0.9 * h)
            let center = CGPoint(x: cx, y: cy - r * 0.2)
            let strength = Double((0.22 + 0.28 * h) * pulse)
            let gradient = Gradient(colors: [Fire.glow.opacity(strength), Fire.glow.opacity(0)])
            context.fill(Fire.circle(center, glowR),
                         with: .radialGradient(gradient, center: center, startRadius: 0, endRadius: glowR))
        }

        var flame = context
        if let litAt, let time {
            let p = CGFloat(max(0, time - litAt) / 0.9)
            if p < 1 {
                let rest = 1 - p
                let pop = max(0.01, 1 - rest * rest * rest * cos(p * 9))
                flame.translateBy(x: cx, y: base)
                flame.scaleBy(x: pop, y: pop)
                flame.translateBy(x: -cx, y: -base)
                if sparks {
                    burst(&context, progress: p, center: CGPoint(x: cx, y: cy - r * 0.3), r: r)
                }
            }
        }

        let outer = GraphicsContext.Shading.linearGradient(Fire.outer, startPoint: CGPoint(x: cx, y: cy + r),
                                                           endPoint: CGPoint(x: cx, y: tip.y))
        for (i, side) in [CGFloat(-1), 1].enumerated() {
            // Both sides stay lit around the same reach, each wavering on its own beat.
            let speed = clock * (1.6 + 0.8 * h) + CGFloat(phase)
            let v = 0.45 + m * 0.2 * amp * sin(speed * (i == 0 ? 1 : 1.13) + CGFloat(i) * 2.1)
            var lick = flame
            lick.opacity = Double(min(1, v * 2))
            lick.fill(tongue(side, reach: v, cx: cx, cy: cy, r: r), with: outer)
        }

        let breath = 1 + m * 0.035 * amp * sin(t * 4.4 + 2)
        let left = 1 + m * 0.06 * amp * sin(t * 6.1)
        let right = 1 + m * 0.06 * amp * sin(t * 5.7 + 1.9)
        flame.fill(Fire.drop(cx: cx, cy: cy, r: r * breath, tip: tip, left: left, right: right), with: outer)

        let coreY = cy + r * 0.3
        let coreFlick = 1 + m * 0.16 * amp * sin(t * 8.3 + 0.4)
        let core = Fire.drop(cx: cx + sway * 0.15, cy: coreY, r: r * 0.5,
                             tip: CGPoint(x: cx + sway * 0.55, y: coreY - r * 0.95 * coreFlick))
        flame.fill(core, with: .linearGradient(Fire.core, startPoint: CGPoint(x: cx, y: cy + r * 0.8),
                                               endPoint: CGPoint(x: cx, y: cy - r)))

        let shine = Path(ellipseIn: CGRect(x: -r * 0.13, y: -r * 0.24, width: r * 0.26, height: r * 0.48))
            .applying(CGAffineTransform(rotationAngle: -0.25)
                .concatenating(CGAffineTransform(translationX: cx - r * 0.5 + sway * 0.1, y: cy - r * 0.1)))
        flame.fill(shine, with: .color(.white.opacity(0.28)))

        guard sparks else { return }
        guard moving else {
            Fire.ember(&context, at: CGPoint(x: cx + r * 0.55, y: tip.y - r * 0.15), radius: max(1.3, r * 0.15), age: 0.2, opacity: 0.85)
            Fire.ember(&context, at: CGPoint(x: cx - r * 0.5, y: tip.y - r * 0.55), radius: max(1.1, r * 0.13), age: 0.6, opacity: 0.75)
            return
        }
        let count = Int((3 + 4 * h).rounded())
        let period = 1.7 / (0.8 + 0.4 * h)
        for i in 0..<count {
            // Evenly spaced up the climb; each trip up takes a new path.
            let run = clock / period + CGFloat(i) / CGFloat(count) + 0.15 * Fire.noise(i, 2) + CGFloat(phase) * 0.13
            let life = Fire.fract(run)
            let seed = i * 31 + Int(run.rounded(.down))
            let x0 = cx + (Fire.noise(seed, 3) - 0.5) * r * 0.8 + sway * 0.6
            let y0 = tip.y + r * 0.15
            let climb = 1 - pow(1 - life, 1.4)
            let y = y0 - (y0 - ceiling) * climb
            let drift = (Fire.noise(seed, 4) - 0.5) * r * 1.8 + sin(life * 6 + CGFloat(seed)) * r * 0.22
            let radius = max(1.5, r * (0.2 + 0.12 * Fire.noise(seed, 5))) * pow(1 - life, 1.1)
            let twinkle = 0.65 + 0.35 * sin(clock * 17 + CGFloat(seed) * 2.3)
            let fade = min(1, life * 6) * (1 - life * life * life) * twinkle
            Fire.ember(&context, at: CGPoint(x: x0 + drift * life, y: y), radius: radius, age: life, opacity: fade)
        }
    }

    private func tongue(_ side: CGFloat, reach v: CGFloat, cx: CGFloat, cy: CGFloat, r: CGFloat) -> Path {
        let tr = r * 0.4
        let tcx = cx + side * r * 0.62
        let tcy = cy + r * 0.1
        return Fire.drop(cx: tcx, cy: tcy, r: tr, tip: CGPoint(x: tcx + side * r * (0.18 + 0.4 * v), y: tcy - tr * (1.2 + 1.4 * v)))
    }

    private func burst(_ context: inout GraphicsContext, progress p: CGFloat, center: CGPoint, r: CGFloat) {
        let eased = 1 - (1 - p) * (1 - p) * (1 - p)
        var ring = context
        ring.opacity = Double(0.55 * (1 - p))
        ring.stroke(Fire.circle(center, size * (0.3 + 0.7 * eased)), with: .color(Fire.glow), lineWidth: max(0.5, 2.5 * (1 - p)))
        for i in 0..<10 {
            let angle = -CGFloat.pi / 2 + (Fire.noise(i, 7) - 0.5) * .pi * 1.7
            let distance = size * (0.45 + 0.55 * Fire.noise(i, 8)) * eased
            let point = CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance)
            Fire.ember(&context, at: point, radius: max(1, r * 0.26) * (1 - p), age: p * 0.8, opacity: 1 - p)
        }
    }
}

/// Whether the card has scrolled out of sight, where iOS can say (18 and later). Before that it counts as in sight.
private struct ScrollVisibility: ViewModifier {
    @Binding var isScrolledAway: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollVisibilityChange(threshold: 0.01) { visible in
                isScrolledAway = !visible
            }
        } else {
            content
        }
    }
}

/// The site's embers across the card after a claim.
private struct EmberShower: View {
    let start: Date

    var body: some View {
        TimelineView(.animation) { timeline in
            let elapsed = CGFloat(timeline.date.timeIntervalSince(start))
            Canvas { context, size in
                for i in 0..<22 {
                    let delay = 0.5 * Fire.noise(i, 11)
                    let life = (elapsed - delay) / (1.4 + 0.4 * Fire.noise(i, 12))
                    guard life > 0, life < 1 else { continue }
                    let x0 = size.width * (0.05 + 0.9 * Fire.noise(i, 13))
                    let y0 = size.height * (0.5 + 0.25 * Fire.noise(i, 14))
                    let eased = 1 - (1 - life) * (1 - life)
                    let rise = (120 + 60 * Fire.noise(i, 16)) * eased
                    let drift = (Fire.noise(i, 15) - 0.5) * 80 * life + sin(life * 7 + CGFloat(i)) * 5
                    Fire.ember(&context, at: CGPoint(x: x0 + drift, y: y0 - rise),
                               radius: (2.6 + 1.8 * Fire.noise(i, 17)) * pow(1 - life, 0.85),
                               age: life, opacity: min(1, life * 8) * (1 - life * life * life))
                }
            }
        }
    }
}

private enum Fire {
    static let glow = Color(hex: 0xFFAA00)

    static var outer: Gradient {
        Gradient(stops: [.init(color: Color(hex: 0xFFD23F), location: 0),
                         .init(color: Color(hex: 0xFF8A00), location: 0.5),
                         .init(color: Color(hex: 0xFF3D00), location: 1)])
    }

    static var core: Gradient {
        Gradient(stops: [.init(color: Color(hex: 0xFFFBE0), location: 0),
                         .init(color: Color(hex: 0xFFE35C), location: 0.6),
                         .init(color: Color(hex: 0xFFC400), location: 1)])
    }

    static func fract(_ x: CGFloat) -> CGFloat { x - x.rounded(.down) }

    /// Stable per ember, so each keeps its path between frames.
    static func noise(_ i: Int, _ salt: Int) -> CGFloat {
        fract(sin(CGFloat(i) * 12.9898 + CGFloat(salt) * 78.233) * 43758.5453)
    }

    static func circle(_ center: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    /// Pale gold when hot (`age` 0), orange, then a deep red as it cools (1).
    static func emberColor(_ age: CGFloat) -> Color {
        let a = Double(min(max(age, 0), 1))
        if a < 0.5 {
            let u = a / 0.5
            return Color(red: 1, green: (236 - 86 * u) / 255, blue: (150 - 120 * u) / 255)
        }
        let u = (a - 0.5) / 0.5
        return Color(red: (255 - 41 * u) / 255, green: (150 - 98 * u) / 255, blue: (30 - 10 * u) / 255)
    }

    /// An orange ember with a hot center that cools away as it ages.
    static func ember(_ context: inout GraphicsContext, at point: CGPoint, radius: CGFloat, age: CGFloat, opacity: CGFloat) {
        guard opacity > 0.01, radius > 0.05 else { return }
        let body = emberColor(0.35 + 0.65 * age)
        let halo = radius * 1.9
        let gradient = Gradient(colors: [body.opacity(Double(0.4 * opacity)), body.opacity(0)])
        context.fill(circle(point, halo),
                     with: .radialGradient(gradient, center: point, startRadius: radius * 0.6, endRadius: halo))
        context.fill(circle(point, radius), with: .color(body.opacity(Double(opacity))))
        let heat = max(0, 1 - age * 1.4)
        guard heat > 0 else { return }
        let center = CGPoint(x: point.x - radius * 0.12, y: point.y - radius * 0.12)
        context.fill(circle(center, radius * 0.55), with: .color(emberColor(0).opacity(Double(opacity * heat))))
    }

    /// A circle of `r` at (`cx`, `cy`) drawn up to a soft point at `tip`.
    static func drop(cx: CGFloat, cy: CGFloat, r: CGFloat, tip: CGPoint, left: CGFloat = 1, right: CGFloat = 1) -> Path {
        let k = r * 0.5523
        let rise = cy - tip.y
        let soft = r * 0.16
        let rl = r * left
        let rr = r * right
        var path = Path()
        path.move(to: tip)
        path.addCurve(to: CGPoint(x: cx + rr, y: cy), control1: CGPoint(x: tip.x + soft, y: tip.y),
                      control2: CGPoint(x: cx + rr, y: cy - rise * 0.5))
        path.addCurve(to: CGPoint(x: cx, y: cy + r), control1: CGPoint(x: cx + rr, y: cy + k),
                      control2: CGPoint(x: cx + k, y: cy + r))
        path.addCurve(to: CGPoint(x: cx - rl, y: cy), control1: CGPoint(x: cx - k, y: cy + r),
                      control2: CGPoint(x: cx - rl, y: cy + k))
        path.addCurve(to: tip, control1: CGPoint(x: cx - rl, y: cy - rise * 0.5),
                      control2: CGPoint(x: tip.x - soft, y: tip.y))
        path.closeSubpath()
        return path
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
        : UIColor(red: 0x9A / 255, green: 0x34 / 255, blue: 0x12 / 255, alpha: 1) })
    static let gold = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0xFF / 255, green: 0xC8 / 255, blue: 0x61 / 255, alpha: 1)
        : UIColor(red: 0x8A / 255, green: 0x5A / 255, blue: 0x00 / 255, alpha: 1) })
}
