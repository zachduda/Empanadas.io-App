import SwiftUI

enum GameDataRoute: Hashable {
    case savePoints
}

extension View {
    func gameDataDestinations() -> some View {
        navigationDestination(for: GameDataRoute.self) { _ in
            SavePointsView()
        }
    }
}

/// The site dashboard's dialog of the same name (dashboard-v2_2.js), opened from the Spin Progress card: the save points the site keeps as the Spin Game saves, newest first, each against the account as it is now, and putting the account back to one after asking (RestoreSheet). Drawn as cards on the grouped background like Home: a brand header, the current save as coloured tiles, and each save point with a tinted Restore button and +/- pills for what restoring changes.
struct SavePointsView: View {
    @Environment(AppModel.self) private var model
    @State private var saves = SavePointsModel()
    @State private var picked: SavePoint?

    var body: some View {
        Group {
            if let current = saves.current {
                content(current)
            } else if let error = saves.error, !saves.isLoading {
                loadFailed(error)
            } else {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Manage Game Data")
        .navigationBarTitleDisplayMode(.inline)
        .glassNavigationBar()
        .task { await saves.refresh(app: model) }
        .onChange(of: model.isOnline) { _, online in
            guard online else { return }
            if saves.error != nil { Task { await saves.refresh(app: model) } } else { saves.retryMore() }
        }
        .closesOnNavigation(Binding(get: { picked != nil }, set: { if !$0 { picked = nil } }))
        .sheet(item: $picked) { point in
            RestoreSheet(point: point, now: saves.current ?? SaveStats(), saves: saves)
        }
    }

    private func content(_ current: SaveStats) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                header

                if let error = saves.error, !saves.isLoading {
                    problem(error) { Task { await saves.refresh(app: model) } }
                }

                Card(String(localized: "Your Current Save"), systemImage: "gamecontroller.fill", tint: Palette.spin) {
                    SaveStatsGrid(stats: current)
                }

                sectionTitle(String(localized: "Save Points"), systemImage: "clock.arrow.circlepath")
                    .padding(.top, 4)

                if saves.points.isEmpty {
                    empty
                } else {
                    ForEach(saves.points) { point in
                        SavePointCard(point: point, now: current) { picked = point }
                    }
                    if let error = saves.moreError {
                        problem(error) { saves.retryMore() }
                    } else if saves.hasMore, saves.error == nil {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .task(id: saves.loads) { await saves.loadMore(app: model) }
                    }
                }

                if saves.hasSpinOnly {
                    Label("Spin Only save points are older. Restoring one puts back the Spin Game and leaves the other games and your peppers as they are.",
                          systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(Palette.secondaryText)
                        .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .readableWidth(ReadableWidth.narrow)
        }
        .refreshable {
            await saves.refresh(app: model)
            Haptics.play(saves.error == nil ? "light" : "error")
        }
    }

    private var header: some View {
        RowOrStack(alignment: .top, spacing: 14, stacked: 12) {
            Image(systemName: "externaldrive.fill.badge.timemachine")
                .font(.title2.weight(.semibold))
                .scaledSquare(48, relativeTo: .title2)
                .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Your Progress, Backed Up")
                    .font(.brand(.headline, .bold))
                Text("Every so often we back up your progress, in case something happens. Pick a save point to put your games back the way they were then.")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .waveBanner()
        .accessibilityElement(children: .combine)
    }

    private func sectionTitle(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.title3.bold())
            .foregroundStyle(.primary)
            .padding(.horizontal, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private var empty: some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "hourglass")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .scaledSquare(36)
                    .background(Palette.idle.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("No Save Points Yet")
                        .font(.subheadline.weight(.semibold))
                    Text("They're recorded as you play the Spin Game, about once a day. Check back after your next session.")
                        .font(.subheadline)
                        .foregroundStyle(Palette.secondaryText)
                }
            }
        }
    }

