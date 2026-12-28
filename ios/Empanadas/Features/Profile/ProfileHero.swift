import SwiftUI

struct ProfileHighlight: Identifiable {
    enum Kind { case friends, xp, peppers }
    let kind: Kind
    let value: Int
    let label: String
    let spoken: String
    var id: Kind { kind }
}

extension PlayerProfile {
    /// Under the name, if two or more. The cards leave out what it already shows.
    var highlights: [ProfileHighlight] {
        var items: [ProfileHighlight] = []
        if let friends {
            let total = friends.total
            items.append(ProfileHighlight(kind: .friends, value: total, label: total == 1 ? String(localized: "Friend") : String(localized: "Friends"),
                                          spoken: String(localized: "\(total) friends")))
        }
        if let xp {
            items.append(ProfileHighlight(kind: .xp, value: xp.total, label: "XP",
                                          spoken: String(localized: "\(xp.total.formatted()) XP")))
        }
        if let peppers = stats?.peppers.current {
            items.append(ProfileHighlight(kind: .peppers, value: peppers, label: peppers == 1 ? String(localized: "Pepper") : String(localized: "Peppers"),
                                          spoken: String(localized: "\(peppers) peppers")))
        }
        return items.count >= 2 ? items : []
    }

    func showsHighlight(_ kind: ProfileHighlight.Kind) -> Bool {
        highlights.contains { $0.kind == kind }
    }
}

