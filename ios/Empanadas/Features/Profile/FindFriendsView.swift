import SwiftUI

struct FindFriendsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var finder: FindFriendsModel
    @State private var list = FriendsListModel()
    @State private var showsAllFriends = false

    init(searching query: String = "") {
        let finder = FindFriendsModel()
        finder.query = query
        _finder = State(initialValue: finder)
    }

    /// The friends list is asked for once the dashboard has said there are any.
    private struct Listing: Equatable {
        let ask: FriendsListModel.Ask
        let hasFriends: Bool
    }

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
        .onChange(of: finder.query, initial: true) { _, query in
            list.query = query
            showsAllFriends = false
        }
        .onChange(of: friends, initial: true) { _, friends in
            if let friends { list.show(friends) }
        }
        .task(id: Listing(ask: list.ask, hasFriends: list.total > 0)) { await list.load(app: model) }
        .task(id: model.isOnline ? waiting : 0) {
            if model.isOnline, waiting > 0 { await finder.loadRequests(app: model) }
        }
        .task(id: finder.query) {
            if finder.term != nil {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
            }
            await finder.search(app: model)
        }
        .refreshable {
            let listed = Task { await list.refresh(app: model) }
            if finder.term != nil {
                await finder.searchAgain(app: model)
                Haptics.play(finder.error == nil ? "light" : "error")
            } else {
                await model.dashboard.reload(app: model)
                if waiting > 0 { await finder.loadRequests(app: model) }
                Haptics.play(model.dashboard.error == nil ? "light" : "error")
            }
            await listed.value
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
            guard model.isOnline, !model.isLowDataMode, model.activeGame == nil, !finder.hasQuery else { continue }
            await model.dashboard.load(app: model, maxAge: CacheAge.dashboard / 2)
            await list.refresh(app: model)
        }
    }

    /// Nil until the dashboard is read.
    private var friends: Dashboard.Friends? { model.dashboard.data?.friends }
    private var waiting: Int { friends?.pending ?? 0 }

    @ViewBuilder
    private var content: some View {
        if finder.hasQuery {
            matches
        } else {
            if waiting > 0 { FriendRequests(waiting: waiting, finder: finder) }
            if let friends, !friends.list.isEmpty {
                YourFriends(list: list)
            } else {
                ContentUnavailableView {
                    Label("Find Your Friends", systemImage: "person.2.fill")
                } description: {
                    Text("Search by username to send a friend request. Friends can see each other's stats, and when they're online.")
                }
                .padding(.top, 40)
            }
        }
    }

    /// Their friends first, then everyone else.
    @ViewBuilder
    private var matches: some View {
        let friends = finder.friends(in: list)
        let others = finder.others(besides: list)
        if !friends.isEmpty {
            FriendMatches(friends: friends, list: list, showsAll: $showsAllFriends)
        }
        if finder.term == nil {
            Text("Type 2 to 16 characters to search all players.")
                .font(.subheadline)
                .foregroundStyle(Palette.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.vertical, 12)
        } else if !others.isEmpty || finder.hasMore {
            results(others)
        } else if finder.isSearching || finder.searched != finder.term && finder.error == nil || friends.isEmpty && list.isLoading {
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, minHeight: friends.isEmpty ? 240 : 80)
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
            .padding(.top, friends.isEmpty ? 40 : 0)
        } else if friends.isEmpty {
            ContentUnavailableView.search(text: finder.query)
                .padding(.top, 40)
        }
    }

    private func results(_ players: [PlayerSearch.Result]) -> some View {
        ListSection(String(localized: "Other Players")) {
            ForEach(players) { result in
                ResultRow(result: result, finder: finder)
                if result.id != players.last?.id {
                    Divider().padding(.leading, 54)
                }
            }
            ListEnd(failed: finder.moreError != nil, hasMore: finder.hasMore, loads: finder.loads) {
                finder.retryMore()
            } load: {
                await finder.loadMore(app: model)
            }
        }
        .disabled(!model.isOnline)
    }
}

/// A heading over a card of rows.
private struct ListSection<Trailing: View, Rows: View>: View {
    private let title: String
    private let trailing: Trailing
    private let rows: Rows

    init(_ title: String, @ViewBuilder rows: () -> Rows, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.rows = rows()
        self.trailing = trailing()
    }

