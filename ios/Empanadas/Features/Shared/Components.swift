import ImageIO
import SwiftUI
import UIKit

// Essential Native Screen Components
extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

enum Palette {
    static let spin = Game.spin.tint
    static let flappy = Game.flappy.tint
    static let tower = Game.tower.tint
    static let goop = Game.goop.tint
    static let friends = Color(hex: 0x7952B3)
    static let peppers = Color(hex: 0xD9534F)
    static let experience = Color(hex: 0x2DD67F)
    static let chart = Color(hex: 0x4FB9FF)
    static let pumpkin = Color(hex: 0xF08000)
    static let ascensions = Color(hex: 0x0E9AA7)
    /// A soft red that reads on the banner.
    static let heart = Color(hex: 0xFF8985)
    static let online = Color(hex: 0x2DD67F)
    static let idle = Color(hex: 0xF0AD4E)

    static let bannerTop = Color(hex: 0x361CC1)
    static let bannerBottom = Color(hex: 0x2E82EF)
    static let bannerTopContrast = Color(hex: 0x2A1599)
    static let bannerBottomContrast = Color(hex: 0x1F5FC4)

    static let badge = Color(hex: 0xC62828)

    static let warningText = adaptive(light: 0xB45309, dark: .orange)
    static let successText = adaptive(light: 0x1B7A34, dark: .green)
    static let dangerText = adaptive(light: 0xC62828, dark: Color(hex: 0xFF6961))
    /// The AccentColor asset's, for what mustn't depend on it: some launches miss the asset and draw the system's blue.
    static let accent = adaptive(light: 0x3756E9, dark: Color(hex: 0x5B7CFA))
    /// The accent colour, on a tint of itself or a button's grey.
    static let accentText = adaptive(light: 0x3350E0, dark: Color(hex: 0x8A9BFF))
    /// Deep enough in dark mode for white words (the dark accent is 3.7:1 under white).
    static let accentFill = adaptive(light: 0x3756E9, dark: Color(hex: 0x3A57D8))
    static let chartText = adaptive(light: 0x0A6AB0, dark: Color(hex: 0x4FB9FF))
    /// For large text only.
    static let pumpkinText = adaptive(light: 0xC75F00, dark: Color(hex: 0xF08000))
    /// Under white, where the badge or accent colour would call for attention.
    static let quietBadge = Color(hex: 0x6B6B73)

    static let friendsText = adaptive(light: 0x7952B3, dark: Color(hex: 0xB79AE6))
    /// The system's secondary label is under 4.5:1 on the cards.
    static let secondaryText = adaptive(light: 0x5F5F66, dark: Color(hex: 0xA1A1AA))

    private static func adaptive(light: UInt32, dark: Color) -> Color {
        let light = UIColor(Color(hex: light))
        let dark = UIColor(dark)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    static let gold = Color(hex: 0xF5B301)
    static let silver = Color(hex: 0xA7B1BC)
    static let bronze = Color(hex: 0xC8834B)
}

extension Game {
    var tintHex: UInt32 {
        switch self {
        case .spin: 0x2E82EF
        case .flappy: 0x17A673
        case .tower: 0xE0891B
        case .goop: 0xC2408C
        }
    }

    var tint: Color { Color(hex: tintHex) }

    var deepTintHex: UInt32 {
        switch self {
        case .spin: 0x1F6AD0
        case .flappy: 0x0F7A55
        case .tower: 0xA85A0C
        case .goop: 0x9C2F70
        }
    }

    var deepTint: Color { Color(hex: deepTintHex) }

    var textTint: Color {
        let light = UIColor(deepTint)
        let dark = UIColor(self == .spin ? Color(hex: 0x4F9BFF) : tint)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
}

private struct ClosesOnNavigation: ViewModifier {
    @Environment(AppModel.self) private var model: AppModel?
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content.onChange(of: model?.sheetsClosed) { _, _ in
            if isPresented { isPresented = false }
        }
    }
}

extension View {
    /// For a sheet the screen puts up itself: it goes when a link or notification opens something else (AppModel.navigate).
    func closesOnNavigation(_ isPresented: Binding<Bool>) -> some View {
        modifier(ClosesOnNavigation(isPresented: isPresented))
    }

