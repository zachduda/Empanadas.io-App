import ImageIO
import SwiftUI
import UIKit

// Building blocks of the native screens (Home, Leaderboard), drawn to match
// the site's dashboard: rounded cards on the grouped background, a tinted
// icon per game, and slim progress meters.

extension Color {
    /// 0xRRGGBB.
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// The site dashboard's colours (v2/dashboard.php), so a stat looks the same
/// in the app as on the web.
enum Palette {
    static let spin = Game.spin.tint
    static let flappy = Game.flappy.tint
    static let tower = Game.tower.tint
    static let friends = Color(hex: 0x7952B3)
    static let peppers = Color(hex: 0xD9534F)
    static let experience = Color(hex: 0x2DD67F)
    static let chart = Color(hex: 0x4FB9FF)
    static let pumpkin = Color(hex: 0xF08000)
    static let ascensions = Color(hex: 0x0E9AA7)
    /// The footer's heart, a soft red that reads on the banner.
    static let heart = Color(hex: 0xFF8985)
    static let online = Color(hex: 0x2DD67F)
    static let idle = Color(hex: 0xF0AD4E)

    /// The wave banner's gradient, top to bottom (.wave-jumbo), and a
    /// shade darker for Increase Contrast.
    static let bannerTop = Color(hex: 0x361CC1)
    static let bannerBottom = Color(hex: 0x2E82EF)
    static let bannerTopContrast = Color(hex: 0x2A1599)
    static let bannerBottomContrast = Color(hex: 0x1F5FC4)

    /// White text on this reads at 4.5:1 or more (system red is about 3.6:1).
    static let badge = Color(hex: 0xC62828)

    /// Warning and success as text or a small symbol on the grouped
    /// backgrounds: a deeper shade in light mode (system orange and green
    /// are about 2–3:1 there), the system colour in dark.
    static let warningText = adaptive(light: 0xB45309, dark: .orange)
    static let successText = adaptive(light: 0x1B7A34, dark: .green)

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
    /// The game's colour, 0xRRGGBB: the site dashboard's.
    var tintHex: UInt32 {
        switch self {
        case .spin: 0x2E82EF
        case .flappy: 0x17A673
        case .tower: 0xE0891B
        }
    }

    var tint: Color { Color(hex: tintHex) }

    /// A shade of the tint that white text reads on at 4.5:1 or more: the
    /// game cards, any white-on-tint capsule, and the Home Screen widget.
    var deepTintHex: UInt32 {
        switch self {
        case .spin: 0x1F6AD0
        case .flappy: 0x0F7A55
        case .tower: 0xA85A0C
        }
    }

    var deepTint: Color { Color(hex: deepTintHex) }

    /// The tint as text on the grouped cards: the deep shade in light mode,
    /// the bright one (a lighter blue for Spin) in dark, both 4.5:1 or more.
    var textTint: Color {
        let light = UIColor(deepTint)
        let dark = UIColor(self == .spin ? Color(hex: 0x4F9BFF) : tint)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
}

extension View {
    /// A haptic whenever `value` changes, through Haptics so the Haptics
    /// switch in Settings turns it off (unlike .sensoryFeedback, which
    /// plays regardless).
    func haptic<V: Equatable>(_ style: String = "selection", on value: V) -> some View {
        onChange(of: value) { _, _ in Haptics.play(style) }
    }
}

extension View {
    /// The system's own navigation bar: Liquid Glass on iOS 26, and before it a
    /// translucent material that follows light and dark mode and blurs what
    /// scrolls under it. Replaces the solid brand-blue bar.
    @ViewBuilder
    func glassNavigationBar() -> some View {
        if #available(iOS 26, *) {
            self
        } else {
            self.toolbarBackground(.ultraThinMaterial, for: .navigationBar)
        }
    }
}

// MARK: - Wide windows

/// How wide the native screens' content grows before it stops and centres,
/// on an iPad, in landscape, or in a Mac window (the app runs there as an
/// iPad app, in a window the player can make as wide as the display). On a
/// phone in portrait they are narrower than this anyway.
enum ReadableWidth {
    /// The dashboard and profiles (two columns of cards), and the games
    /// (three across).
    static let wide: CGFloat = 1100
    /// One column: lists, forms, search results.
    static let narrow: CGFloat = 720
}

extension View {
    /// Centres a scroll view's content at no more than `maxWidth` across. The
    /// scroll view itself still spans the window, so it scrolls from anywhere
    /// in it.
    func readableWidth(_ maxWidth: CGFloat) -> some View {
        frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity)
    }

    /// The same for a List or a Form: once the window is wider than
    /// `maxWidth`, the margins grow to keep the rows that wide, centred.
    /// Narrower than that, the system's own margins.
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

    /// Nil leaves the system's margin, which is about 20 points.
    private var margin: CGFloat? {
        let margin = ((width - maxWidth) / 2).rounded()
        return margin > 24 ? margin : nil
    }
}