    init(_ title: String, @ViewBuilder rows: () -> Rows) where Trailing == EmptyView {
        self.init(title, rows: rows, trailing: { EmptyView() })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            EndsRow(alignment: .center) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.secondaryText)
                    .textCase(.uppercase)
                    .accessibilityAddTraits(.isHeader)
            } trailing: {
                trailing
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            LazyVStack(spacing: 0) { rows }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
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

private struct FriendRequests: View {
    @Environment(AppModel.self) private var model
    let waiting: Int
    let finder: FindFriendsModel
    private static let most = 3

    var body: some View {
        let requests = finder.requests ?? []
        VStack(spacing: 8) {
            if !requests.isEmpty {
                ListSection(String(localized: "Friend Requests")) {
                    ForEach(requests.prefix(Self.most)) { request in
                        PersonRow(friend: request, detail: String(localized: "Wants to be your friend")) {
                            if finder.working == request.playerID {
                                ProgressView().frame(minWidth: 88, minHeight: 44)
                            } else {
                                RequestButtons(name: request.username) { accept in
                                    Task { await finder.answer(request.playerID, accept: accept, app: model) }
                                }
                                .disabled(finder.working != nil || !model.isOnline)
                            }
                        }
                        if request.id != requests.prefix(Self.most).last?.id {
                            Divider().padding(.leading, 54)
                        }
                    }
                }
            }
            if finder.requests == nil || requests.count > Self.most {
                NavigationLink(value: ProfileRoute.player(id: nil, name: nil)) { FriendRequestsRow(count: waiting) }
                    .buttonStyle(.plain)
            }
        }
    }
}

private struct YourFriends: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var textSize
    @Bindable var list: FriendsListModel

    var body: some View {
        let shown = list.shown
        ListSection(String(localized: "Your Friends")) {
            ForEach(shown) { friend in
                FriendListRow(friend: friend)
                    .onAppear {
                        guard list.isNearEnd(friend) else { return }
                        Task { await list.loadMore(app: model) }
                    }
                if friend.id != shown.last?.id {
                    Divider().padding(.leading, 54)
                }
            }
            if shown.isEmpty && !list.hasMoreToShow {
                nobodyOnline
            }
            ListEnd(failed: list.failed, hasMore: list.hasMoreToShow, loads: list.loads) {
                list.retryMore()
            } load: {
                await list.loadMore(app: model)
            }
        } trailing: {
            HStack(spacing: 4) {
                Text("\(list.online.formatted()) online")
                    .font(.footnote)
                    .foregroundStyle(Palette.secondaryText)
                if list.total >= FriendFinder.searchableFrom || list.onlineOnly { options }
            }
        }
    }

    private var options: some View {
        Menu {
            Picker("Sort", selection: $list.onlineFirst) {
                Text("Online First").tag(true)
                Text("Name").tag(false)
            }
            Toggle("Online Only", isOn: $list.onlineOnly)
        } label: {
            Image(systemName: list.onlineOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .font(.body.weight(.semibold))
                .foregroundStyle(Palette.friendsText)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
        }
        // The heading stays as close to its card as the others, around the 44 points to tap.
        .padding(.vertical, textSize.isAccessibilitySize ? 0 : -10)
        .accessibilityLabel("Sort and Filter")
        .accessibilityValue(list.onlineOnly ? String(localized: "Online Only")
                            : list.onlineFirst ? String(localized: "Online First") : String(localized: "Name"))
    }

    private var nobodyOnline: some View {
        VStack(spacing: 10) {
            Text(model.isOnline ? String(localized: "None of your friends are online right now.")
                 : String(localized: "Who's online shows up here once you're back online."))
                .font(.subheadline)
                .foregroundStyle(Palette.secondaryText)
                .multilineTextAlignment(.center)
            Button("Show Everyone") { list.onlineOnly = false }
                .buttonStyle(.readableBordered)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

/// The first few, so that everyone else is in reach below.
private struct FriendMatches: View {
    @Environment(AppModel.self) private var model
    let friends: [PlayerProfile.Friend]
    let list: FriendsListModel
    @Binding var showsAll: Bool
    private static let most = 5

    var body: some View {
        let shown = showsAll ? friends : Array(friends.prefix(Self.most))
        ListSection(String(localized: "Your Friends")) {
            ForEach(shown) { friend in
                FriendListRow(friend: friend)
                if friend.id != shown.last?.id {
                    Divider().padding(.leading, 54)
                }
            }
            if showsAll {
                ListEnd(failed: list.failed, hasMore: list.hasMore, loads: list.loads) {
                    list.retryMore()
                } load: {
                    await list.loadMore(app: model)
                }
            } else if friends.count > shown.count {
                Button { showsAll = true } label: {
                    Text("Show More").frame(maxWidth: .infinity)
                }
                .buttonStyle(.readableBordered)
                .padding(.vertical, 8)
            }
        }
    }
}

private struct FriendListRow: View {
    let friend: PlayerProfile.Friend

    var body: some View {
        PersonRow(friend: friend, detail: PresenceWords.seen(friend.label, state: friend.state)) {
            FriendButtons(playerID: friend.playerID, name: friend.username)
        }
    }
}

private struct PersonRow<Buttons: View>: View {
    let friend: PlayerProfile.Friend
    let detail: String?
    @ViewBuilder let buttons: Buttons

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
                        if let detail {
                            Text(detail)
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
            buttons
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
                RequestButtons(name: result.username) { accept in
                    Task { await finder.answer(result.playerID, accept: accept, app: model) }
                }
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