    func haptic<V: Equatable>(_ style: String = "selection", on value: V) -> some View {
        onChange(of: value) { _, _ in Haptics.play(style) }
    }
}

extension View {
    @ViewBuilder
    func glassNavigationBar() -> some View {
        if #available(iOS 26, *) {
            self
        } else {
            self.toolbarBackground(.ultraThinMaterial, for: .navigationBar)
        }
    }
}

enum ReadableWidth {
    static let wide: CGFloat = 1100
    /// Lists, forms, search results.
    static let narrow: CGFloat = 720
}

extension View {
    func readableWidth(_ maxWidth: CGFloat) -> some View {
        frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity)
    }

    func readableListWidth(_ maxWidth: CGFloat = ReadableWidth.narrow) -> some View {
        modifier(ReadableListWidth(maxWidth: maxWidth))
    }
}

private struct ReadableListWidth: ViewModifier {
    let maxWidth: CGFloat
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .contentMargins(.horizontal, margin, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// Nil leaves the system's margin, about 20 points.
    private var margin: CGFloat? {
        let margin = ((width - maxWidth) / 2).rounded()
        return margin > 24 ? margin : nil
    }
}

extension View {
    /// The first screen of a tab: the system's large title, or on an iPad or Mac the content's own (ColumnTitle).
    func tabTitle(_ title: LocalizedStringKey) -> some View {
        modifier(TabTitle(title: title))
    }
}

private struct TabTitle: ViewModifier {
    @Environment(\.horizontalSizeClass) private var width
    let title: LocalizedStringKey

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            let own = ColumnTitle.isShown(width)
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(own ? .inline : .automatic)
                .toolbar(removing: own ? .title : nil)
        } else {
            content.navigationTitle(title)
        }
    }
}

/// Heads the centred column: the system's large title would stay at the window's edge. From iOS 18, where the iPad's tabs are in the bar and its title can be left out.
struct ColumnTitle: View {
    @Environment(\.horizontalSizeClass) private var width
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        if Self.isShown(width) {
            Text(title)
                .font(.brand(.largeTitle, .extraBold))
                .foregroundStyle(Color.primary)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .textCase(nil)
                .padding(.leading, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
        }
    }

    static func isShown(_ width: UserInterfaceSizeClass?) -> Bool {
        if #available(iOS 18.0, *) { width == .regular && UIDevice.current.userInterfaceIdiom == .pad } else { false }
    }
}

/// A layout without alignment guides, which SwiftUI otherwise looks for by laying everything out once more.
protocol UnguidedLayout: Layout {}

extension UnguidedLayout {
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout Cache) -> CGFloat? { nil }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout Cache) -> CGFloat? { nil }
}

struct BalancedGrid: UnguidedLayout {
    var minItemWidth: CGFloat
    var spacing: CGFloat = 16
    var fillsLastRow = false

    private struct Grid {
        let columns: Int
        let itemWidth: CGFloat
    }

    private func grid(width: CGFloat?, count: Int) -> Grid {
        guard count > 0 else { return Grid(columns: 1, itemWidth: 0) }
        guard let width, width.isFinite else {
            return Grid(columns: count, itemWidth: minItemWidth)
        }
        let fit = max(1, Int((width + spacing) / (minItemWidth + spacing)))
        let rows = (count + fit - 1) / fit
        let columns = (count + rows - 1) / rows
        let itemWidth = max(0, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        return Grid(columns: columns, itemWidth: itemWidth)
    }

    private func rows(count: Int, width: CGFloat, _ grid: Grid) -> [(items: Range<Int>, itemWidth: CGFloat)] {
        stride(from: 0, to: count, by: grid.columns).map { start in
            let items = start..<min(start + grid.columns, count)
            guard fillsLastRow, items.count < grid.columns else { return (items, grid.itemWidth) }
            let itemWidth = max(0, (width - spacing * CGFloat(items.count - 1)) / CGFloat(items.count))
            return (items, itemWidth)
        }
    }

    private func rowHeights(_ subviews: Subviews, _ rows: [(items: Range<Int>, itemWidth: CGFloat)]) -> [CGFloat] {
        rows.map { row in
            subviews[row.items]
                .map { $0.sizeThatFits(ProposedViewSize(width: row.itemWidth, height: nil)).height }
                .max() ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let grid = grid(width: proposal.width, count: subviews.count)
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
            ?? grid.itemWidth * CGFloat(grid.columns) + spacing * CGFloat(grid.columns - 1)
        let heights = rowHeights(subviews, rows(count: subviews.count, width: width, grid))
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let grid = grid(width: bounds.width, count: subviews.count)
        let rows = rows(count: subviews.count, width: bounds.width, grid)
        let heights = rowHeights(subviews, rows)
        var y = bounds.minY
        for (row, height) in zip(rows, heights) {
            for (column, index) in row.items.enumerated() {
                let x = bounds.minX + CGFloat(column) * (row.itemWidth + spacing)
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                      proposal: ProposedViewSize(width: row.itemWidth, height: height))
            }
            y += height + spacing
        }
    }
}

struct MasonryColumns: UnguidedLayout {
    var minColumnWidth: CGFloat
    var maxColumns: Int = 2
    var spacing: CGFloat = 16