/// A grid whose rows come out even: as many columns as fit at `minItemWidth`,
/// but never more than there are items, and the items spread evenly over the
/// rows. Five tiles in room for seven are one row of five, not five tiles
/// and two holes; in room for four, rows of three and two. A LazyVGrid of
/// adaptive columns left the space it had no items for empty, so on an iPad
/// the Games tab was three small cards on the left of the screen.
struct BalancedGrid: Layout {
    var minItemWidth: CGFloat
    var spacing: CGFloat = 16
    /// A last row with fewer items than the others shares out the whole
    /// width, rather than leaving a hole at its end.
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

    /// The rows, as the range of items in each and how wide each item is.
    private func rows(count: Int, width: CGFloat, _ grid: Grid) -> [(items: Range<Int>, itemWidth: CGFloat)] {
        stride(from: 0, to: count, by: grid.columns).map { start in
            let items = start..<min(start + grid.columns, count)
            guard fillsLastRow, items.count < grid.columns else { return (items, grid.itemWidth) }
            let itemWidth = max(0, (width - spacing * CGFloat(items.count - 1)) / CGFloat(items.count))
            return (items, itemWidth)
        }
    }

    /// Each row's height: its tallest item's.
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

/// Cards of different heights in up to `maxColumns` columns, each card going
/// to whichever column is shortest so far, in order. One column, as on a
/// phone, is a plain stack. Rows of a grid were as tall as their tallest
/// card, which on an iPad left a short card with a hole under it beside the
/// Spin chart.
struct MasonryColumns: Layout {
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
        // Where the next card in each column goes.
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
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}

/// A rounded section of a native screen, optionally with a heading: the
/// title in Poppins beside its symbol on a tile of its colour.
struct Card<Content: View>: View {
    var title: String?
    var systemImage: String?
    var tint: Color
    var aside: String?
    let content: Content

    /// The symbol's tile, 28 points at the default text size.
    @ScaledMetric(relativeTo: .headline) private var tileSize: CGFloat = 28

