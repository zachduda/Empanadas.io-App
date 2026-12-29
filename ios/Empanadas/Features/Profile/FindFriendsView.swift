import SwiftUI

struct FindFriendsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var finder = FindFriendsModel()
    @State private var list = FriendsListModel()

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if !model.isOnline {
                    OfflineNotice(isOnline: false, updatedAt: nil, refreshFailed: false)
                }
                content
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
            .readableWidth(ReadableWidth.narrow)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Find Friends")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $finder.query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: textSize.isAccessibilitySize ? Text("Username") : Text("Search Players"))
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .task(id: finder.query) {
            if finder.term != nil {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
            }
            await finder.search(app: model)
        }
        .refreshable {
            if finder.term != nil {
                await finder.searchAgain(app: model)
                Haptics.play(finder.error == nil ? "light" : "error")
            } else {
                let listed = Task { await list.refresh(app: model) }
                await model.dashboard.reload(app: model)
                await listed.value
                Haptics.play(model.dashboard.error == nil ? "light" : "error")
            }
        }
        .task(id: scenePhase) { await keepFresh() }
        .onChange(of: model.isOnline) { _, online in
            guard online else { return }
            finder.retryMore()
            list.reconnected()
            Task { await finder.search(app: model) }
            Task { await model.dashboard.load(app: model, maxAge: CacheAge.dashboard) }
        }
        .navigationDestination(isPresented: $finder.needsCaptcha) {
            WebDestination(url: SiteURLs.page("/v2/captcha"), title: String(localized: "Quick Check"))
        }
        .alert("Couldn't Do That", isPresented: Binding(
            get: { finder.actionError != nil },
            set: { if !$0 { finder.actionError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(finder.actionError ?? "")
        }
    }

    /// As HomeView's: who is online changes while the list is up.
    private func keepFresh() async {
        guard scenePhase == .active else { return }
        await model.dashboard.load(app: model, maxAge: CacheAge.dashboard)
        await list.refresh(app: model, maxAge: CacheAge.dashboard)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(PowerMode.paced(list.refreshInterval)))
            guard !Task.isCancelled else { return }
            guard model.isOnline, !model.isLowDataMode, model.activeGame == nil, finder.term == nil else { continue }
            await model.dashboard.load(app: model, maxAge: CacheAge.dashboard / 2)
            await list.refresh(app: model)
        }
    }

    @ViewBuilder
    private var content: some View {
        if finder.term == nil, let pending = model.dashboard.data?.friends.pending, pending > 0 {
            NavigationLink(value: ProfileRoute.player(id: nil, name: nil)) { FriendRequestsRow(count: pending) }
                .buttonStyle(.plain)
        }
        if finder.term == nil, let friends = model.dashboard.data?.friends, !friends.list.isEmpty {
            YourFriends(top: friends, list: list)
        } else if finder.term == nil {
            ContentUnavailableView {
                Label("Find Your Friends", systemImage: "person.2.fill")
            } description: {
                Text("Search by username to send a friend request. Friends can see each other's stats, and when they're online.")
            }
            .padding(.top, 40)
        } else if finder.results.isEmpty {
            if finder.isSearching || finder.searched != finder.term && finder.error == nil {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, minHeight: 240)
            } else if let error = finder.error {
                ContentUnavailableView {
                    Label(model.isOnline ? String(localized: "Couldn't Search") : String(localized: "You're Offline"),
                          systemImage: model.isOnline ? "exclamationmark.triangle" : "wifi.slash")
                } description: {
                    Text(model.isOnline ? error.localizedDescription : String(localized: "Players can be searched for once you're back online."))
                } actions: {
                    if model.isOnline {
                        Button("Try Again") { Task { await finder.search(app: model) } }
                            .buttonStyle(.readableProminent)
                    }
                }
                .padding(.top, 40)
            } else {
                ContentUnavailableView.search(text: finder.query)
                    .padding(.top, 40)
            }
        } else {
            results
        }
    }

    private var results: some View {
        LazyVStack(spacing: 0) {
            ForEach(finder.results) { result in
                ResultRow(result: result, finder: finder)
                if result.id != finder.results.last?.id {
                    Divider().padding(.leading, 54)
                }
            }
            ListEnd(failed: finder.moreError != nil, hasMore: finder.hasMore, loads: finder.loads) {
                finder.retryMore()
            } load: {
                await finder.loadMore(app: model)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .disabled(!model.isOnline)
    }
}

/// Asks for the next page while it is on screen.
private struct ListEnd: View {
    let failed: Bool
    let hasMore: Bool
    let loads: Int
    let retry: @MainActor () -> Void
    let load: @MainActor () async -> Void

    var body: some View {
        if failed {
            VStack(spacing: 8) {
                Text("Couldn't load the rest.")
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondaryText)
                Button("Try Again", action: retry)
                    .buttonStyle(.readableBordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        } else if hasMore {
            ProgressView()
                .padding()
                .frame(maxWidth: .infinity)
                .task(id: loads) { await load() }
        }
    }
}

private struct YourFriends: View {
    @Environment(AppModel.self) private var model
    let top: Dashboard.Friends
    @Bindable var list: FriendsListModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            EndsRow {
                Text("Your Friends")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.secondaryText)
                    .textCase(.uppercase)
                    .accessibilityAddTraits(.isHeader)
            } trailing: {
                Text("\(list.online.formatted()) online")
                    .font(.footnote)
                    .foregroundStyle(Palette.secondaryText)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            LazyVStack(spacing: 0) {
                if list.total >= FriendFinder.searchableFrom {
                    FriendFinder(query: $list.query, onlineFirst: $list.onlineFirst)
                }
                ForEach(list.friends) { friend in
                    FriendListRow(friend: friend)
                        .onAppear {
                            guard list.isNearEnd(friend) else { return }
                            Task { await list.loadMore(app: model) }
                        }
                    if friend.id != list.friends.last?.id {
                        Divider().padding(.leading, 54)
                    }
                }
                if list.friends.isEmpty && !list.hasMore {
                    Text("No friends match that name.")
                        .font(.subheadline)
                        .foregroundStyle(Palette.secondaryText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                ListEnd(failed: list.failed, hasMore: list.hasMore, loads: list.loads) {
                    list.retryMore()
                } load: {
                    await list.loadMore(app: model)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .onChange(of: top, initial: true) { _, top in list.show(top) }
        .task(id: list.ask) { await list.load(app: model) }
    }
}

private struct FriendListRow: View {
    let friend: PlayerProfile.Friend

    var body: some View {
        RowOrStack(spacing: 12, stacked: 4) {
            NavigationLink(value: ProfileRoute.player(id: friend.playerID, name: friend.username)) {
                HStack(spacing: 12) {
                    Avatar(url: friend.pictureURL, size: 42)
                        .presence(friend.state)
                    VStack(alignment: .leading, spacing: 2) {
                        WholeWords(friend.username)
                            .font(.body.weight(.semibold))
                            .oneLineUntilLargeText()
                        if let seen = PresenceWords.seen(friend.label, state: friend.state) {
                            Text(seen)
                                .font(.caption)
                                .foregroundStyle(Palette.secondaryText)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(.plain)
            FriendButtons(playerID: friend.playerID, name: friend.username)
        }
        .padding(.vertical, 8)
        .disabled(friend.playerID.isEmpty)
    }
}

/// As the site's player search has them.
private struct FriendButtons: View {
    @Environment(AppModel.self) private var model
    let playerID: String
    let name: String

    var body: some View {
        HStack(spacing: 0) {
            FriendMessageButton(playerID: playerID, name: name)
            Button {
                if let id = PlayerID.raw(playerID) { model.navigate(to: .game(.tower, .challenge(id))) }
            } label: {
                RowButtonLabel(systemImage: "bolt.fill", foreground: Game.tower.textTint, background: Palette.tower.opacity(0.15))
            }
            .buttonStyle(.plain)
            .disabled(!PlayerID.isValid(playerID) || !model.isOnline)
            .accessibilityLabel("Challenge \(name) to Tower Versus")
        }
    }
}

struct FriendMessageButton: View {
    let playerID: String
    let name: String

    var body: some View {
        NavigationLink(value: MessagesRoute.conversation(id: playerID, name: name)) {
            RowButtonLabel(systemImage: "bubble.left.fill", foreground: Palette.friendsText, background: Palette.friends.opacity(0.15))
        }
        .buttonStyle(.plain)
        .disabled(!PlayerID.isValid(playerID))
        .accessibilityLabel("Message \(name)")
    }
}

private struct ResultRow: View {
    @Environment(AppModel.self) private var model
    let result: PlayerSearch.Result
    let finder: FindFriendsModel

    private var detail: String? {
        switch result.relation {
        case .me: return String(localized: "You")
        case .friends: return String(localized: "Friends")
        case .outgoing: return String(localized: "Request Sent")
        case .incoming: return String(localized: "Wants to be your friend")
        case .stranger:
            if !result.acceptsRequests { return String(localized: "Not taking friend requests") }
            return result.isPrivate ? String(localized: "Private Profile") : nil
        }
    }

    var body: some View {
        RowOrStack(spacing: 12, stacked: 4) {
            NavigationLink(value: ProfileRoute.player(id: result.relation == .me ? nil : result.playerID,
                                                      name: result.username)) {
                HStack(spacing: 12) {
                    Avatar(url: result.pictureURL, size: 42)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            WholeWords(result.username)
                                .font(.body.weight(.semibold))
                                .oneLineUntilLargeText()
                            if result.admin {
                                Image(systemName: "crown.fill")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .accessibilityLabel("Administrator")
                            }
                            if result.supporter {
                                Image(systemName: "heart.fill")
                                    .font(.caption)
                                    .foregroundStyle(Color(hex: 0xFA8072))
                                    .accessibilityLabel("Supporter")
                            }
                            if result.isPrivate {
                                Image(systemName: "lock.fill")
                                    .font(.caption)
                                    .foregroundStyle(Palette.secondaryText)
                                    .accessibilityLabel("Private")
                            }
                        }
                        if let detail {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(Palette.secondaryText)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(result.playerID.isEmpty)

            action
                .disabled(finder.working != nil)
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var action: some View {
        if finder.working == result.playerID {
            ProgressView()
                .frame(minWidth: 60)
        } else {
            switch result.relation {
            case .stranger where result.acceptsRequests:
                Button {
                    Task { await finder.add(result, app: model) }
                } label: {
                    Label("Add", systemImage: "person.badge.plus")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(Game.flappy.deepTint)
                .accessibilityLabel("Add \(result.username) as a friend")
            case .incoming:
                Button {
                    Task { await finder.accept(result, app: model) }
                } label: {
                    Label("Accept", systemImage: "checkmark")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(Game.flappy.deepTint)
                .accessibilityLabel("Accept \(result.username)'s friend request")
            case .friends:
                FriendButtons(playerID: result.playerID, name: result.username)
            case .outgoing:
                Image(systemName: "paperplane.fill")
                    .foregroundStyle(Palette.secondaryText)
                    .accessibilityHidden(true)
            case .me, .stranger:
                EmptyView()
            }
        }
    }
}