/// On the site's wave banner: centred on a phone, as the site's profile is, the picture beside the name once there is room. Under it, on someone else's, Add Friend or where the two stand; then friends, experience and peppers at a glance; then the status line.
struct ProfileHero: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var textSize
    let data: PlayerProfile
    let profile: ProfileModel
    let editBio: () -> Void
    let remove: (Removal) -> Void

    private var player: PlayerProfile.Player { data.player }
    private var centred: Bool { sizeClass != .regular }

    private var identityLayout: AnyLayout {
        centred ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(spacing: 24))
    }

    var body: some View {
        VStack(alignment: centred ? .center : .leading, spacing: 18) {
            identityLayout {
                picture
                VStack(alignment: centred ? .center : .leading, spacing: 8) {
                    name
                    meta
                }
                .multilineTextAlignment(centred ? .center : .leading)
            }

            if !data.isSelf {
                BannerFriendActions(data: data, profile: profile, remove: remove, centred: centred)
            }

            if !highlights.isEmpty {
                highlightStrip
            }

            bio
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, alignment: centred ? .center : .leading)
        .waveBanner()
    }

    @ViewBuilder
    private var picture: some View {
        let avatar = BannerAvatar(url: player.pictureURL, size: centred ? 108 : 128)
        if data.isSelf {
            NavigationLink {
                WebDestination(url: SiteURLs.profilePicture, title: String(localized: "Profile Picture"))
                    .onAppear { profile.invalidate() }
            } label: {
                avatar
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "camera.fill")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(Palette.bannerTop)
                            .scaledSquare(30, relativeTo: .footnote)
                            .background(.white, in: Circle())
                            .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                            // Or it covers the picture, which doesn't grow with the text.
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    }
            }
            .buttonStyle(.plain)
            .disabled(!model.isOnline)
            .accessibilityLabel("Change profile picture")
        } else {
            avatar
        }
    }

    private var name: some View {
        HStack(spacing: 8) {
            WholeWords(player.username)
                .font(.brand(centred ? .title : .largeTitle, .extraBold))
                .oneLineUntilLargeText(scale: 0.5)
            if player.admin {
                Image(systemName: "crown.fill")
                    .font(.title3)
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Administrator")
            }
            if player.supporter {
                Image(systemName: "heart.fill")
                    .font(.title3)
                    .foregroundStyle(Color(hex: 0xFA8072))
                    .accessibilityLabel("Supporter")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var meta: some View {
        if player.isPrivate {
            Label("Private Profile", systemImage: "lock.fill")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.black.opacity(0.25), in: Capsule())
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { metaItems }
                VStack(spacing: 6) { metaItems }
            }
        }
    }

    @ViewBuilder
    private var metaItems: some View {
        if let month = player.memberSinceMonth {
            Text("Member since \(Text(month).bold())")
                .font(.subheadline)
                .opacity(0.9)
        }
        if let presence = player.presence {
            PresencePill(presence: presence)
        }
    }

    // MARK: Highlights

    private var highlights: [ProfileHighlight] { data.highlights }

    private var highlightStrip: some View {
        let stacked = textSize.isAccessibilitySize
        let strip = stacked ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 0))
        let highlight = stacked ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8)) : AnyLayout(VStackLayout(spacing: 0))
        return strip {
            ForEach(Array(highlights.enumerated()), id: \.element.id) { index, item in
                if index > 0, !stacked {
                    Rectangle()
                        .fill(.white.opacity(0.25))
                        .frame(width: 1)
                        .padding(.vertical, 4)
                        .accessibilityHidden(true)
                }
                highlight {
                    Text(item.value, format: .number)
                        .font(.brand(.title3, .extraBold))
                        .lineLimit(1)
                        .shrinksToFitWidth(0.6)
                        .contentTransition(.numericText(value: Double(item.value)))
                    Text(item.label)
                        .font(.caption.weight(.semibold))
                        .opacity(0.8)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(item.spoken)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 10)
        .padding(.horizontal, 4)
        .frame(maxWidth: centred ? .infinity : 460)
        .bannerInset(cornerRadius: 16)
    }

    // MARK: Status

    @ViewBuilder
    private var bio: some View {
        if data.isSelf {
            if player.emailVerified == false {
                VStack(alignment: centred ? .center : .leading, spacing: 10) {
                    Text("Verify your email to set a status.")
                        .font(.subheadline)
                    NavigationLink {
                        WebDestination(url: SiteURLs.verifyEmail, title: String(localized: "Verify Email"))
                            .onAppear { profile.invalidate() }
                    } label: {
                        Label("Verify Email", systemImage: "envelope.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Palette.bannerTop)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.isOnline)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: centred ? .center : .leading)
                .bannerInset()
            } else {
                Button(action: editBio) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let text = player.bio {
                            Text(text)
                                .multilineTextAlignment(.leading)
                        } else {
                            Text("Set Your Status…").opacity(0.9)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "pencil")
                            .font(.subheadline.weight(.semibold))
                            .opacity(0.75)
                    }
                    .font(.subheadline)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!model.isOnline)
                .accessibilityLabel(player.bio.map { String(localized: "Status: \($0)") } ?? String(localized: "Set your status"))
                .accessibilityHint("Edits your status")
            }
        } else if let text = player.bio {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "quote.opening")
                    .font(.caption.weight(.bold))
                    .opacity(0.6)
                    .accessibilityHidden(true)
                Text(text)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else if player.isPrivate {
            Text("Only \(player.username)'s friends can see the rest of this profile.")
                .font(.subheadline)
        }
    }
}

private struct PresencePill: View {
    let presence: PlayerProfile.Presence

    var body: some View {
        HStack(spacing: 5) {
            PresenceDot(state: presence.state)
                .scaledSquare(8, relativeTo: .caption)
            Text(PresenceWords.seen(presence.label, state: presence.state) ?? PresenceDot.name(for: presence.state))
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.black.opacity(0.25), in: Capsule())
    }
}

/// Frosted glass, so a picture behind it only just shows through.
struct PresenceDot: View {
    let state: String?

    var body: some View {
        Circle()
            .fill(.ultraThinMaterial)
            .overlay { Circle().fill(color.opacity(0.85)) }
    }

    static func name(for state: String?) -> String {
        switch state {
        case "online": String(localized: "Online")
        case "idle": String(localized: "Idle")
        default: String(localized: "Offline")
        }
    }

    private var color: Color {
        switch state {
        case "online": Palette.online
        case "idle": Palette.idle
        default: .gray
        }
    }
}

extension Avatar {
    /// The dot grows with the picture, which doesn't grow with the text. Nothing for nil, a state the site doesn't tell.
    func presence(_ state: String?, ring: Color = Color(uiColor: .secondarySystemGroupedBackground)) -> some View {
        overlay(alignment: .bottomTrailing) {
            if let state {
                PresenceDot(state: state)
                    .frame(width: size * 0.28, height: size * 0.28)
                    .overlay(Circle().stroke(ring, lineWidth: 2))
            }
        }
    }
}

/// On someone else's banner, where it is seen first: white for what moves things forward, outlined for the rest. Letting a friend go and taking a request back are in a menu and asked again before they happen. Under them, profile.php's words for where the two stand.
private struct BannerFriendActions: View {
    @Environment(AppModel.self) private var model
    let data: PlayerProfile
    let profile: ProfileModel
    let remove: (Removal) -> Void
    let centred: Bool

    /// Which of Accept and Decline was pressed, so only it spins.
    @State private var accepting = true

    private var player: PlayerProfile.Player { data.player }
    private var working: Bool { profile.working == player.id }

    var body: some View {
        VStack(alignment: centred ? .center : .leading, spacing: 8) {
            buttons
                // Messages opens offline from what it kept.
                .disabled(profile.working != nil || (!model.isOnline && data.relationship != .friends))
            if let message {
                Text(message)
                    .font(.footnote)
                    .multilineTextAlignment(centred ? .center : .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: centred ? .center : .leading)
    }

    /// None for friends: the button says.
    private var message: String? {
        let name = player.username
        switch data.relationship {
        case .friends:
            return nil
        case .incoming:
            return String(localized: "\(name) wants to be your friend.")
        case .outgoing:
            return player.isPrivate
                ? String(localized: "You'll be able to see \(name)'s profile once they accept your friend request.")
                : String(localized: "Waiting on \(name) to accept your friend request.")
        case .me, .stranger:
            if !data.acceptsRequests {
                return String(localized: "It looks like \(name) has turned off new friend requests for now. Bummer!")
            }
            return player.isPrivate
                ? String(localized: "You aren't able to view \(name)'s profile until you're friends.")
                : String(localized: "Become friends to see when \(name) is online.")
        }
    }

    @ViewBuilder
    private var buttons: some View {
        switch data.relationship {
        case .friends:
            // One row; then with Friends as an icon; then Friends on its own row; then a full stack.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    messageButton
                    challengeButton
                    friendsMenu(compact: false)
                }
                HStack(spacing: 8) {
                    messageButton
                    challengeButton
                    friendsMenu(compact: true)
                }
                VStack(alignment: centred ? .center : .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        messageButton
                        challengeButton
                    }
                    friendsMenu(compact: false)
                }
                VStack(alignment: centred ? .center : .leading, spacing: 10) {
                    messageButton
                    challengeButton
                    friendsMenu(compact: false)
                }
            }
        case .incoming:
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { answerButtons }
                VStack(alignment: centred ? .center : .leading, spacing: 10) { answerButtons }
            }
        case .outgoing:
            Menu {
                Button(role: .destructive) {
                    remove(Removal(playerID: player.id, username: player.username, isRequest: true))
                } label: {
                    Label("Cancel Request", systemImage: "xmark")
                }
            } label: {
                outlined(String(localized: "Request Sent"), systemImage: "paperplane.fill", more: true, spinning: working)
            }
            .accessibilityHint("Offers to cancel the request")
        case .me, .stranger:
            if data.acceptsRequests {
                Button {
                    Task { await profile.addFriend(player.id, app: model) }
                } label: {
                    filled(String(localized: "Add Friend"), systemImage: "person.badge.plus", spinning: working)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var answerButtons: some View {
        Button {
            accepting = true
            Task { await profile.answer(player.id, accept: true, app: model) }
        } label: {
            filled(String(localized: "Accept"), systemImage: "checkmark", spinning: working && accepting)
        }
        .buttonStyle(.plain)
        Button {
            accepting = false
            Task { await profile.answer(player.id, accept: false, app: model) }
        } label: {
            outlined(String(localized: "Decline"), systemImage: "xmark", spinning: working && !accepting)
        }
        .buttonStyle(.plain)
    }

    private var messageButton: some View {
        NavigationLink(value: MessagesRoute.conversation(id: player.id, name: player.username)) {
            filled(String(localized: "Message"), systemImage: "bubble.left.fill")
        }
        .buttonStyle(.plain)
        .disabled(player.id.isEmpty)
        .accessibilityLabel("Message \(player.username)")
    }

    private var challengeButton: some View {
        Button {
            if let id = PlayerID.raw(player.id) { model.navigate(to: .game(.tower, .challenge(id))) }
        } label: {
            outlined(String(localized: "Challenge"), systemImage: "bolt.fill")
        }
        .buttonStyle(.plain)
        .disabled(!PlayerID.isValid(player.id) || !model.isOnline)
        .accessibilityLabel("Challenge \(player.username) to Tower Versus")
    }

    private func friendsMenu(compact: Bool) -> some View {
        Menu {
            Button(role: .destructive) {
                remove(Removal(playerID: player.id, username: player.username, isRequest: false))
            } label: {
                Label("Unfriend", systemImage: "person.badge.minus")
            }
        } label: {
            outlined(String(localized: "Friends"), systemImage: "person.2.fill", more: !compact, iconOnly: compact, spinning: working)
        }
        .disabled(!model.isOnline)
        .accessibilityLabel("Friends with \(player.username)")
        .accessibilityHint("Offers to unfriend them")
    }

    private func filled(_ title: String, systemImage: String, spinning: Bool = false) -> some View {
        label(title, systemImage: systemImage, more: false, iconOnly: false, spinning: spinning,
              spinner: Palette.bannerTop)
            .font(.subheadline.weight(.bold))
            .foregroundStyle(Palette.bannerTop)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.white, in: Capsule())
            .contentShape(Capsule())
    }

    private func outlined(_ title: String, systemImage: String, more: Bool = false, iconOnly: Bool = false,
                          spinning: Bool = false) -> some View {
        label(title, systemImage: systemImage, more: more, iconOnly: iconOnly, spinning: spinning, spinner: .white)
            .foregroundStyle(.white)
            .bannerCapsule()
    }

    /// The spinner sits over the label rather than in its place, so the button keeps its size.
    private func label(_ title: String, systemImage: String, more: Bool, iconOnly: Bool, spinning: Bool,
                       spinner: Color) -> some View {
        HStack(spacing: 6) {
            if iconOnly {
                Label(title, systemImage: systemImage).labelStyle(.iconOnly)
            } else {
                Label(title, systemImage: systemImage)
            }
            if more {
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .accessibilityHidden(true)
            }
        }
        .lineLimit(1)
        .fixedSize()
        .opacity(spinning ? 0 : 1)
        .overlay {
            if spinning {
                ProgressView()
                    .tint(spinner)
                    .accessibilityLabel("Working")
            }
        }
    }
}
