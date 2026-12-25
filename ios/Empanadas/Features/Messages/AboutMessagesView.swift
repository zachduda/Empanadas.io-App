import SwiftUI

/// Shown once after the first sign-in on a new install, and from Message Settings > About Messages.
enum AboutMessages {
    static let seenKey = "messages.aboutSeen"

    /// An install from before this screen has already signed in at some point, so it isn't shown there.
    static func markExistingInstall() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: seenKey) == nil else { return }
        defaults.set(defaults.object(forKey: Preferences.signedInKey) != nil, forKey: seenKey)
    }

    static var seen: Bool {
        get { UserDefaults.standard.bool(forKey: seenKey) }
        set { UserDefaults.standard.set(newValue, forKey: seenKey) }
    }

    struct Point: Identifiable {
        let symbol: String
        let color: Color
        let title: String
        let text: String
        var id: String { title }
    }

    static let points: [Point] = [
        Point(symbol: "person.2.fill", color: Palette.friends, title: String(localized: "Just You and Your Friends"),
              text: String(localized: "Message any player you're friends with. Chats stay between the two of you.")),
        Point(symbol: "lock.fill", color: .green, title: String(localized: "Private by Default"),
              text: String(localized: "New conversations are end-to-end encrypted when you and your friend both have it on, and it starts on. Messages are locked on your device and only unlocked on yours and theirs. Not even Empanadas.io can read them.")),
        Point(symbol: "key.fill", color: .orange, title: String(localized: "Your Keys Stay With You"),
              text: String(localized: "Each of your devices has its own key, kept in its secure keychain. To add a new device, approve it from one you already have with a short code or QR code. You'll also see a note when a new device joins a conversation.")),
        Point(symbol: "arrow.clockwise.icloud.fill", color: .blue, title: String(localized: "Getting Your Messages Back"),
              text: String(localized: "Turn on Message Backup in Message Settings > Security, with your passkey or a PIN, and a new phone or computer can restore your messages. You can also approve a new device from one you already have.")),
        Point(symbol: "slider.horizontal.3", color: .indigo, title: String(localized: "You're in Control"),
              text: String(localized: "Read receipts and the typing indicator are on to start. Change them anytime in Message Settings. For real nerds, extra security settings are available in Security > 'Advanced'.")),
        Point(symbol: "hand.raised.fill", color: Palette.peppers, title: String(localized: "Keep It Friendly"),
              text: String(localized: "Mute, block or report anyone. A report shares only that message with Empanadas.io so we can check it, even in an encrypted chat.")),
    ]
}

struct AboutMessagesView: View {
    let done: () -> Void
    /// The badge grows with the text around it.
    @ScaledMetric(relativeTo: .largeTitle) private var badge: CGFloat = 88

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                header
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(AboutMessages.points) { PointRow(point: $0) }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 40)
            .padding(.bottom, 24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                Haptics.play("light")
                done()
            } label: {
                Text("Got It")
                    .font(.headline)
                    .frame(maxWidth: 520)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
        .interactiveDismissDisabled()
    }

    private var header: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: badge * 0.27, style: .continuous)
                    .fill(LinearGradient(colors: [Palette.bannerTop, Palette.bannerBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: badge, height: badge)
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: badge * 0.43, weight: .semibold))
                    .foregroundStyle(.white)
                Image(systemName: "lock.circle.fill")
                    .font(.system(size: badge * 0.34))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .green)
                    .offset(x: badge * 0.43, y: badge * 0.43)
            }
            .accessibilityHidden(true)
            Text("About Messages")
                .font(.brand(.largeTitle, .extraBold))
                .multilineTextAlignment(.center)
            Text("Chat with friends, privately. Here's how it works.")
                .font(.body)
                .foregroundStyle(Palette.secondaryText)
                .multilineTextAlignment(.center)
        }
    }
}

private struct PointRow: View {
    let point: AboutMessages.Point
    @ScaledMetric(relativeTo: .headline) private var iconSize: CGFloat = 44
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        layout {
            Image(systemName: point.symbol)
                .font(.system(size: iconSize * 0.45, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: iconSize, height: iconSize)
                .background(point.color.gradient, in: RoundedRectangle(cornerRadius: iconSize * 0.27, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                WholeWords(point.title)
                    .font(.brand(.headline, .bold))
                Text(point.text)
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
