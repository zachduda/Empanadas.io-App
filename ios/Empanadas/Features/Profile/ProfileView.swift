import SwiftUI

/// What the site's /v2/profile/<id> shows, read from /v2/app/profile.php (ProfileModel). The player's own (My Profile) also answers friend requests, lets friends go and edits the status line; anyone else's has Add Friend.
struct ProfileView: View {
    @Environment(AppModel.self) private var model
    @State private var profile: ProfileModel
    /// Until the profile has loaded.
    let name: String?

    @State private var editingBio = false
    @State private var pulling = false
    @State private var removing: Removal?

    init(id: String?, name: String? = nil) {
        _profile = State(initialValue: ProfileModel(id: id))
        self.name = name
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let data = profile.profile {
                    OfflineNotice(isOnline: model.isOnline, updatedAt: profile.updatedAt,
                                  refreshFailed: profile.error != nil && profile.error != .signedOut,
                                  connecting: profile.isSlow && !pulling) {
                        Task { await profile.load(app: model) }
                    }
                    ProfileContent(data: data, profile: profile,
                                   editBio: { editingBio = true },
                                   remove: { removing = $0 })
                } else if profile.isMissing {
                    missing
                } else if let error = profile.error, !profile.isLoading {
                    loadFailed(error)
                } else {
                    ProgressView()
                        .controlSize(.large)
                        .frame(maxWidth: .infinity, minHeight: 320)
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
            .readableWidth(ReadableWidth.wide)
            .animation(.smooth, value: profile.profile)
            .animation(.smooth, value: profile.isSlow)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .refreshable {
            pulling = true
            defer { pulling = false }
            await profile.load(app: model)
            Haptics.play(profile.error == nil ? "light" : "error")
        }
        // Each time it comes back on screen, unless fresh. Someone else's, read earlier this session, shows at once and is good for a minute.
        .task { await profile.load(app: model, maxAge: profile.id == nil ? 15 : CacheAge.profile) }
        .onChange(of: model.isOnline) { _, online in
            if online { Task { await profile.load(app: model) } }
        }
        .navigationDestination(isPresented: $profile.needsCaptcha) {
            WebDestination(url: SiteURLs.page("/v2/captcha"), title: String(localized: "Quick Check"))
        }
        .alert("Couldn't Do That", isPresented: Binding(
            get: { profile.actionError != nil && !editingBio },
            set: { if !$0 { profile.actionError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(profile.actionError ?? "")
        }
        .confirmationDialog(removing?.question ?? "", isPresented: Binding(
            get: { removing != nil },
            set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { target in
            Button(target.action, role: .destructive) {
                Task { await profile.remove(target.playerID, app: model) }
            }
        } message: { target in
            Text(target.detail)
        }
        .closesOnNavigation($editingBio)
        .sheet(isPresented: $editingBio) {
            BioEditor(profile: profile, current: profile.profile?.player.bio)
                .presentationDetents([.medium, .large])
        }
    }

    private var title: String {
        if let player = profile.profile?.player {
            return player.isSelf ? String(localized: "My Profile") : player.username
        }
        if profile.id == nil { return String(localized: "My Profile") }
        return name ?? String(localized: "Profile")
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if let data = profile.profile {
            if data.isSelf {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: ProfileRoute.findFriends) {
                        Image(systemName: "person.badge.plus")
                    }
                    .accessibilityLabel("Find Friends")
                }
            }
            if let url = data.webURL {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: url, preview: SharePreview(String(localized: "\(data.player.username) on Empanadas.io"),
                                                               image: Image("LaunchLogo"))) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share Profile")
                }
            }
        }
    }

    private var missing: some View {
        ContentUnavailableView {
            Label("Poof! They're Gone.", systemImage: "person.crop.circle.badge.questionmark")
        } description: {
            Text("This player couldn't be found. Their account may have been deactivated.")
        } actions: {
            NavigationLink(value: ProfileRoute.findFriends) {
                Text("Find Friends")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.top, 60)
    }

    private func loadFailed(_ error: AccountError) -> some View {
        ContentUnavailableView {
            Label(model.isOnline ? String(localized: "Couldn't Load This Profile") : String(localized: "You're Offline"),
                  systemImage: model.isOnline ? "exclamationmark.triangle" : "wifi.slash")
        } description: {
            Text(model.isOnline ? error.localizedDescription : String(localized: "Profiles show up here once you're back online."))
        } actions: {
            if model.isOnline {
                Button("Try Again") { Task { await profile.load(app: model) } }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.top, 60)
    }
}

struct Removal: Identifiable {
    let playerID: String
    let username: String
    let isRequest: Bool

    var id: String { playerID }

    var question: String {
        isRequest ? String(localized: "Cancel your friend request to \(username)?") : String(localized: "Unfriend \(username)?")
    }

    var action: String {
        isRequest ? String(localized: "Cancel Request") : String(localized: "Unfriend")
    }

    /// pendingFriend() in profile.js.
    var detail: String {
        isRequest
            ? String(localized: "You can send another one later.")
            : String(localized: "You'll no longer be able to see parts of their profile. They won't be notified. To be friends again, you'll need to send a new request.")
    }
}

// MARK: - Content

fileprivate struct ProfileHighlight: Identifiable {
    enum Kind { case friends, xp, peppers }
    let kind: Kind
    let value: Int
    let label: String
    let spoken: String
    var id: Kind { kind }
}

fileprivate extension PlayerProfile {
    /// Under the name, if two or more. The cards leave out what it already shows.
    var highlights: [ProfileHighlight] {
        var items: [ProfileHighlight] = []
        if let friends {
            let total = friends.total
            items.append(ProfileHighlight(kind: .friends, value: total, label: total == 1 ? String(localized: "Friend") : String(localized: "Friends"),
                                          spoken: total == 1 ? String(localized: "1 friend") : String(localized: "\(total.formatted()) friends")))
        }
        if let xp {
            items.append(ProfileHighlight(kind: .xp, value: xp.total, label: "XP",
                                          spoken: String(localized: "\(xp.total.formatted()) XP")))
        }
        if let peppers = stats?.peppers.current {
            items.append(ProfileHighlight(kind: .peppers, value: peppers, label: peppers == 1 ? String(localized: "Pepper") : String(localized: "Peppers"),
                                          spoken: peppers == 1 ? String(localized: "1 pepper") : String(localized: "\(peppers.formatted()) peppers")))
        }
        return items.count >= 2 ? items : []
    }

    func showsHighlight(_ kind: ProfileHighlight.Kind) -> Bool {
        highlights.contains { $0.kind == kind }
    }
}

private struct ProfileContent: View {
    @Environment(AppModel.self) private var model
    let data: PlayerProfile
    let profile: ProfileModel
    let editBio: () -> Void
    let remove: (Removal) -> Void

    var body: some View {
        VStack(spacing: 16) {
            ProfileHero(data: data, profile: profile, editBio: editBio, remove: remove)

            MasonryColumns(minColumnWidth: 340) {
                if let comparison = FriendComparison(data, with: model.dashboard.data) {
                    ComparisonCard(comparison: comparison, username: data.player.username)
                }
                if let friends = data.friends {
                    ProfileFriendsCard(data: data, friends: friends, profile: profile, remove: remove)
                }
                if let xp = data.xp {
                    ProfileExperienceCard(xp: xp, showsTotal: !data.showsHighlight(.xp),
                                          days: data.player.memberSinceMonth == nil ? data.player.days : nil)
                }
                if data.player.isPrivate {
                    PrivateCard(data: data)
                } else if let stats = data.stats {
                    ProfileStatsCard(stats: stats, username: data.player.username, isSelf: data.isSelf)
                }
                if let sign = data.player.starSign {
                    StarSignCard(sign: sign)
                }
            }
        }
    }
}

/// On the site's wave banner: centred on a phone, as the site's profile is, the picture beside the name once there is room. Under it, on someone else's, Add Friend or where the two stand; then friends, experience and peppers at a glance; then the status line.
private struct ProfileHero: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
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
            Text(player.username)
                .font(.brand(centred ? .title : .largeTitle, .extraBold))
                .oneLineUntilLargeText()
                .minimumScaleFactor(0.5)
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
            Label("Private profile", systemImage: "lock.fill")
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
        HStack(spacing: 0) {
            ForEach(Array(highlights.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Rectangle()
                        .fill(.white.opacity(0.25))
                        .frame(width: 1)
                        .padding(.vertical, 4)
                        .accessibilityHidden(true)
                }
                VStack(spacing: 0) {
                    Text(item.value, format: .number)
                        .font(.brand(.title3, .extraBold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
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
                            Text("Set your status…").opacity(0.75)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "pencil")
                            .font(.subheadline.weight(.semibold))
                            .opacity(0.75)
                    }
                    .font(.subheadline)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else if player.isPrivate {
            Text("Only \(player.username)'s friends can see the rest of this profile.")
                .font(.subheadline)
                .opacity(0.85)
        }
    }
}

private struct PresencePill: View {
    let presence: PlayerProfile.Presence

    var body: some View {
        HStack(spacing: 5) {
            PresenceDot(state: presence.state)
                .frame(width: 8, height: 8)
            Text(presence.label.isEmpty ? PresenceDot.name(for: presence.state) : presence.label)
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
                    .opacity(0.85)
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
            // One row; then Challenge drops to its own row with Friends as an icon; then a full stack.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    messageButton
                    challengeButton
                    friendsMenu(compact: false)
                }
                VStack(alignment: centred ? .center : .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        messageButton
                        friendsMenu(compact: true)
                    }
                    challengeButton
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
            outlined(String(localized: "Friends"), systemImage: "person.2.fill", more: true, iconOnly: compact, spinning: working)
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
            .padding(.horizontal, 18)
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

private struct PrivateCard: View {
    let data: PlayerProfile

    private var note: String {
        let name = data.player.username
        switch data.relationship {
        case .outgoing: return String(localized: "You'll be able to see \(name)'s stats once your friend request gets approved.")
        case .incoming: return String(localized: "Accept \(name)'s friend request to view their stats!")
        default: return data.acceptsRequests ? String(localized: "Add \(name) as a friend to view their stats!") : String(localized: "Only \(name)'s friends can view their stats.")
        }
    }

    var body: some View {
        Card(String(localized: "Stats"), systemImage: "lock.fill", tint: .secondary) {
            Text(note)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .padding(.vertical, 12)
        }
    }
}

private struct ProfileFriendsCard: View {
    @Environment(AppModel.self) private var model
    let data: PlayerProfile
    let friends: PlayerProfile.Friends
    let profile: ProfileModel
    let remove: (Removal) -> Void
    @State private var query = ""
    @AppStorage("friends.onlineFirst") private var onlineFirst = true

    private static let searchableFrom = 6

    private var aside: String? {
        if data.showsHighlight(.friends) { return nil }
        return friends.total == 1 ? String(localized: "1 friend") : String(localized: "\(friends.total.formatted()) friends")
    }

    var body: some View {
        Card(data.isSelf ? String(localized: "Your Friends") : String(localized: "\(data.player.username)'s Friends"),
             systemImage: "person.2.fill", tint: Palette.friends, aside: aside) {
            if data.isSelf && !friends.incoming.isEmpty {
                group(String(localized: "Requests")) {
                    ForEach(friends.incoming) { row($0) }
                }
            }
            if data.isSelf && !friends.outgoing.isEmpty {
                group(String(localized: "Sent")) {
                    ForEach(friends.outgoing) { row($0) }
                }
            }

            if friends.accepted.isEmpty {
                VStack(spacing: 10) {
                    Text("Nobody is here, yet! 😭")
                        .foregroundStyle(.secondary)
                    if data.isSelf {
                        NavigationLink(value: ProfileRoute.findFriends) {
                            Label("Find People", systemImage: "magnifyingglass")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Palette.friends)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            } else {
                group(data.isSelf && friends.list.count > friends.accepted.count ? String(localized: "Friends") : nil) {
                    if friends.accepted.count >= Self.searchableFrom { finder }
                    let found = friends.accepted(matching: query, onlineFirst: onlineFirst)
                    ForEach(found) { row($0) }
                    if found.isEmpty {
                        Text("No friends match that name.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                }
            }

            if friends.total > friends.accepted.count {
                Text("Showing \(friends.accepted.count.formatted()) of \(friends.total.formatted()).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var finder: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search friends", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            Menu {
                Picker("Sort", selection: $onlineFirst) {
                    Text("Online First").tag(true)
                    Text("Name").tag(false)
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.friendsText)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Sort Friends")
        }
        .padding(.vertical, 4)
    }

    private func group<Content: View>(_ title: String?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title {
                Text(title.uppercased())
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            content()
        }
    }

    private func row(_ friend: PlayerProfile.Friend) -> some View {
        HStack(spacing: 10) {
            NavigationLink(value: ProfileRoute.player(id: friend.playerID, name: friend.username)) {
                FriendIdentity(friend: friend)
            }
            .buttonStyle(.plain)
            .disabled(friend.playerID.isEmpty)

            if data.isSelf {
                actions(friend)
                    .disabled(profile.working != nil || !model.isOnline)
            }
        }
        .padding(.vertical, 4)
    }

    /// 44 points to tap around it.
    private func answerLabel(_ systemImage: String, foreground: Color, background: Color) -> some View {
        Image(systemName: systemImage)
            .font(.subheadline.weight(.bold))
            .foregroundStyle(foreground)
            .scaledSquare(32, relativeTo: .subheadline)
            .background(background, in: Circle())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private func actions(_ friend: PlayerProfile.Friend) -> some View {
        if profile.working == friend.playerID {
            ProgressView()
        } else {
            switch friend.relation {
            case .incoming:
                HStack(spacing: 0) {
                    Button {
                        Task { await profile.answer(friend.playerID, accept: true, app: model) }
                    } label: {
                        answerLabel("checkmark", foreground: .white, background: Palette.flappy)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Accept \(friend.username)")
                    Button(role: .destructive) {
                        Task { await profile.answer(friend.playerID, accept: false, app: model) }
                    } label: {
                        answerLabel("xmark", foreground: .red, background: Color.red.opacity(0.15))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Decline \(friend.username)")
                }
            case .outgoing:
                Button {
                    remove(Removal(playerID: friend.playerID, username: friend.username, isRequest: true))
                } label: {
                    Text("Cancel")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.friendsText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Palette.friends.opacity(0.15), in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel request to \(friend.username)")
            case .friends, .me, .stranger:
                Menu {
                    Button(role: .destructive) {
                        remove(Removal(playerID: friend.playerID, username: friend.username, isRequest: false))
                    } label: {
                        Label("Unfriend", systemImage: "person.badge.minus")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More for \(friend.username)")
            }
        }
    }
}

private struct FriendIdentity: View {
    let friend: PlayerProfile.Friend

    private var detail: String? {
        switch friend.relation {
        case .incoming: return String(localized: "Wants to be friends")
        case .outgoing: return String(localized: "Request sent")
        default: return friend.label
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Avatar(url: friend.pictureURL, size: 38)
                .overlay(alignment: .bottomTrailing) {
                    if friend.state != nil {
                        PresenceDot(state: friend.state)
                            .scaledSquare(11, relativeTo: .caption)
                            .overlay(Circle().stroke(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 2))
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(friend.username)
                        .font(.subheadline.weight(.semibold))
                        .oneLineUntilLargeText()
                    if friend.isYou {
                        Text("You")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Palette.friends, in: Capsule())
                    }
                }
                if let detail, !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct ProfileExperienceCard: View {
    let xp: PlayerProfile.Experience
    /// Unless the banner already does.
    let showsTotal: Bool
    let days: Int?

    @State private var showsBreakdown = false
    @ScaledMetric(relativeTo: .title) private var badgeSize: CGFloat = 52

    var body: some View {
        Card(String(localized: "Experience"), systemImage: "star.fill", tint: Palette.experience) {
            HStack(spacing: 12) {
                Text(xp.icon.isEmpty ? "⭐️" : xp.icon)
                    .font(.title)
                    .frame(width: badgeSize, height: badgeSize)
                    .background(Palette.experience.opacity(0.15), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(xp.rank)
                        .font(.brand(.title3, .bold))
                        .oneLineUntilLargeText()
                        .minimumScaleFactor(0.7)
                    if !xp.range.isEmpty {
                        Text(xp.range)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if showsTotal {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(xp.total, format: .number)
                            .font(.brand(.title2, .extraBold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .contentTransition(.numericText(value: Double(xp.total)))
                        Text("Total XP")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)

            Meter(value: xp.progress, tint: Palette.experience,
                  label: xp.nextRank.map { String(localized: "Progress to \($0)") } ?? String(localized: "Rank progress"))

            HStack {
                if let next = xp.next, let nextRank = xp.nextRank {
                    Text("\(max(0, next - xp.total).formatted()) XP to \(nextRank)")
                } else {
                    Text("Top rank reached")
                }
                Spacer()
                if let days {
                    Text(days == 1 ? String(localized: "Member for 1 day") : String(localized: "Member for \(days.formatted()) days"))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if xp.breakdown.isEmpty {
                Text("No XP earned yet. Play games to earn XP!")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                DisclosureGroup("What Earned It", isExpanded: $showsBreakdown) {
                    VStack(spacing: 6) {
                        ForEach(xp.breakdown) { part in
                            HStack {
                                Text(part.label)
                                Spacer()
                                Text("\(part.xp.formatted()) XP")
                                    .fontWeight(.semibold)
                                    .monospacedDigit()
                                Text("\(part.percent)%")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .frame(minWidth: 40, alignment: .trailing)
                            }
                            .font(.subheadline)
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.subheadline.weight(.semibold))
                .tint(Palette.successText)
            }
        }
    }
}

/// Two to a row, as the dashboard's tiles are.
private struct ComparisonCard: View {
    let comparison: FriendComparison
    let username: String

    var body: some View {
        Card(String(localized: "You and \(username)"), systemImage: "chart.bar.fill", tint: Palette.friends) {
            Text(comparison.summary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            VStack(spacing: 10) {
                HStack {
                    Text("You").frame(maxWidth: .infinity, alignment: .leading)
                    Text(username).lineLimit(1).frame(maxWidth: .infinity, alignment: .trailing)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
                ForEach(comparison.rows) { row($0) }
            }
        }
    }

    private func row(_ row: FriendComparison.Row) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            number(row.yours, leads: row.yours > row.theirs)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            number(row.theirs, leads: row.theirs > row.yours)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.label): you \(row.yours.formatted()), \(username) \(row.theirs.formatted())")
    }

    private func number(_ value: Int, leads: Bool) -> some View {
        Text(GameStat.format(value))
            .font(.brand(.headline, leads ? .extraBold : .semibold))
            .foregroundStyle(leads ? Palette.friendsText : Color.secondary)
            .lineLimit(1)
    }
}

private struct ProfileStatsCard: View {
    let stats: PlayerProfile.Stats
    let username: String
    let isSelf: Bool

    private struct Row: Identifiable {
        let label: String
        let value: Int
        var id: String { label }
    }

    @ScaledMetric(relativeTo: .subheadline) private var tileSize: CGFloat = 24

    var body: some View {
        Card(String(localized: "Stats"), systemImage: "trophy.fill", tint: Color(hex: 0xFF9D47)) {
            if !stats.hasPlayed && stats.peppers.lifetime == 0 {
                Text(isSelf ? String(localized: "You haven't played any games, yet!") : String(localized: "\(username) hasn't played any games, yet!"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            } else {
                VStack(spacing: 10) {
                    game(.spin, stats.spin.map {
                        [Row(label: String(localized: "Lifetime manual spins"), value: $0.lifetime),
                         Row(label: String(localized: "Current spins"), value: $0.current),
                         Row(label: String(localized: "Ascensions"), value: $0.ascends),
                         Row(label: String(localized: "Prestige"), value: $0.prestige)]
                    })
                    game(.flappy, stats.flappy.map {
                        [Row(label: String(localized: "Highest score"), value: $0.high),
                         Row(label: String(localized: "Rounds played"), value: $0.played),
                         Row(label: String(localized: "Most recent"), value: $0.recent)]
                    })
                    game(.tower, stats.tower.map { tower in
                        var rows = [Row(label: String(localized: "Tallest tower"), value: tower.high),
                                    Row(label: String(localized: "Runs played"), value: tower.played),
                                    Row(label: String(localized: "Most recent"), value: tower.recent)]
                        if let streak = tower.bestStreak { rows.append(Row(label: String(localized: "Best perfect streak"), value: streak)) }
                        if let perfects = tower.perfects { rows.append(Row(label: String(localized: "Perfect drops"), value: perfects)) }
                        return rows
                    })
                    if let cat = stats.goop {
                        game(.goop, goopRows(cat))
                    }
                    section(String(localized: "Peppers"), systemImage: "flame.fill", tint: Palette.peppers, rows: [
                        Row(label: String(localized: "Current peppers"), value: stats.peppers.current),
                        Row(label: String(localized: "Lifetime peppers"), value: stats.peppers.lifetime),
                    ])
                    if PumpkinSeason.isNow {
                        section(String(localized: "Halloween"), systemImage: "leaf.fill", tint: Palette.pumpkin, rows: [
                            Row(label: String(localized: "Pumpkins collected"), value: stats.pumpkins),
                        ])
                    }
                }
            }
        }
    }

    private func goopRows(_ cat: PlayerProfile.Stats.Score) -> [Row] {
        var rows = [Row(label: String(localized: "Highest score"), value: cat.high),
                    Row(label: String(localized: "Runs played"), value: cat.played),
                    Row(label: String(localized: "Most recent"), value: cat.recent)]
        if let furthest = cat.furthest { rows.append(Row(label: String(localized: "Furthest level"), value: furthest)) }
        if let rats = cat.rats { rows.append(Row(label: String(localized: "Rats blasted"), value: rats)) }
        return rows
    }

    private func game(_ game: Game, _ rows: [Row]?) -> some View {
        section(game.title, systemImage: game.systemImage, tint: game.tint, rows: rows,
                empty: String(localized: "No \(game.title) progress yet"))
    }

    private func section(_ title: String, systemImage: String, tint: Color, rows: [Row]?,
                         empty: String = "") -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: tileSize, height: tileSize)
                    .background(tint.gradient, in: RoundedRectangle(cornerRadius: tileSize * 0.3, style: .continuous))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.brand(.subheadline, .semibold))
            }

            if let rows {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(stride(from: 0, to: rows.count, by: 2)), id: \.self) { start in
                        HStack(alignment: .top, spacing: 12) {
                            cell(rows[start])
                            if start + 1 < rows.count {
                                cell(rows[start + 1])
                            } else {
                                Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                            }
                        }
                    }
                }
            } else {
                Text(empty)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func cell(_ row: Row) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(row.value, format: .number)
                .font(.brand(.headline, .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(row.label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.label), \(row.value.formatted())")
    }
}

private struct StarSignCard: View {
    let sign: PlayerProfile.StarSign

    @ScaledMetric(relativeTo: .title) private var tileSize: CGFloat = 56

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 14) {
                Text(sign.symbol.isEmpty ? "✨" : sign.symbol)
                    .font(.largeTitle)
                    .frame(width: tileSize, height: tileSize)
                    .background(
                        LinearGradient(colors: [Palette.friends.opacity(0.24), Palette.chart.opacity(0.16)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("STAR SIGN")
                        .font(.caption2.weight(.bold))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                    Text(sign.name)
                        .font(.brand(.title3, .bold))
                    if !sign.blurb.isEmpty {
                        Text(sign.blurb)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: - Status editor

/// Saved through account_change=bio.
private struct BioEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let profile: ProfileModel

    @State private var text: String
    private let original: String
    @FocusState private var focused: Bool

    /// Counted as PHP's mb_strlen does: Unicode scalars, not Swift characters.
    static let limit = 200

    init(profile: ProfileModel, current: String?) {
        self.profile = profile
        _text = State(initialValue: current ?? "")
        original = AccountAPI.bioLine(current ?? "")
    }

    private var saving: Bool { profile.working == "bio" }
    private var length: Int { AccountAPI.bioLine(text).unicodeScalars.count }
    private var tooLong: Bool { length > Self.limit }
    private var canSave: Bool {
        !saving && !tooLong && model.isOnline && AccountAPI.bioLine(text) != original
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Type a cool status…", text: $text, axis: .vertical)
                        .lineLimit(3...6)
                        .focused($focused)
                        .submitLabel(.done)
                        // A field that wraps takes Return as a newline rather than a submit, so a Return at the end saves and other newlines become spaces.
                        .onChange(of: text) { old, new in
                            guard new.contains(where: \.isNewline) else { return }
                            if new == old + "\n" {
                                text = old
                                save()
                            } else {
                                text = new.split(whereSeparator: \.isNewline).joined(separator: " ")
                            }
                        }
                } footer: {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Shown on your profile, under your name.")
                        Spacer()
                        Text("\(length)/\(Self.limit)")
                            .monospacedDigit()
                            .foregroundStyle(tooLong ? Color.red : Color.secondary)
                            .accessibilityLabel(tooLong
                                ? String(localized: "\(length - Self.limit) characters over the \(Self.limit) limit")
                                : String(localized: "\(length) of \(Self.limit) characters"))
                    }
                }
            }
            .navigationTitle("Status")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Save", action: save)
                            .disabled(!canSave)
                    }
                }
            }
            .interactiveDismissDisabled(saving)
            .onChange(of: tooLong) { _, over in
                AccessibilityNotification.Announcement(
                    over ? String(localized: "Over the \(Self.limit) character limit") : String(localized: "Within the character limit")
                ).post()
            }
            .onAppear { focused = true }
            .alert("Couldn't Save", isPresented: Binding(
                get: { profile.actionError != nil },
                set: { if !$0 { profile.actionError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(profile.actionError ?? "")
            }
        }
    }

    private func save() {
        if !saving, AccountAPI.bioLine(text) == original {
            dismiss()
            return
        }
        guard canSave else { return }
        Task {
            if await profile.saveBio(text, app: model) {
                dismiss()
            }
        }
    }
}
