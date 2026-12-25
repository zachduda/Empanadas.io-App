import SwiftUI
import XCTest
@testable import Empanadas

/// Temporary: where the time goes at the largest text size.
@MainActor
final class LayoutProbeTests: XCTestCase {
    private func say(_ text: String) {
        print("PROBE \(Date().formatted(.dateTime.hour().minute().second())) \(text)")
    }

    private func milliseconds(_ duration: Duration) -> String {
        String(format: "%.1f", Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15)
    }

    private func cost(_ name: String, _ view: some View) {
        for size in [DynamicTypeSize.large, .accessibility5] {
            let clock = ContinuousClock()
            let host = UIHostingController(rootView: view.dynamicTypeSize(size))
            var result = CGSize.zero
            let first = clock.measure { result = host.sizeThatFits(in: CGSize(width: 330, height: CGFloat.infinity)) }
            let more = clock.measure {
                for width in 331...340 { result = host.sizeThatFits(in: CGSize(width: CGFloat(width), height: .infinity)) }
            }
            say("\(name) [\(size)] first \(milliseconds(first)) ms, ten more \(milliseconds(more)) ms -> \(Int(result.width))x\(Int(result.height))")
        }
    }

    func testPieces() {
        let brand = Font.brand(.headline, .semibold)
        cost("warm up", Text("Experience").font(brand))
        cost("Text", Text("Experience").font(brand))
        cost("Text shrinking", Text("Experience").font(brand).oneLineUntilLargeText(scale: 0.6))
        cost("WrappingText", WrappingText("Experience").font(brand))
        cost("WholeWords", WholeWords("Experience").font(brand))
        cost("WholeWords two words", WholeWords("Grand Empanada").font(brand))
        cost("WholeWords shrinking", WholeWords("Hey tester 👋").font(.brand(.title, .extraBold)).oneLineUntilLargeText(scale: 0.6))
        cost("WholeWords too long", WholeWords("Supercalifragilisticexpialidocious").font(brand))
        cost("EndsRow of texts", EndsRow { Text("Experience").font(brand) } trailing: { Text("733 XP") })
        cost("EndsRow of WholeWords", EndsRow { WholeWords("Experience").font(brand) } trailing: { Text("733 XP") })
        cost("Card", Card("Experience", systemImage: "star.fill", aside: "733 XP") { Text("One") })
        cost("Card no aside", Card("Experience", systemImage: "star.fill") { Text("One") })
        cost("three cards", VStack { ForEach(0..<3) { _ in Card("Experience", systemImage: "star.fill", aside: "733 XP") { Text("One") } } })
        cost("masonry of three cards", MasonryColumns(minColumnWidth: 340) {
            ForEach(0..<3) { _ in Card("Experience", systemImage: "star.fill", aside: "733 XP") { Text("One") } }
        })
        cost("StatTile", StatTile(title: "Lifetime Spins", value: 280_412, systemImage: "flame.fill", tint: .red, opens: true))
        cost("five tiles", BalancedGrid(minItemWidth: 320, spacing: 12) {
            ForEach(0..<5) { _ in StatTile(title: "Lifetime Spins", value: 280_412, systemImage: "flame.fill", tint: .red, opens: true) }
        })
        cost("bordered button", Button { } label: { Text("See all 6 friends").frame(maxWidth: .infinity) }.buttonStyle(.readableBordered))
        cost("wave banner", Text("Hey").padding(20).frame(maxWidth: .infinity).waveBanner())
    }

    func testScreens() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let wasSignedIn = UserDefaults.standard.bool(forKey: Preferences.signedInKey)
        defer {
            OfflineStore.clear()
            UserDefaults.standard.set(wasSignedIn, forKey: Preferences.signedInKey)
        }
        for size in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge, .large, .accessibilityExtraExtraExtraLarge] {
            for name in ["home", "profile", "updates", "messages"] {
                DemoData.seed()
                UserDefaults.standard.set(true, forKey: Preferences.signedInKey)
                let model = AppModel(account: AccountAPI(protocolClasses: [DemoSite.self]))
                switch name {
                case "profile": model.homePath.append(ProfileRoute.player(id: nil, name: nil))
                case "updates": model.homePath.append(UpdatesRoute.all)
                case "messages": model.selectedTab = .messages
                case "games": model.selectedTab = .games
                default: break
                }
                let host = UIHostingController(rootView: MainTabView().environment(model).environment(\.scenePhase, .active)
                    .labeledContentStyle(ReadableValues()))
                host.traitOverrides.preferredContentSizeCategory = size
                let window = UIWindow(windowScene: scene)
                window.rootViewController = host
                window.isHidden = false
                say("begin \(name) \(size.rawValue)")
                let clock = ContinuousClock()
                let start = clock.now
                var longest = Duration.zero, blocked = Duration.zero, late = Duration.zero, turns = 0
                while clock.now - start < .seconds(6) {
                    let before = clock.now
                    try await Task.sleep(for: .milliseconds(5))
                    let gap = clock.now - before
                    turns += 1
                    longest = max(longest, gap)
                    if gap > .milliseconds(40) {
                        blocked += gap
                        if before - start > .seconds(3) { late += gap }
                    }
                }
                say("end \(name) \(size.rawValue): longest \(milliseconds(longest)) ms, blocked \(milliseconds(blocked)) ms, after 3 s \(milliseconds(late)) ms, turns \(turns)")
                window.isHidden = true
                window.rootViewController = nil
            }
        }
    }
}