    private struct Arrangement {
        var columnWidth: CGFloat
        var frames: [CGRect] = []
        var size: CGSize = .zero
    }

    private func arrange(width: CGFloat?, _ subviews: Subviews) -> Arrangement {
        let width = width.flatMap { $0.isFinite ? $0 : nil } ?? minColumnWidth
        let columns = max(1, min(maxColumns, Int((width + spacing) / (minColumnWidth + spacing))))
        let columnWidth = max(0, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        var arrangement = Arrangement(columnWidth: columnWidth)
        var tops = Array(repeating: CGFloat(0), count: columns)
        for subview in subviews {
            let height = subview.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height
            let column = tops.indices.min { tops[$0] < tops[$1] } ?? 0
            arrangement.frames.append(CGRect(x: CGFloat(column) * (columnWidth + spacing), y: tops[column],
                                             width: columnWidth, height: height))
            tops[column] += height + spacing
        }
        let bottoms = tops.map { max(0, $0 - spacing) }
        arrangement.size = CGSize(width: width, height: bottoms.max() ?? 0)
        return arrangement
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = arrange(width: bounds.width, subviews)
        for (subview, frame) in zip(subviews, arrangement.frames) {
            // At its own height: given one, a card's rows share it out evenly and squeeze the taller ones.
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: frame.width, height: nil))
        }
    }
}

struct Card<Content: View>: View {
    var title: String?
    var systemImage: String?
    var tint: Color
    var aside: String?
    let content: Content

    @ScaledMetric(relativeTo: .headline) private var tileSize: CGFloat = 28

    init(_ title: String? = nil, systemImage: String? = nil, tint: Color = Palette.accent, aside: String? = nil,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
        self.aside = aside
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack(spacing: 10) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: tileSize, height: tileSize)
                            .background(tint.gradient, in: RoundedRectangle(cornerRadius: tileSize * 0.3,
                                                                            style: .continuous))
                            .accessibilityHidden(true)
                    }
                    EndsRow {
                        WholeWords(title)
                            .font(.brand(.headline, .semibold))
                    } trailing: {
                        if let aside {
                            Text(aside)
                                .font(.subheadline)
                                .foregroundStyle(Palette.secondaryText)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

struct Meter: View {
    let value: Double
    var tint: Color = Palette.accent
    var label: String = String(localized: "Progress")

    private var fraction: Double { min(max(value, 0), 100) / 100 }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                if fraction > 0 {
                    Capsule()
                        .fill(tint.gradient)
                        .frame(width: max(8, geometry.size.width * fraction))
                }
            }
        }
        .frame(height: 8)
        .animation(.smooth, value: fraction)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }
}

/// The games' pepper in its own colours, on a pale tile as on desktop: a red pepper is lost on solid red. Fills its frame.
struct PepperTile: View {
    var radius: CGFloat = 10

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Palette.peppers.opacity(0.16))
            .overlay {
                Image("Pepper")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .scaleEffect(0.68)
            }
            .accessibilityHidden(true)
    }
}

struct StatTile: View {
    let title: String
    let value: Int
    var suffix: String?
    /// None: the pepper.
    var systemImage: String?

    var emoji: String?
    let tint: Color
    var plays: Game?