    private func problem(_ error: AccountError, retry: @escaping () -> Void) -> some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: model.isOnline ? "exclamationmark.triangle.fill" : "wifi.slash")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .scaledSquare(36)
                    .background((model.isOnline ? Palette.idle : Color.gray).gradient,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.isOnline ? message(error) : String(localized: "You're offline. Save points load once you're back online."))
                        .font(.subheadline)
                    if model.isOnline {
                        Button("Try Again", action: retry)
                            .font(.subheadline.weight(.semibold))
                            .buttonStyle(.readableProminent)
                            .controlSize(.small)
                    }
                }
            }
        }
    }

    private func loadFailed(_ error: AccountError) -> some View {
        ContentUnavailableView {
            Label(model.isOnline ? String(localized: "Couldn't Load Your Save Points") : String(localized: "You're Offline"),
                  systemImage: model.isOnline ? "exclamationmark.triangle" : "wifi.slash")
        } description: {
            Text(model.isOnline ? message(error) : String(localized: "Save points load once you're back online."))
        } actions: {
            if model.isOnline {
                Button("Try Again") { Task { await saves.refresh(app: model) } }
                    .buttonStyle(.readableProminent)
            }
        }
    }

    private func message(_ error: AccountError) -> String {
        if case .unavailable(let detail) = error {
            return String(localized: "Your save points couldn't be loaded (\(detail)).")
        }
        return error.localizedDescription
    }
}

// MARK: - Look

private extension SaveStat {
    /// None: the pepper.
    var systemImage: String? {
        switch self {
        case .prestige: "crown.fill"
        case .ascensions: "sparkles"
        case .manualSpins: Game.spin.systemImage
        case .peppers: nil
        case .flappyBest: Game.flappy.systemImage
        case .towerBest: Game.tower.systemImage
        case .goopBest: Game.goop.systemImage
        }
    }

    var tint: Color {
        switch self {
        case .prestige: Palette.friends
        case .ascensions: Palette.ascensions
        case .manualSpins: Palette.spin
        case .peppers: Palette.peppers
        case .flappyBest: Palette.flappy
        case .towerBest: Palette.tower
        case .goopBest: Palette.goop
        }
    }
}

/// The palette's own green and red are too pale for small text on white; these keep 4.5:1 in light and dark.
private enum DeltaColor {
    static let gain = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0x4A / 255, green: 0xDE / 255, blue: 0x9A / 255, alpha: 1)
        : UIColor(red: 0x0B / 255, green: 0x74 / 255, blue: 0x4C / 255, alpha: 1) })
    static let loss = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0xFF / 255, green: 0x85 / 255, blue: 0x7A / 255, alpha: 1)
        : UIColor(red: 0xB4 / 255, green: 0x23 / 255, blue: 0x18 / 255, alpha: 1) })
}

private var restoreFill: LinearGradient {
    LinearGradient(colors: [Color(hex: 0x3756E9), Color(hex: 0x4A5BF0)],
                   startPoint: .topLeading, endPoint: .bottomTrailing)
}

// MARK: - Rows

/// Or as the site wrote it if its date can't be read.
private struct SavedWhen {
    let point: SavePoint

    var date: String {
        point.savedAt?.formatted(date: .abbreviated, time: .shortened) ?? point.label
    }

    /// The calendar badge already says the day; adds the year when it isn't this one.
    var title: String {
        guard let saved = point.savedAt else { return point.label }
        let thisYear = Calendar.current.isDate(saved, equalTo: .now, toGranularity: .year)
        return thisYear
            ? saved.formatted(.dateTime.weekday(.wide).hour().minute())
            : saved.formatted(date: .abbreviated, time: .shortened)
    }

    var ago: String {
        point.savedAt?.formatted(.relative(presentation: .named)) ?? point.ago
    }

    var sentence: String {
        ago.isEmpty ? date : "\(date) (\(ago))"
    }
}