    init(_ title: String? = nil, systemImage: String? = nil, tint: Color = .accentColor, aside: String? = nil,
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
                    Text(title)
                        .font(.brand(.headline, .semibold))
                    Spacer(minLength: 8)
                    if let aside {
                        Text(aside)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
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

/// A slim progress bar, 0...100.
struct Meter: View {
    let value: Double
    var tint: Color = .accentColor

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
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }
}

/// One number with its icon, like the strip of tiles on the site's dashboard.
struct StatTile: View {
    let title: String
    let value: Int
    var suffix: String?
    let systemImage: String
    /// Drawn instead of the symbol when there is no symbol for it (🎃).
    var emoji: String?
    let tint: Color

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let emoji {
                    Text(emoji)
                } else {
                    Image(systemName: systemImage)
                }
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .scaledSquare(36)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 0) {
                    Text(value, format: .number)
                        .contentTransition(.numericText(value: Double(value)))
                    if let suffix {
                        Text(suffix).foregroundStyle(.secondary)
                    }
                }
                .font(.brand(.headline, .bold, size: 18))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .oneLineUntilLargeText()
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Says when a screen is showing what was saved rather than what is live: no
/// connection, or the last refresh failed.
struct OfflineNotice: View {
    let isOnline: Bool
    let updatedAt: Date?
    /// The last refresh failed even though there is a connection.
    let refreshFailed: Bool
    var retry: (() -> Void)?

    var body: some View {
        if !isOnline || refreshFailed {
            HStack(spacing: 10) {
                Image(systemName: isOnline ? "exclamationmark.arrow.triangle.2.circlepath" : "wifi.slash")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(isOnline ? Color.orange : Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(isOnline ? "Couldn't Refresh" : "You're Offline")
                        .font(.subheadline.weight(.semibold))
                    if let updatedAt {
                        TimelineView(.periodic(from: .now, by: 30)) { _ in
                            Text("Showing what was saved \(updatedAt, format: .relative(presentation: .named))")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if isOnline, let retry {
                    Button("Retry", action: retry)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            .padding(12)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

// MARK: - Pictures

/// Pictures from the site (profile pictures), kept in memory and on disk so a
/// screen shown offline still has its faces, and so a picture the site was
/// asked about lately is drawn without asking again (PictureFreshness).
@MainActor
final class ImageStore {
    static let shared = ImageStore()

    private let memory = NSCache<NSString, UIImage>()
    private let disk: URLCache
    private let session: URLSession
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    /// When each picture was last checked with the site, kept beside them.
    private var freshness: PictureFreshness
    private let freshnessFile: URL
    private var savingFreshness = false

    private init() {
        let configuration = URLSessionConfiguration.default
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let directory = caches.appending(path: "Pictures", directoryHint: .isDirectory)
        disk = URLCache(memoryCapacity: 8 << 20, diskCapacity: 100 << 20, directory: directory)
        configuration.urlCache = disk
        configuration.timeoutIntervalForRequest = 15
        session = URLSession(configuration: configuration)

        // In Caches with the pictures: emptied by the system together, and
        // a record without its picture only means the picture is fetched.
        let file = caches.appending(path: "Pictures.checked.json", directoryHint: .notDirectory)
        freshnessFile = file
        freshness = (try? Data(contentsOf: file))
            .flatMap { try? JSONDecoder().decode(PictureFreshness.self, from: $0) } ?? PictureFreshness()

        memory.countLimit = 300
        // By size too: 300 pictures is as much memory as they are large.
        memory.totalCostLimit = 64 << 20
    }

    /// At sign-out: the pictures were the last account's friends and rivals.
    func clear() {
        memory.removeAllObjects()
        disk.removeAllCachedResponses()
        freshness = PictureFreshness()
        saveFreshness()
    }

    /// These pictures may have changed on the site (the player's own, after
    /// the picture page): the next screen that draws one asks the site.
    func forget(_ urls: [URL]) {
        for url in urls {
            for side in Self.sides { memory.removeObject(forKey: Self.key(url, side) as NSString) }
            freshness.forget(url)
        }
        if !urls.isEmpty { saveFreshness() }
    }

    /// The sizes a picture is decoded at, in pixels along its longest side: a
    /// face in a list is drawn at a hundred or so, so it is not kept at 1600.
    private nonisolated static let sides = [128, 256, 512, maxPixels]

    /// The smallest of `sides` that covers `pixels`.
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

    func image(for url: URL, side: Int = maxPixels) async -> UIImage? {
        if let image = cached(url, side: side) { return image }
        let key = Self.key(url, side)
        if let pending = inFlight[key] { return await pending.value }

        let task = Task { await self.fetch(url, side: side) }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image {
            // What it takes up drawn: four bytes a pixel.
            let pixels = image.size.width * image.scale * image.size.height * image.scale
            memory.setObject(image, forKey: key as NSString, cost: Int(pixels) * 4)
        }
        return image
    }

    /// The copy on disk, without a word to the site, while it was checked
    /// lately. Otherwise the network first, so a new picture shows up, and
    /// the copy on disk when that fails.
    private func fetch(_ url: URL, side: Int) async -> UIImage? {
        if freshness.isFresh(url), let image = await load(url, side: side, policy: .returnCacheDataDontLoad) {
            return image
        }
        if let image = await load(url, side: side, policy: .useProtocolCachePolicy) {
            freshness.mark(url)
            saveFreshness()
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

    /// Written a moment later, once: a screen of faces marks one after
    /// another.
    private func saveFreshness() {
        guard !savingFreshness else { return }
        savingFreshness = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            savingFreshness = false
            guard let data = try? JSONEncoder().encode(freshness) else { return }
            try? data.write(to: freshnessFile, options: .atomic)
        }
    }

    /// The longest side a picture is kept at, in pixels: more than any
    /// screen draws one (a post's picture, the width of a large phone).
    nonisolated static let maxPixels = 1600

    /// The picture, decoded here and now, off the main actor, and no larger
    /// than maxPixels. UIImage(data:) puts the decoding off until the picture
    /// is first drawn, which is on the main thread, in the middle of a
    /// scroll; and kept a photo at whatever size it was uploaded.
    private nonisolated static func decode(_ data: Data, side: Int) -> UIImage? {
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
    /// The longest side it is drawn at, in pixels, or nil for a picture of
    /// any size (a post's).
    var pixels: CGFloat?
    let placeholder: Placeholder

    /// The picture last loaded, with the URL it is for.
    @State private var loaded: (url: URL, image: UIImage)?

    init(url: URL?, pixels: CGFloat? = nil, @ViewBuilder placeholder: () -> Placeholder) {
        self.url = url
        self.pixels = pixels
        self.placeholder = placeholder()
    }

    private var side: Int { ImageStore.side(for: pixels) }

    /// Only ever the picture for `url`. The one loaded for the URL before it
    /// showed until the new one arrived: a moment of someone else's face.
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
        .task(id: url) {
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

/// A round profile picture.
struct Avatar: View {
    let url: URL?
    var size: CGFloat = 40
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        RemoteImage(url: url, pixels: size * displayScale) {
            Image(systemName: "person.crop.circle.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(.secondary)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// A square frame that grows with the player's text size, for a symbol's
/// tile beside text, so the symbol never outgrows its tile.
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

/// One line at the usual text sizes; at the accessibility sizes, room to
/// wrap rather than cut a name or a title short.
private struct OneLineUntilLargeText: ViewModifier {
    let lines: Int
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        content.lineLimit(size.isAccessibilitySize ? lines : 1)
    }
}

extension View {
    func oneLineUntilLargeText(_ lines: Int = 3) -> some View {
        modifier(OneLineUntilLargeText(lines: lines))
    }
}

#Preview("Components") {
    ScrollView {
        VStack(spacing: 16) {
            Card("Experience", systemImage: "star.fill", tint: Palette.experience, aside: "1,240 XP") {
                Meter(value: 64, tint: Palette.experience)
            }
            StatTile(title: "Peppers", value: 1234, suffix: "k", systemImage: "flame.fill", tint: Palette.peppers)
            OfflineNotice(isOnline: false, updatedAt: .now.addingTimeInterval(-600), refreshFailed: false)
            OfflineNotice(isOnline: true, updatedAt: .now, refreshFailed: true, retry: {})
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