    var body: some View {
        HStack(spacing: 12) {
            if emoji == nil, systemImage == nil {
                PepperTile()
                    .scaledSquare(36)
            } else {
                Group {
                    if let emoji {
                        Text(emoji)
                    } else if let systemImage {
                        Image(systemName: systemImage)
                    }
                }
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .scaledSquare(36)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 0) {
                    Text(value, format: .number)
                        .contentTransition(.numericText(value: Double(value)))
                    if let suffix {
                        Text(suffix).foregroundStyle(Palette.secondaryText)
                    }
                }
                .font(.brand(.headline, .bold, size: 18))
                .lineLimit(1)
                .shrinksToFitWidth(0.6)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let plays {
                Image(systemName: "play.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(plays.textTint)
                    .accessibilityHidden(true)
            }
        }
        .padding(12)
        // As tall as the tile beside it.
        .frame(maxHeight: .infinity)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

@MainActor
@Observable
final class SlowRefresh {
    /// Early enough to say something is happening, with what was saved still on screen.
    static let delay: Duration = .seconds(4)
    private(set) var isSlow = false
    @ObservationIgnored private var timer: Task<Void, Never>?

    func begin() {
        timer?.cancel()
        if isSlow { isSlow = false }
        timer = Task { [weak self] in
            try? await Task.sleep(for: Self.delay)
            guard !Task.isCancelled else { return }
            self?.isSlow = true
        }
    }

    func end() {
        timer?.cancel()
        timer = nil
        if isSlow { isSlow = false }
    }
}

/// For a load asked for while another screen's is under way: that one is cancelled if its screen goes, and nothing would load for this one.
/// False if this one was cancelled first, or another began meanwhile.
@MainActor
func loadEnded(_ isLoading: () -> Bool) async -> Bool {
    while isLoading() {
        do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
    }
    return !Task.isCancelled
}

struct OfflineNotice: View {
    let isOnline: Bool
    let updatedAt: Date?
    let refreshFailed: Bool

    var connecting = false
    var retry: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var textSize

    private var showsConnecting: Bool { isOnline && connecting }

    var body: some View {
        if !isOnline || refreshFailed || connecting {
            let stacked = textSize.isAccessibilitySize
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                Group {
                    if showsConnecting {
                        ProgressView()
                    } else {
                        Image(systemName: isOnline ? "exclamationmark.arrow.triangle.2.circlepath" : "wifi.slash")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(isOnline ? Color.orange : Palette.secondaryText)
                    }
                }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(showsConnecting ? String(localized: "Connecting…") : isOnline ? String(localized: "Couldn't Refresh") : String(localized: "You're Offline"))
                        .font(.subheadline.weight(.semibold))
                    if let updatedAt { saved(updatedAt) }
                }
                if !stacked { Spacer(minLength: 0) }
                if isOnline, !connecting, let retry {
                    Button("Retry", action: retry)
                        .buttonStyle(.readableBordered)
                        .controlSize(.small)
                }
            }
            .padding(12)
            .frame(maxWidth: stacked ? .infinity : nil, alignment: .leading)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private func saved(_ date: Date) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            if context.date.timeIntervalSince(date) < 60 {
                Text("Showing what was saved just now")
            } else {
                Text("Showing what was saved \(date, format: .relative(presentation: .named))")
            }
        }
        .font(.caption)
        .foregroundStyle(Palette.secondaryText)
    }
}

struct LowPowerNotice: View {
    var dismiss: (() -> Void)?

    var body: some View {
        NoticeRow(spacing: 10) {
            Image(systemName: "battery.25percent")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.yellow)
                .accessibilityHidden(true)
        } words: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Conserving Battery")
                    .font(.subheadline.weight(.semibold))
                Text("Empanadas shouldn't drain your \(AccountAPI.deviceLabel): We're reducing effects and gameplay to save power.")
                    .font(.caption)
                    .foregroundStyle(Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } close: {
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Palette.secondaryText)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding([.vertical, .trailing], -12)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

@MainActor
final class ImageStore {
    static let shared = ImageStore()

    private let memory = NSCache<NSString, UIImage>()
    private let disk: URLCache
    private let session: URLSession
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var freshness: PictureFreshness
    private let freshnessFile: URL
    private var savingFreshness = false
    /// Bumped by clear(): a picture asked for before it is the last account's and is not kept.
    private var generation = 0

