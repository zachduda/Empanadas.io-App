import SwiftUI

enum LaunchPhase {
    case playing
    case leaving
    case done
}

struct LaunchAnimation: View {
    @MainActor static var hasPlayed = false

    @Binding var phase: LaunchPhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start: Date?
    @State private var leaveAt: TimeInterval?

    var body: some View {
        TimelineView(.animation) { context in
            LaunchScene(elapsed: start.map { context.date.timeIntervalSince($0) } ?? 0,
                        leaveAt: leaveAt ?? LaunchTiming.leave(reduceMotion: reduceMotion),
                        reduceMotion: reduceMotion)
        }
        .contentShape(Rectangle())
        .onTapGesture { skip() }
        .accessibilityHidden(true)
        .task(id: leaveAt) {
            let start = self.start ?? Date()
            if self.start == nil { self.start = start }
            let leave = leaveAt ?? LaunchTiming.leave(reduceMotion: reduceMotion)
            let exit = LaunchTiming.exit
            try? await Task.sleep(for: .seconds(max(0, leave - Date().timeIntervalSince(start))))
            guard !Task.isCancelled else { return }
            phase = .leaving
            Haptics.play("medium")
            try? await Task.sleep(for: .seconds(exit))
            guard !Task.isCancelled else { return }
            phase = .done
        }
    }

    private func skip() {
        guard let start, phase == .playing else { return }
        leaveAt = Date().timeIntervalSince(start)
    }
}

/// Seconds from the start.
enum LaunchTiming {
    static let name: TimeInterval = 0.4
    static let nameDuration: TimeInterval = 0.6

    /// When it all starts to fade into the app.
    static func leave(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? 0.9 : played
    }

    /// What a LaunchScene drawn by itself goes by (the screenshot tests' frames).
    static let played: TimeInterval = 1.15

    static let exit: TimeInterval = 0.25
}

/// Drawn from the time alone, so the animation can be stepped through (the screenshot tests draw it part way).
struct LaunchScene: View {
    let elapsed: TimeInterval
    var leaveAt: TimeInterval = LaunchTiming.played
    var reduceMotion = false

    /// As wide as the welcome screen's (220 points) on a large screen, and half the screen's width on a phone. LaunchLogo is 607 by 407.
    static func logoSize(in screen: CGSize) -> CGSize {
        let width = min(220, screen.width * 0.5)
        return CGSize(width: width, height: width * 407 / 607)
    }

    /// The desktop splash's curve, cubic-bezier(.2, .8, .2, 1).
    private static let settle = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.2, y: 0.8),
                                                 endControlPoint: UnitPoint(x: 0.2, y: 1))
    /// cubic-bezier(.34, 1.4, .64, 1): goes a little past and settles back.
    private static let pop = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.34, y: 1.4),
                                              endControlPoint: UnitPoint(x: 0.64, y: 1))
    private static let rise: TimeInterval = 0.55
    private static let landing: TimeInterval = 0.3

    private struct Spark {
        let angle: Double
        let reach: CGFloat
        let delay: TimeInterval
        let size: CGFloat
        let gold: Bool
    }

    private static let sparks: [Spark] = [
        Spark(angle: -100, reach: 0.52, delay: 0.04, size: 10, gold: true),
        Spark(angle: -62, reach: 0.60, delay: 0.035, size: 8, gold: false),
        Spark(angle: -28, reach: 0.54, delay: 0.05, size: 12, gold: true),
        Spark(angle: -12, reach: 0.66, delay: 0.03, size: 9, gold: false),
        Spark(angle: -168, reach: 0.56, delay: 0.08, size: 8, gold: true),
        Spark(angle: -140, reach: 0.62, delay: 0.10, size: 6, gold: false),
        Spark(angle: -82, reach: 0.70, delay: 0.13, size: 6, gold: true),
    ]

    private static let sparkLife: TimeInterval = 0.85
    
    private func progress(_ start: TimeInterval, _ duration: TimeInterval, _ curve: UnitCurve = .linear) -> Double {
        let linear = min(max((elapsed - start) / duration, 0), 1)
        return curve.value(at: linear)
    }

    var body: some View {
        let leaving = progress(leaveAt, LaunchTiming.exit, .easeIn)

        GeometryReader { proxy in
            ZStack {
                Color("Brand")
                RadialGradient(colors: [Color(hex: 0x2C2CB4), Color("Brand")], center: UnitPoint(x: 0.5, y: 0.42),
                               startRadius: 0, endRadius: max(proxy.size.width, proxy.size.height) * 0.55)
                    .opacity(progress(0, 0.4))

                VStack(spacing: 95) {
                    mark(in: proxy.size)
                    title
                }
                .scaleEffect(1 + 0.03 * leaving)
            }
        }
        .ignoresSafeArea()
        .opacity(1 - leaving)
    }

    // MARK: - The logo

    private func mark(in screen: CGSize) -> some View {
        let logo = Self.logoSize(in: screen)
        let shown = reduceMotion ? 1 : progress(0, Self.rise, Self.pop)
        let opacity = reduceMotion ? progress(0.05, 0.35, .easeOut) : progress(0, 0.15)

        return ZStack {
            glow(logo)
            Image("LaunchLogo")
                .resizable()
                .scaledToFit()
                .fixedSize()
                .scaleEffect(0.7 + 0.3 * shown)
                .offset(y: 90 * (1 - shown))
                .opacity(opacity)

            if !reduceMotion {
                ForEach(Self.sparks.indices, id: \.self) { index in
                    spark(Self.sparks[index], logo: logo)
                }
            }
        }
        .frame(width: logo.width, height: logo.height)
    }

    private func glow(_ logo: CGSize) -> some View {
        let gold = Color(hex: 0xFFC83D)

        return Ellipse()
            .fill(RadialGradient(stops: [
                .init(color: gold.opacity(0.9), location: 0),
                .init(color: gold.opacity(0.2), location: 0.38),
                .init(color: gold.opacity(0.005), location: 0.66),
            ], center: .center, startRadius: 0, endRadius: logo.width))
            .frame(width: logo.width * 1.9, height: logo.height * 1.9)
            .opacity(progress(0.1, 0.5, .easeOut))
    }

    private func spark(_ spark: Spark, logo: CGSize) -> some View {
        let age = elapsed - Self.landing - spark.delay
        let life = min(max(age / Self.sparkLife, 0), 1)
        let out = spark.reach * logo.width * CGFloat(UnitCurve.easeOut.value(at: life))
        let radians = spark.angle * Double.pi / 180
        let opacity = age < 0 ? 0 : min(age / 0.1, 1) * (1 - life)
        let size = spark.size * (1 - 0.5 * CGFloat(life))

        return Circle()
            .fill(spark.gold ? Color(hex: 0xFFE08A) : .white)
            .frame(width: size, height: size)
            .offset(x: CGFloat(cos(radians)) * out,
                    y: CGFloat(sin(radians)) * out - 10 * CGFloat(life))
            .opacity(opacity)
    }

    private var title: some View {
        let shown = reduceMotion
            ? progress(0.15, 0.35, .easeOut)
            : progress(LaunchTiming.name, LaunchTiming.nameDuration, Self.settle)

        return Text("Empanadas.io")
            .font(.brand(.largeTitle, .extraBold))
            .foregroundStyle(.white)
            .offset(y: reduceMotion ? 0 : 20 * (1 - shown))
            .opacity(shown)
    }
}
