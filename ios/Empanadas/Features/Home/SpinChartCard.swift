import Charts
import SwiftUI

/// Lifetime spins over time, or the spins earned each day, with the same colours as the site's Chart.js version (dashboard-v2_2.js).
struct SpinChartCard: View {
    /// Read once here: the body runs on every move of a finger across the chart.
    private let allPoints: [SpinPoint]
    private let manageSaves: (() -> Void)?

    init(history: [Dashboard.SpinDay], manageSaves: (() -> Void)? = nil) {
        allPoints = SpinHistory.points(history)
        self.manageSaves = manageSaves
    }

    enum Mode: String, CaseIterable, Identifiable {
        case total = "Total"
        case daily = "Per Day"

        var title: String {
            switch self {
            case .total: String(localized: "Total")
            case .daily: String(localized: "Per Day")
            }
        }

        var id: Self { self }
    }

    @Environment(\.dynamicTypeSize) private var textSize
    @State private var range: SpinHistory.Range = .month
    @State private var mode: Mode = .total
    @State private var selectedDate: Date?

    var body: some View {
        let all = allPoints
        let now = Date()
        let visible = SpinHistory.points(all, in: range, now: now)

        Card(String(localized: "Spin Progress"), systemImage: "chart.line.uptrend.xyaxis", tint: Palette.chart) {
            if all.count < 2 {
                notEnoughYet
            } else {
                summary(all: all, now: now)

                Picker("Show", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.title).tag($0) }
                }
                .segmentedUntilLargeText()
                .haptic(on: mode)

                if visible.isEmpty {
                    Text("No spins saved \(range.label). Try a longer range.")
                        .font(.subheadline)
                        .foregroundStyle(Palette.secondaryText)
                        .frame(maxWidth: .infinity, minHeight: 200)
                } else {
                    chart(visible)
                        .frame(height: 220)
                        .keepsSidewaysDrags()
                }

                Picker("Range", selection: $range) {
                    ForEach(SpinHistory.Range.allCases) { Text($0.title).tag($0) }
                }
                .segmentedUntilLargeText()
                .haptic(on: range)
            }

            if let manageSaves {
                Divider()
                manageSavesFooter(manageSaves)
            }
        }
        .onChange(of: range) { selectedDate = nil }
        .onChange(of: mode) { selectedDate = nil }
        .onChange(of: scrubbedDay) { old, new in
            guard new != nil else { return }
            Haptics.play(old == nil ? "light" : "selection")
        }
    }

    private var scrubbedDay: Date? {
        guard let selectedDate else { return nil }
        let points = SpinHistory.points(allPoints, in: range, now: Date())
        return points.min { abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate)) }?.date
    }

    // MARK: - Parts

    private var notEnoughYet: some View {
        VStack(spacing: 6) {
            Text("😞 Not Enough Progress, Yet!")
                .font(.headline)
            Text("Keep playing the Spin Game, and over time this shows the spins you've earned. It can take a couple of days to appear.")
                .font(.subheadline)
                .foregroundStyle(Palette.secondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }

    private func manageSavesFooter(_ action: @escaping () -> Void) -> some View {
        let question = Text("Missing or overwrote your progress?")
            .font(.subheadline)
            .foregroundStyle(Palette.secondaryText)
        let button = Button(action: action) {
            Label("Manage Game Data", systemImage: "clock.arrow.circlepath")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.chartText)
        }
        .buttonStyle(.bordered)
        .tint(Palette.chart)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                question.lineLimit(1)
                Spacer(minLength: 0)
                button.fixedSize()
            }
            VStack(alignment: .leading, spacing: 8) {
                question
                button
            }
        }
    }

    private func summary(all: [SpinPoint], now: Date) -> some View {
        let gained = SpinHistory.gained(all, in: range, now: now)
        let stacked = textSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        return layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(all.last?.total ?? 0, format: .number)
                    .font(.brand(.title2, .extraBold))
                    .contentTransition(.numericText())
                Text("Lifetime Spins")
                    .font(.caption)
                    .foregroundStyle(Palette.secondaryText)
            }
            if !stacked { Spacer() }
            VStack(alignment: stacked ? .leading : .trailing, spacing: 2) {
                Text("+\(gained.formatted())")
                    .font(.brand(.headline, .bold))
                    .foregroundStyle(gained > 0 ? Game.flappy.textTint : Palette.secondaryText)
                    .contentTransition(.numericText())
                Text(range.heading)
                    .font(.caption)
                    .foregroundStyle(Palette.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func chart(_ points: [SpinPoint]) -> some View {
        let selected = selectedDate.flatMap { date in
            points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        }
        let baseline = points.map(\.total).min() ?? 0

        return Chart {
            ForEach(points) { point in
                if mode == .total {
                    AreaMark(
                        x: .value("Day", point.date, unit: .day),
                        yStart: .value("Base", baseline),
                        yEnd: .value("Spins", point.total)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(
                        LinearGradient(colors: [Palette.chart.opacity(0.35), Palette.chart.opacity(0.02)],
                                       startPoint: .top, endPoint: .bottom)
                    )
                    LineMark(
                        x: .value("Day", point.date, unit: .day),
                        y: .value("Spins", point.total)
                    )
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .foregroundStyle(Palette.chart)
                } else {
                    BarMark(
                        x: .value("Day", point.date, unit: .day),
                        y: .value("New Spins", point.gained)
                    )
                    .cornerRadius(3)
                    .foregroundStyle(Palette.flappy.gradient)
                }
            }

            if let selected {
                RuleMark(x: .value("Day", selected.date, unit: .day))
                    .foregroundStyle(Color.secondary.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .annotation(position: .top, spacing: 4,
                                overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        callout(for: selected)
                    }
                if mode == .total {
                    PointMark(
                        x: .value("Day", selected.date, unit: .day),
                        y: .value("Spins", selected.total)
                    )
                    .symbolSize(70)
                    .foregroundStyle(Palette.chart)
                }
            }
        }
        .chartYScale(domain: .automatic(includesZero: mode == .daily))
        .chartXSelection(value: $selectedDate)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: textSize > .xLarge ? 2 : 4)) { value in
                AxisGridLine()
                // Centred, the first and last dates run past the plot's edges.
                AxisValueLabel(format: dayFormat,
                               anchor: value.index == 0 ? .topLeading : value.index == value.count - 1 ? .topTrailing : .top)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let number = value.as(Int.self) {
                        Text(number, format: .number.notation(.compactName))
                    }
                }
            }
        }
        // Past this the dates run into each other.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityLabel(mode == .total ? String(localized: "Lifetime spins over time") : String(localized: "Spins earned each day"))
        .animation(.smooth, value: range)
        .animation(.smooth, value: mode)
    }

    private var dayFormat: Date.FormatStyle {
        switch range {
        case .year, .all: Date.FormatStyle.dateTime.month(.abbreviated).year(.twoDigits)
        case .week, .month, .quarter: Date.FormatStyle.dateTime.month(.abbreviated).day()
        }
    }

    private func callout(for point: SpinPoint) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(point.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year()).capitalizedFirst)
                .font(.caption2)
                .foregroundStyle(Palette.secondaryText)
            Text(mode == .total ? point.total : point.gained, format: .number)
                .font(.subheadline.bold().monospacedDigit())
            Text(mode == .total ? String(localized: "total spins") : String(localized: "new spins"))
                .font(.caption2)
                .foregroundStyle(Palette.secondaryText)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
