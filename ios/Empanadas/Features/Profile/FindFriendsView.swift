import SwiftUI

struct FindFriendsView: View {
    @Environment(AppModel.self) private var model
    @State private var finder = FindFriendsModel()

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
        .searchable(text: $finder.query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Username")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .task(id: finder.query) {
            if finder.term != nil {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
            }
            await finder.search(app: model)
        }
        .task { await model.dashboard.load(app: model, maxAge: CacheAge.dashboard) }
        .onChange(of: model.isOnline) { _, online in
            guard online else { return }
            finder.retryMore()
            Task { await finder.search(app: model) }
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

    @ViewBuilder
    private var content: some View {
        if finder.term == nil, let friends = model.dashboard.data?.friends, !friends.list.isEmpty {
            TopFriends(friends: friends)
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
                            .buttonStyle(.borderedProminent)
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
                    Divider().padding(.leading, 66)
                }
            }
            if finder.moreError != nil {
                VStack(spacing: 8) {
                    Text("Couldn't load the rest.")
                        .font(.subheadline)
                        .foregroundStyle(Palette.secondaryText)
                    Button("Try Again") { finder.retryMore() }
                        .buttonStyle(.readableBordered)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            } else if finder.hasMore {
                ProgressView()
                    .padding()
                    .frame(maxWidth: .infinity)
                    .task(id: finder.loads) { await finder.loadMore(app: model) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .disabled(!model.isOnline)
    }
}

private struct TopFriends: View {
    let friends: Dashboard.Friends

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            EndsRow {
                Text("Your Friends")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.secondaryText)
                    .textCase(.uppercase)
                    .accessibilityAddTraits(.isHeader)
            } trailing: {
                Text("\(friends.online.formatted()) online")
                    .font(.footnote)
                    .foregroundStyle(Palette.secondaryText)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            LazyVStack(spacing: 0) {
                ForEach(friends.list) { friend in
                    TopFriendRow(friend: friend)
                    if friend.id != friends.list.last?.id {
                        Divider().padding(.leading, 66)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))

            if friends.total > friends.list.count {
                NavigationLink(value: ProfileRoute.player(id: nil, name: nil)) {
                    Text("See all \(friends.total.formatted()) friends")
                        .foregroundStyle(Palette.accentText)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .padding(.top, 4)
            }
        }
    }
}

private struct TopFriendRow: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let friend: Dashboard.Friend

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            NavigationLink(value: ProfileRoute.player(id: friend.uuid, name: friend.username)) {
                HStack(spacing: 12) {
                    Avatar(url: SiteURLs.resolve(friend.pfp), size: 42)
                        .overlay(alignment: .bottomTrailing) {
                            PresenceDot(state: friend.state)
                                .scaledSquare(12, relativeTo: .caption)
                                .overlay(Circle().stroke(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 2))
                        }
                    VStack(alignment: .leading, spacing: 2) {
                        WholeWords(friend.username)
                            .font(.body.weight(.semibold))
                            .oneLineUntilLargeText()
                        if !friend.label.isEmpty {
                            Text(friend.label)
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
            FriendButtons(playerID: friend.uuid, name: friend.username)
        }
        .padding(.vertical, 8)
        .disabled(friend.uuid.isEmpty)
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
    @Environment(\.dynamicTypeSize) private var textSize
    let result: PlayerSearch.Result
    let finder: FindFriendsModel

    private var detail: String? {
        switch result.relation {
        case .me: return String(localized: "You")
        case .friends: return String(localized: "Friends")
        case .outgoing: return String(localized: "Request sent")
        case .incoming: return String(localized: "Wants to be your friend")
        case .stranger:
            if !result.acceptsRequests { return String(localized: "Not taking friend requests") }
            return result.isPrivate ? String(localized: "Private profile") : nil
        }
    }

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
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