private struct SavePointCard: View {
    let point: SavePoint
    let now: SaveStats
    let restore: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Button(action: restore) { card }
            .buttonStyle(PressableCardStyle())
            .disabled(!point.restorable)
            .accessibilityHint(point.restorable ? String(localized: "Shows what restoring it changes") : "")
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                if textSize < .xxxLarge {
                    HStack(spacing: 12) {
                        badge
                        saved
                        Spacer(minLength: 8)
                        action
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        badge
                        saved
                    }
                    action
                }
                VStack(alignment: .leading, spacing: 10) {
                    badge
                    saved
                    action
                }
            }

            if !point.full || !point.restorable {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { tags }
                    VStack(alignment: .leading, spacing: 6) { tags }
                }
            }

            Divider()

            SaveStatsGrid(stats: point.stats, now: now, point: point)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.primary)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var badge: some View {
        CalendarBadge(date: point.savedAt, faded: !point.restorable)
    }

    private var saved: some View {
        let when = SavedWhen(point: point)
        return VStack(alignment: .leading, spacing: 3) {
            WrappingText(when.title.capitalizedFirst)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            if !when.ago.isEmpty {
                WrappingText(when.ago.capitalizedFirst)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Palette.secondaryText)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Saved \(when.sentence)")
    }

    @ViewBuilder private var action: some View {
        if point.restorable {
            Label("Restore", systemImage: "arrow.counterclockwise")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.accentText)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Palette.accentText.opacity(0.14), in: Capsule())
                .fixedSize()
        } else {
            Image(systemName: "lock.fill")
                .font(.subheadline)
                .foregroundStyle(Palette.secondaryText)
                .accessibilityLabel("Can't be restored")
        }
    }

    @ViewBuilder private var tags: some View {
        if !point.full {
            Tag(text: String(localized: "Spin Only"), systemImage: "arrow.triangle.2.circlepath", tint: Game.spin.textTint)
        }
        if !point.restorable {
            Tag(text: String(localized: "Before an Anti-Cheat Reset"), systemImage: "shield.slash.fill", tint: DeltaColor.loss)
        }
    }
}

/// A disabled one stays as it is rather than going grey.
private struct PressableCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

private struct CalendarBadge: View {
    let date: Date?
    var faded = false
    @ScaledMetric(relativeTo: .title3) private var width: CGFloat = 46
    @ScaledMetric(relativeTo: .title3) private var height: CGFloat = 50

    var body: some View {
        VStack(spacing: 0) {
            Text(date?.formatted(.dateTime.month(.abbreviated)).uppercased() ?? "–")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)
                .background(faded ? AnyShapeStyle(Palette.quietBadge) : AnyShapeStyle(restoreFill))
            Text(date?.formatted(.dateTime.day()) ?? "?")
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: width, height: height)
        .background(Color(uiColor: .tertiarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.08)))
        .accessibilityHidden(true)
    }
}

private struct Tag: View {
    let text: String
    var systemImage: String?
    let tint: Color

    var body: some View {
        Label {
            Text(text)
        } icon: {
            if let systemImage { Image(systemName: systemImage) }
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(tint.opacity(0.1), in: Capsule())
    }
}

/// Against the account's now when `now` is given: how much higher or lower, dimmed where restoring `point` would leave it as is. The current save sits on tinted tiles; a save point's numbers don't, so more of the list fits.
private struct SaveStatsGrid: View {
    @Environment(AppModel.self) private var model
    let stats: SaveStats
    var now: SaveStats?
    var point: SavePoint?

    @ScaledMetric(relativeTo: .caption) private var iconSize: CGFloat = 18
    @Environment(\.dynamicTypeSize) private var textSize

    private var tiled: Bool { point == nil }

    var body: some View {
        let columns = textSize.isAccessibilitySize ? 1 : textSize >= .xLarge ? 2 : 3
        let shown: [SaveStat] = [.prestige, .ascensions, .manualSpins, .peppers, .flappyBest, .towerBest]
        Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: tiled ? 10 : 14) {
            ForEach(Array(stride(from: 0, to: shown.count, by: columns)), id: \.self) { start in
                GridRow {
                    ForEach(shown[start..<min(start + columns, shown.count)]) { cell($0) }
                }
            }
            if model.openGames.contains(.goop) {
                GridRow {
                    cell(.goopBest)
                        .gridCellColumns(columns)
                }
            }
        }
    }