    private init() {
        let configuration = URLSessionConfiguration.default
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let directory = caches.appending(path: "Pictures", directoryHint: .isDirectory)
        disk = URLCache(memoryCapacity: 8 << 20, diskCapacity: 100 << 20, directory: directory)
        configuration.urlCache = disk
        configuration.timeoutIntervalForRequest = 15
        session = URLSession(configuration: configuration)

        // In Caches with the pictures: emptied by the system together, and a record without its picture only means the picture is fetched.
        let file = caches.appending(path: "Pictures.checked.json", directoryHint: .notDirectory)
        freshnessFile = file
        freshness = (try? Data(contentsOf: file))
            .flatMap { try? JSONDecoder().decode(PictureFreshness.self, from: $0) } ?? PictureFreshness()

        memory.countLimit = 300
        // By size too: 300 pictures is as much memory as they are large.
        memory.totalCostLimit = 64 << 20
    }

    /// The pictures were the last account's friends and rivals.
    func clear() {
        generation += 1
        inFlight = [:]
        memory.removeAllObjects()
        disk.removeAllCachedResponses()
        freshness = PictureFreshness()
        saveFreshness()
    }

    /// The next screen that draws one asks the site.
    func forget(_ urls: [URL]) {
        for url in urls {
            for side in Self.sides { memory.removeObject(forKey: Self.key(url, side) as NSString) }
            freshness.forget(url)
        }
        if !urls.isEmpty { saveFreshness() }
    }

    /// A face in a list is drawn at a hundred or so, so it isn't kept at 1600.
    private nonisolated static let sides = [128, 256, 512, maxPixels]

    nonisolated static func side(for pixels: CGFloat?) -> Int {
        guard let pixels, pixels > 0 else { return maxPixels }
        return sides.first { CGFloat($0) >= pixels } ?? maxPixels
    }

    private nonisolated static func key(_ url: URL, _ side: Int) -> String {
        "\(side)|\(url.absoluteString)"
    }

    func cached(_ url: URL, side: Int = maxPixels) -> UIImage? {
        memory.object(forKey: Self.key(url, side) as NSString)
    }

    /// The faces of rows about to scroll in.
    func warm(_ urls: [URL], side: Int = 128) {
        for url in Set(urls) where cached(url, side: side) == nil {
            Task { _ = await image(for: url, side: side) }
        }
    }

    func image(for url: URL, side: Int = maxPixels) async -> UIImage? {
        if let image = cached(url, side: side) { return image }
        let key = Self.key(url, side)
        if let pending = inFlight[key] { return await pending.value }

        let started = generation
        let task = Task { await self.fetch(url, side: side) }
        inFlight[key] = task
        let image = await task.value
        if started == generation {
            inFlight[key] = nil
        }
        if let image, started == generation {
            // Four bytes a pixel.
            let pixels = image.size.width * image.scale * image.size.height * image.scale
            memory.setObject(image, forKey: key as NSString, cost: Int(pixels) * 4)
        }
        return image
    }

    /// The copy on disk without a word to the site while it was checked lately; otherwise the network first so a new picture shows up, and the copy on disk when that fails.
    private func fetch(_ url: URL, side: Int) async -> UIImage? {
        let started = generation
        if freshness.isFresh(url), let image = await load(url, side: side, policy: .returnCacheDataDontLoad) {
            return image
        }
        if let image = await load(url, side: side, policy: .useProtocolCachePolicy) {
            if started == generation {
                freshness.mark(url)
                saveFreshness()
            } else {
                // Answered after a sign-out: neither the copy on disk nor the record of it belongs to the next account.
                disk.removeCachedResponse(for: URLRequest(url: url))
            }
            return image
        }
        return await load(url, side: side, policy: .returnCacheDataDontLoad)
    }

    private func load(_ url: URL, side: Int, policy: URLRequest.CachePolicy) async -> UIImage? {
        let request = URLRequest(url: url, cachePolicy: policy)
        guard let result = try? await session.data(for: request) else { return nil }
        let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 200
        guard status < 400 else { return nil }
        let data = result.0
        return await Task.detached(priority: .userInitiated) {
            ImageStore.decode(data, side: side)
        }.value
    }

    /// A screen of faces marks one after another.
    private func saveFreshness() {
        guard !savingFreshness else { return }
        savingFreshness = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            savingFreshness = false
            guard let data = try? JSONEncoder().encode(freshness) else { return }
            // The write off the main actor, so a screen of faces arriving doesn't wait on the disk.
            let file = freshnessFile
            await Task.detached(priority: .utility) { try? data.write(to: file, options: .atomic) }.value
        }
    }

