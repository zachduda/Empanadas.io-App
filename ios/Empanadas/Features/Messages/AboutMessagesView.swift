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
        Point(symbol: "person.2.fill", color: Palette.friends, title: "Just You and Your Friends",
              text: "Message any player you're friends with. Chats stay between the two of you."),
        Point(symbol: "lock.fill", color: .green, title: "Private by Default",
              text: "New conversations are end-to-end encrypted when you and your friend both have it on, and it starts on. Messages are locked on your device and only unlocked on yours and theirs. Not even Empanadas.io can read them."),
        Point(symbol: "key.fill", color: .orange, title: "Your Keys Stay With You",
              text: "Each of your devices has its own key, kept in its secure keychain. To add a new device, approve it from one you already have with a short code or QR code. You'll also see a note when a new device joins a conversation."),
        Point(symbol: "arrow.clockwise.icloud.fill", color: .blue, title: "Getting Your Messages Back",
              text: "Turn on Message Backup with a PIN of 6 or more digits to restore your messages on a new device. Save it to iCloud Keychain too, and your other Apple devices can restore without the PIN. You can also restore from another device of yours, or ask a friend to send their copy. Without one of these, older encrypted messages can't be opened on a new device."),
        Point(symbol: "slider.horizontal.3", color: .indigo, title: "You're in Control",
              text: "Read receipts, the typing indicator and encryption for new conversations are all on to start. Change them anytime in Message Settings. Turn encryption on or off for one conversation from its menu, and you'll both see a note."),
        Point(symbol: "hand.raised.fill", color: Palette.peppers, title: "Keep It Friendly",
              text: "Mute, block or report anyone. A report shares only that message with Empanadas.io so we can check it, even in an encrypted chat."),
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
            .tint(.blue)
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
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }
}

private struct PointRow: View {
    let point: AboutMessages.Point
    @ScaledMetric(relativeTo: .headline) private var iconSize: CGFloat = 44

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: point.symbol)
                .font(.system(size: iconSize * 0.45, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: iconSize, height: iconSize)
                .background(point.color.gradient, in: RoundedRectangle(cornerRadius: iconSize * 0.27, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(point.title)
                    .font(.brand(.headline, .bold))
                Text(point.text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