    private func cell(_ stat: SaveStat) -> some View {
        let kept = point.map { !$0.changes(stat) } ?? false
        let delta: Int? = (now != nil && !kept) ? (stats[stat] ?? 0) - (now?[stat] ?? 0) : nil

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                if let symbol = stat.systemImage {
                    Image(systemName: symbol)
                        .font(.system(size: iconSize * 0.56, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: iconSize, height: iconSize)
                        .background((kept ? Color.gray : stat.tint).gradient,
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .accessibilityHidden(true)
                } else {
                    PepperTile(radius: 5)
                        .saturation(kept ? 0 : 1)
                        .frame(width: iconSize, height: iconSize)
                }
                Text(stat.label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Palette.secondaryText)
                    // A single word shrinks a little rather than break in two.
                    .lineLimit(stat.label.contains(" ") ? nil : 1)
                    .minimumScaleFactor(0.7)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: tiled ? .infinity : nil, alignment: .top)
            Text(SaveStatsGrid.value(stats[stat]))
                .font(.headline.monospacedDigit())
                .foregroundStyle(kept ? Palette.secondaryText : Color.primary)
                .lineLimit(1)
                .shrinksToFitWidth(0.6)
            if kept {
                Text("Unchanged")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Palette.secondaryText)
            } else if let delta, delta != 0 {
                DeltaPill(delta: delta)
            }
        }
        .padding(tiled ? 10 : 0)
        .frame(maxWidth: .infinity, maxHeight: tiled ? .infinity : nil, alignment: .topLeading)
        .background(tiled ? stat.tint.opacity(0.08) : .clear,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint(kept ? String(localized: "Not in this save point, so restoring it leaves this as it is") : "")
    }

    static func value(_ number: Int?) -> String {
        number?.formatted() ?? "–"
    }
}

private struct DeltaPill: View {
    let delta: Int

    var body: some View {
        let up = delta > 0
        HStack(spacing: 2) {
            Image(systemName: up ? "arrow.up" : "arrow.down")
                .font(.caption2.weight(.heavy))
                .imageScale(.small)
            Text(abs(delta), format: .number.notation(.compactName))
                .font(.caption2.weight(.bold).monospacedDigit())
        }
        .foregroundStyle(up ? DeltaColor.gain : DeltaColor.loss)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background((up ? DeltaColor.gain : DeltaColor.loss).opacity(0.14), in: Capsule())
        .accessibilityElement()
        .accessibilityLabel(up ? String(localized: "\(delta.formatted()) higher than now") : String(localized: "\(abs(delta).formatted()) lower than now"))
    }
}

private struct TrendArrow: View {
    let trend: SaveTrend
    @ScaledMetric(relativeTo: .caption2) private var size: CGFloat = 9

    var body: some View {
        switch trend {
        case .higher:
            Image(systemName: "arrowtriangle.up.fill")
                .font(.system(size: size))
                .foregroundStyle(DeltaColor.gain)
                .accessibilityLabel("higher than now")
        case .lower:
            Image(systemName: "arrowtriangle.down.fill")
                .font(.system(size: size))
                .foregroundStyle(DeltaColor.loss)
                .accessibilityLabel("lower than now")
        case .same:
            EmptyView()
        }
    }
}

// MARK: - Restoring