    /// More than any screen draws one (a post's picture, the width of a large phone).
    nonisolated static let maxPixels = 1600

    /// Decoded off the main actor and no larger than maxPixels. UIImage(data:) defers decoding to first draw, on the main thread mid-scroll, and kept a photo at its uploaded size.
    nonisolated static func decode(_ data: Data, side: Int) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    /// Nil for a picture of any size (a post's).
    var pixels: CGFloat?
    let placeholder: Placeholder

    @Environment(AppModel.self) private var app: AppModel?
    @State private var loaded: (url: URL, image: UIImage)?
    @State private var retries = 0

    private struct Ask: Equatable {
        let url: URL?
        let retries: Int
    }

    init(url: URL?, pixels: CGFloat? = nil, @ViewBuilder placeholder: () -> Placeholder) {
        self.url = url
        self.pixels = pixels
        self.placeholder = placeholder()
    }

    private var side: Int { ImageStore.side(for: pixels) }

    /// The one loaded for the previous URL showed until the new one arrived: a moment of someone else's face.
    @MainActor private var shown: UIImage? {
        guard let url else { return nil }
        if let loaded, loaded.url == url { return loaded.image }
        return ImageStore.shared.cached(url, side: side)
    }

    var body: some View {
        Group {
            if let shown {
                Image(uiImage: shown)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
        }
        .onChange(of: app?.isOnline) { _, online in
            if online == true, url != nil, shown == nil { retries += 1 }
        }
        .task(id: Ask(url: url, retries: retries)) {
            guard let url else {
                loaded = nil
                return
            }
            if let image = await ImageStore.shared.image(for: url, side: side) {
                loaded = (url: url, image: image)
            }
        }
    }
}

struct Avatar: View {
    let url: URL?
    var size: CGFloat = 40
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        RemoteImage(url: url, pixels: size * displayScale) {
            Image(systemName: "person.crop.circle.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(Palette.secondaryText)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// So the symbol never outgrows its tile.
private struct ScaledSquare: ViewModifier {
    @ScaledMetric private var side: CGFloat

    init(_ side: CGFloat, relativeTo style: Font.TextStyle) {
        _side = ScaledMetric(wrappedValue: side, relativeTo: style)
    }

    func body(content: Content) -> some View {
        content.frame(width: side, height: side)
    }
}

extension View {
    func scaledSquare(_ side: CGFloat, relativeTo style: Font.TextStyle = .body) -> some View {
        modifier(ScaledSquare(side, relativeTo: style))
    }
}

/// Above the default size, room to wrap rather than cut a name short.
private struct OneLineUntilLargeText: ViewModifier {
    let lines: Int
    let scale: CGFloat
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        content.lineLimit(size > .large ? lines : 1).shrinksToFitWidth(scale)
    }
}

/// A heading or a name. At the accessibility sizes, it shrinks rather than break a word in two.
struct WholeWords: View {
    let text: String
    @Environment(\.dynamicTypeSize) private var textSize

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        if textSize.isAccessibilitySize {
            WrappingText(text)
        } else {
            Text(text)
        }
    }
}

/// A text `ViewThatFits` takes for as long as its widest word fits, wrapping the rest. With less room than that, it shrinks.
struct WrappingText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    /// A line doesn't break at every space: a time keeps its AM with it.
    private var words: [Substring] {
        text.split { $0.isWhitespace && !"\u{A0}\u{202F}".contains($0) }
    }

    var body: some View {
        WidestWord {
            Text(text).minimumScaleFactor(WidestWord.smallest)
            Text(words.joined(separator: "\n")).lineLimit(nil).hidden()
        }
    }
}

/// A text, and its words one to a line to tell how wide the widest is.
private struct WidestWord: Layout {
    static let smallest: CGFloat = 0.2

    func makeCache(subviews: Subviews) -> CGFloat {
        subviews[1].sizeThatFits(.unspecified).width
    }

