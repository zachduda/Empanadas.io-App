import SwiftUI

extension ServerStatus.Level {
    var title: String {
        switch self {
        case .checking: String(localized: "Checking…")
        case .operational: String(localized: "Server Online")
        case .minor: String(localized: "Possible Outage")
        case .major: String(localized: "Partial Outage")
        case .critical: String(localized: "Website Outage")
        case .unknown: String(localized: "Unknown Status")
        }
    }

    var color: Color {
        switch self {
        case .operational: .green
        case .minor: .yellow
        case .major: .orange
        case .critical: .red
        case .checking, .unknown: .gray
        }
    }

    var isLive: Bool {
        switch self {
        case .operational, .minor, .major, .critical: true
        case .checking, .unknown: false
        }
    }

    var warning: String {
        switch self {
        case .minor:
            String(localized: "You might run into interruptions or issues: We're working on it!")
        case .major:
            String(localized: "Expect to notice interruptions or issues at this time.")
        case .critical:
            String(localized: "We're having issues! Please stand by.")
        case .checking, .operational, .unknown:
            ""
        }
    }
}

/// A dot in the status's colour, and while the answer is live, a ring that keeps pulsing out of it. Still under Reduce Motion and Low Power Mode.
struct StatusDot: View {
    let color: Color
    var pulses = true
    var size: CGFloat = 10
    var reach: CGFloat = 2.6

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @State private var lowPower = PowerMode.isLow

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size * scale, height: size * scale)
            .background {
                if pulses && !reduceMotion && !lowPower {
                    PulseRing(color: color, size: size * scale, reach: reach)
                }
            }
            .task {
                for await _ in PowerMode.changes {
                    lowPower = PowerMode.isLow
                }
            }
            .animation(.easeOut(duration: 0.2), value: color)
            .accessibilityHidden(true)
    }
}

/// One ring every two seconds. Drawn from the clock rather than a repeating animation, so a list row being laid out or brought back on screen never sets it off somewhere it should not be.
private struct PulseRing: View {
    let color: Color
    let size: CGFloat
    let reach: CGFloat

    var body: some View {
        TimelineView(PulseSchedule()) { timeline in
            // A second and a half out, then the pause.
            let elapsed = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2)
            let progress = min(elapsed / 1.5, 1)
            let eased = CGFloat(1 - pow(1 - progress, 3))
            let diameter = size * (1 + (reach - 1) * eased)
            Circle()
                .fill(color.opacity(0.18))
                .overlay { Circle().strokeBorder(color, lineWidth: 1.25) }
                .frame(width: diameter, height: diameter)
                .opacity(0.85 * (1 - progress))
        }
        .allowsHitTesting(false)
    }
}

/// 30 frames a second while the ring is out, none in the pause, rather than every frame the screen can draw (120 on ProMotion).
private struct PulseSchedule: TimelineSchedule {
    static let cycle: TimeInterval = 2
    static let travel: TimeInterval = 1.5
    static let step: TimeInterval = 1.0 / 30

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        Entries(date: startDate, lowFrequency: mode == .lowFrequency)
    }

    struct Entries: Sequence, IteratorProtocol {
        var date: Date
        let lowFrequency: Bool

        mutating func next() -> Date? {
            let now = date.timeIntervalSinceReferenceDate
            let start = now - now.truncatingRemainder(dividingBy: PulseSchedule.cycle)
            let elapsed = now - start
            let after: TimeInterval
            if lowFrequency || elapsed >= PulseSchedule.travel {
                after = start + PulseSchedule.cycle
            } else {
                after = Swift.min(now + PulseSchedule.step, start + PulseSchedule.travel)
            }
            let current = date
            date = Date(timeIntervalSinceReferenceDate: after)
            return current
        }
    }
}

/// A card over the app rather than a sheet or an alert, so it never fights one for the screen: it waits until nothing else is up (RootView), and once dismissed stays away until things get worse, or are fixed and go wrong again (ServerStatus.dismissAlert).
struct ServerStatusAlert: View {
    let level: ServerStatus.Level?
    let viewStatusPage: () -> Void
    let dismiss: () -> Void

    var body: some View {
        ZStack {
            if level != nil {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture(perform: dismiss)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
            if let level {
                // Too tall for the window (a phone on its side, a large text size): the same card, scrolling.
                ViewThatFits(in: .vertical) {
                    card(level)
                    ScrollView { card(level) }
                        .scrollBounceBehavior(.basedOnSize)
                }
                .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35, bounce: 0.25), value: level)
        .allowsHitTesting(level != nil)
        .onChange(of: level != nil) { _, showing in
            guard showing else { return }
            Haptics.play("warning")
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
    }

    private func card(_ level: ServerStatus.Level) -> some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(level.color.opacity(0.16))
                    .scaledSquare(60, relativeTo: .title3)
                StatusDot(color: level.color, size: 18, reach: 3.1)
            }
            .padding(.top, 4)

            VStack(spacing: 6) {
                Text(level.title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(Color.primary)
                Text(level.warning)
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)

            VStack(spacing: 10) {
                Button(action: viewStatusPage) {
                    Text("View Status Page")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button(action: dismiss) {
                    Text("Dismiss")
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(Color.primary)
                }
                .buttonStyle(.bordered)
                .tint(.gray)
            }
            .controlSize(.large)
            .padding(.top, 4)
        }
        .padding(22)
        .frame(maxWidth: 340)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 28, style: .continuous))
        .overlay {
            // An edge, so the card stands off the dimmed app in dark mode.
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08))
        }
        .shadow(color: .black.opacity(0.22), radius: 24, y: 8)
        .padding(16)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, dismiss)
    }
}