/// Shows what each number becomes (gdConfirm() on the web).
struct RestoreSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    let point: SavePoint
    let saves: SavePointsModel

    /// What the numbers are compared with, even once the restore has changed it.
    @State private var now: SaveStats
    @State private var done = false
    @State private var failure: String?
    @ScaledMetric(relativeTo: .largeTitle) private var checkmarkSize: CGFloat = 60

    init(point: SavePoint, now: SaveStats, saves: SavePointsModel) {
        self.point = point
        self.saves = saves
        _now = State(initialValue: now)
    }

    private var restoring: Bool { saves.restoring == point.id }
    private var goopOpen: Bool { model.openGames.contains(.goop) }

    var body: some View {
        NavigationStack {
            Group {
                if done {
                    restored
                } else {
                    question
                }
            }
            .navigationTitle(done ? String(localized: "Save Restored") : String(localized: "Overwrite Save?"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: done ? .confirmationAction : .cancellationAction) {
                    Button(done ? String(localized: "Done") : String(localized: "Cancel")) { dismiss() }
                        .disabled(restoring)
                }
            }
            .interactiveDismissDisabled(restoring)
            .alert("Couldn't Restore That Save", isPresented: Binding(
                get: { failure != nil },
                set: { if !$0 { failure = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
        }
    }

    private var question: some View {
        Form {
            Section {
                Label {
                    Text("Your saves will be overwritten with the save point from \(SavedWhen(point: point).sentence).")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }

            Section {
                ForEach(SaveStat.allCases.filter { $0 != .goopBest || goopOpen }) { stat in
                    LabeledContent(stat.label) { change(stat) }
                }
            } header: {
                Text("Now → Save Point").foregroundStyle(Palette.secondaryText)
            }

            Section {
                Text(point.full
                     ? (goopOpen && point.changes(.goopBest) ? String(localized: "Your Spin, Flappy, Tower and Goop's Galaxy saves and your pepper balance all go back to this point.")
                        : String(localized: "Your Spin, Flappy and Tower saves and your pepper balance all go back to this point."))
                     : String(localized: "This save point is from before the other games and peppers were kept with it, so only the Spin Game changes."))
                Text("Your current progress is kept as a new save point first, so you can undo this.")
            }
            .font(.subheadline)

            Section {
                Button(role: .destructive) {
                    restore()
                } label: {
                    HStack(spacing: 8) {
                        if restoring {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "arrow.counterclockwise")
                                .accessibilityHidden(true)
                        }
                        Text("Overwrite My Saves")
                    }
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(saves.restoring != nil || !model.isOnline)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } footer: {
                if !model.isOnline {
                    Text("You're offline. Restoring a save needs a connection.").foregroundStyle(Palette.secondaryText)
                }
            }
        }
    }

    @ViewBuilder
    private func change(_ stat: SaveStat) -> some View {
        let trend = SaveTrend(point.stats[stat], now: now[stat])
        if point.changes(stat), trend != .same {
            let before = Text(SaveStatsGrid.value(now[stat]))
                .foregroundStyle(Palette.secondaryText)
            let after = HStack(spacing: 6) {
                Image(systemName: "arrow.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Palette.secondaryText)
                    .accessibilityLabel("becomes")
                Text(SaveStatsGrid.value(point.stats[stat]))
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.primary)
                TrendArrow(trend: trend)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    before
                    after
                }
                VStack(alignment: textSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                    before
                    after
                }
            }
            .monospacedDigit()
            .accessibilityElement(children: .combine)
        } else {
            Text("\(SaveStatsGrid.value(now[stat])) · No change")
                .monospacedDigit()
                .foregroundStyle(Palette.secondaryText)
        }
    }

    private var restored: some View {
        GeometryReader { space in
            ScrollView {
                restoredNote
                    .frame(maxWidth: .infinity, minHeight: space.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var restoredNote: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: checkmarkSize))
                .foregroundStyle(Palette.flappy)
                .symbolEffect(.bounce, value: done)
                .accessibilityHidden(true)
            Text("Your games are back to how they were on \(SavedWhen(point: point).date).")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("They pick up from there the next time you play. What you had before is the newest save point, if you change your mind.")
                .font(.subheadline)
                .foregroundStyle(Palette.secondaryText)
                .multilineTextAlignment(.center)
            Button {
                dismiss()
            } label: {
                Text("Done").frame(minWidth: 120)
            }
            .buttonStyle(.readableProminent)
            .padding(.top, 6)
        }
        .padding(24)
        .frame(maxWidth: 460)
    }

    private func restore() {
        guard saves.restoring == nil else { return }
        Haptics.play("warning")
        Task {
            if let message = await saves.restore(point, app: model) {
                Haptics.play("error")
                failure = message
            } else {
                Haptics.play("success")
                withAnimation(.smooth) { done = true }
            }
        }
    }
}