    /// With less than the widest word needs, both the width and the height are scaled down, so the text can't fit by breaking that word.
    private func room(for proposal: ProposedViewSize, _ text: LayoutSubview, word: CGFloat) -> ProposedViewSize {
        let width = proposal.width ?? word
        // A width measured before can come back a hair short.
        guard width < word - 1 else { return ProposedViewSize(width: max(width, word), height: nil) }
        let scale = max(width / word, Self.smallest)
        let height = text.sizeThatFits(ProposedViewSize(width: word, height: nil)).height
        return ProposedViewSize(width: word * scale, height: height * scale)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache word: inout CGFloat) -> CGSize {
        subviews[0].sizeThatFits(room(for: proposal, subviews[0], word: word))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache word: inout CGFloat) {
        subviews[0].place(at: bounds.origin, proposal: room(for: proposal, subviews[0], word: word))
        subviews[1].place(at: bounds.origin, proposal: .zero)
    }

    /// The text's baselines, for what stands beside it.
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache word: inout CGFloat) -> CGFloat? {
        bounds.minY + subviews[0].dimensions(in: room(for: proposal, subviews[0], word: word))[guide]
    }
}

/// The system's bordered button, whose accent coloured text is too faint for its grey.
struct ReadableBorderedStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let text = configuration.role == .destructive ? Palette.dangerText : Palette.accentText
        Button(role: configuration.role) {
            configuration.trigger()
        } label: {
            configuration.label.foregroundStyle(isEnabled ? AnyShapeStyle(text) : AnyShapeStyle(.tertiary))
        }
        .buttonStyle(.bordered)
    }
}

extension PrimitiveButtonStyle where Self == ReadableBorderedStyle {
    static var readableBordered: ReadableBorderedStyle { ReadableBorderedStyle() }
}

/// The system's prominent button, on the accent colour white words read on.
struct ReadableProminentStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(.borderedProminent)
            .tint(Palette.accentFill)
    }
}

extension PrimitiveButtonStyle where Self == ReadableProminentStyle {
    static var readableProminent: ReadableProminentStyle { ReadableProminentStyle() }
}

private struct MenuUntilLargeText: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        if size.isAccessibilitySize {
            content.pickerStyle(.navigationLink)
        } else {
            content.pickerStyle(.menu)
        }
    }
}

private struct SegmentedUntilLargeText: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        if size.isAccessibilitySize {
            content.pickerStyle(.menu)
        } else {
            content.pickerStyle(.segmented)
        }
    }
}

/// A round button beside a name, with 44 points to tap around it.
struct RowButtonLabel: View {
    let systemImage: String
    let foreground: Color
    let background: Color

    var body: some View {
        Image(systemName: systemImage)
            .font(.subheadline.weight(.bold))
            .foregroundStyle(foreground)
            .scaledSquare(32, relativeTo: .subheadline)
            .background(background, in: Circle())
            // Two in a row don't touch once they outgrow the 44.
            .padding(4)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// Side by side, or one above the other at the accessibility sizes, whose text needs the whole width.
struct RowOrStack<Content: View>: View {
    var alignment: VerticalAlignment = .center
    var spacing: CGFloat
    /// Between them when one is above the other.
    var stacked: CGFloat = 8
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: stacked))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: spacing))
        layout { content }
    }
}

/// A symbol, what it says and the button that closes it. The words go under the other two at the accessibility sizes.
struct NoticeRow<Symbol: View, Words: View, Close: View>: View {
    var alignment: VerticalAlignment = .center
    var spacing: CGFloat
    @ViewBuilder let symbol: Symbol
    @ViewBuilder let words: Words
    @ViewBuilder let close: Close
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        if textSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 0) {
                    symbol
                    Spacer(minLength: 8)
                    close.accessibilitySortPriority(-1)
                }
                words
            }
        } else {
            HStack(alignment: alignment, spacing: spacing) {
                symbol
                words
                close
            }
        }
    }
}

/// A text at either end of the line, or one under the other when they don't both fit.
struct EndsRow<Leading: View, Trailing: View>: View {
    var alignment: VerticalAlignment = .firstTextBaseline
    /// Between the two when one is under the other.
    var spacing: CGFloat = 2
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        Ends(alignment: alignment, spacing: spacing) {
            leading
            trailing
        }
    }
}

/// `ViewThatFits` would do, but it makes its views again each time it measures, which adds up in every heading.
private struct Ends: UnguidedLayout {
    let alignment: VerticalAlignment
    let spacing: CGFloat
    private static let gap: CGFloat = 16

