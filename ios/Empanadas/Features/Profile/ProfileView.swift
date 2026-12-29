import SwiftUI

/// What the site's /v2/profile/<id> shows, read from /v2/app/profile.php (ProfileModel). The player's own (My Profile) also answers friend requests, lets friends go and edits the status line; anyone else's has Add Friend.
struct ProfileView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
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
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await profile.load(app: model, maxAge: profile.id == nil ? 15 : CacheAge.profile)
        }
        // The player's own numbers, for ComparisonCard: Home hasn't read them when a link or notification opens this first.
        .task { if profile.id != nil { await model.dashboard.load(app: model, maxAge: CacheAge.dashboard) } }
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
            .buttonStyle(.readableProminent)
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
                    .buttonStyle(.readableProminent)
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