    private func arrange(width: CGFloat?, _ subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        let line = widths.reduce(0, +) + Self.gap * CGFloat(max(0, widths.count - 1))
        let width = width ?? line
        guard widths.count == 2, line <= width else {
            var frames: [CGRect] = [], size = CGSize(width: width, height: 0)
            for subview in subviews {
                let needs = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
                let top = frames.isEmpty ? 0 : size.height + spacing
                frames.append(CGRect(x: 0, y: top, width: width, height: needs.height))
                size = CGSize(width: max(size.width, needs.width), height: top + needs.height)
            }
            return (frames, size)
        }
        let leading = subviews[0].dimensions(in: ProposedViewSize(width: width - Self.gap - widths[1], height: nil))
        let trailing = subviews[1].dimensions(in: ProposedViewSize(width: widths[1], height: nil))
        let above = max(leading[alignment], trailing[alignment])
        let below = max(leading.height - leading[alignment], trailing.height - trailing[alignment])
        return ([CGRect(x: 0, y: above - leading[alignment], width: width - Self.gap - widths[1], height: leading.height),
                 CGRect(x: width - widths[1], y: above - trailing[alignment], width: widths[1], height: trailing.height)],
                CGSize(width: width, height: above + below))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(width: bounds.width, subviews).frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: frame.width, height: nil))
        }
    }
}

/// Facts with a dot between them, or one under the other when they don't fit, with no dot left at the end of a line.
struct DottedFacts: View {
    let facts: [String]

    init(_ facts: [String]) {
        self.facts = facts
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(facts.joined(separator: " · "))
                .lineLimit(1)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(facts, id: \.self) { fact in
                    Text(fact)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// The value in the grey that reads on the cards, for the system's dimmer one.
struct ReadableValues: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        LabeledContent {
            configuration.content.foregroundStyle(Palette.secondaryText)
        } label: {
            configuration.label
        }
        .labeledContentStyle(.automatic)
    }
}

/// An email address, or a sentence with one. It wraps after the @ and dots, where large text would hyphenate a word of it; at the ordinary sizes, a sentence has it whole on the next line instead.
struct AddressText: View {
    let text: String
    @Environment(\.dynamicTypeSize) private var textSize

    init(_ text: String) {
        self.text = text
    }

    private var wrapping: String {
        text.replacingOccurrences(of: "@", with: "@\u{200B}").replacingOccurrences(of: ".", with: ".\u{200B}")
    }

    var body: some View {
        Text(textSize.isAccessibilitySize || !text.contains(" ") ? wrapping : text)
            .accessibilityLabel(text)
    }
}

extension View {
    func oneLineUntilLargeText(_ lines: Int = 3, scale: CGFloat = 0.8) -> some View {
        modifier(OneLineUntilLargeText(lines: lines, scale: scale))
    }

    /// minimumScaleFactor alone shrinks for the height as well, so a number got smaller when its label wrapped.
    func shrinksToFitWidth(_ scale: CGFloat) -> some View {
        minimumScaleFactor(scale).fixedSize(horizontal: false, vertical: true)
    }

    /// A menu keeps its choice to one line, cut short at the largest sizes. Those get a page to choose on.
    func menuUntilLargeText() -> some View {
        modifier(MenuUntilLargeText())
    }

    /// The system's segments keep their small text, whatever the text size: a menu's grows.
    func segmentedUntilLargeText() -> some View {
        modifier(SegmentedUntilLargeText())
    }
}

#Preview("Components") {
    ScrollView {
        VStack(spacing: 16) {
            Card("Experience", systemImage: "star.fill", tint: Palette.experience, aside: "1,240 XP") {
                Meter(value: 64, tint: Palette.experience)
            }
            StatTile(title: "Peppers", value: 1234, suffix: "k", tint: Palette.peppers)
            OfflineNotice(isOnline: false, updatedAt: .now.addingTimeInterval(-600), refreshFailed: false)
            OfflineNotice(isOnline: true, updatedAt: .now, refreshFailed: true, retry: {})
            OfflineNotice(isOnline: true, updatedAt: .now.addingTimeInterval(-300), refreshFailed: false, connecting: true)
            LowPowerNotice(dismiss: {})
            Text("Welcome back")
                .font(.brand(.title2, .bold))
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .waveBanner()
        }
        .padding()
    }
    .background(Color(uiColor: .systemGroupedBackground))
}
