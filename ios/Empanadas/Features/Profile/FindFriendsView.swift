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
                        .foregroundStyle(.secondary)
                    Button("Try Again") { finder.retryMore() }
                        .buttonStyle(.bordered)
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
            HStack {
                Text("Your Friends")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer()
                Text("\(friends.online.formatted()) online")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            LazyVStack(spacing: 0) {
                ForEach(friends.list) { friend in
                    NavigationLink(value: ProfileRoute.player(id: friend.uuid, name: friend.username)) {
                        TopFriendRow(friend: friend)
                    }
                    .buttonStyle(.plain)
                    .disabled(friend.uuid.isEmpty)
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
                    Text("See all \(friends.total.formatted()) friends").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .padding(.top, 4)
            }
        }
    }
}

private struct TopFriendRow: View {
    let friend: Dashboard.Friend

    var body: some View {
        HStack(spacing: 12) {
            Avatar(url: SiteURLs.resolve(friend.pfp), size: 42)
                .overlay(alignment: .bottomTrailing) {
                    PresenceDot(state: friend.state)
                        .scaledSquare(12, relativeTo: .caption)
                        .overlay(Circle().stroke(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 2))
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(friend.username)
                    .font(.body.weight(.semibold))
                    .oneLineUntilLargeText()
                if !friend.label.isEmpty {
                    Text(friend.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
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
        case .outgoing: return String(localized: "Request sent")
        case .incoming: return String(localized: "Wants to be your friend")
        case .stranger:
            if !result.acceptsRequests { return String(localized: "Not taking friend requests") }
            return result.isPrivate ? String(localized: "Private profile") : nil
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            NavigationLink(value: ProfileRoute.player(id: result.relation == .me ? nil : result.playerID,
                                                      name: result.username)) {
                HStack(spacing: 12) {
                    Avatar(url: result.pictureURL, size: 42)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(result.username)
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
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel("Private")
                            }
                        }
                        if let detail {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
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
                }
                .buttonStyle(.borderedProminent)
                .tint(Game.flappy.deepTint)
                .controlSize(.small)
                .accessibilityLabel("Add \(result.username) as a friend")
            case .incoming:
                Button {
                    Task { await finder.accept(result, app: model) }
                } label: {
                    Label("Accept", systemImage: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .tint(Game.flappy.deepTint)
                .controlSize(.small)
                .accessibilityLabel("Accept \(result.username)'s friend request")
            case .friends:
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .foregroundStyle(Palette.flappy)
                    .accessibilityHidden(true)
            case .outgoing:
                Image(systemName: "paperplane.fill")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            case .me, .stranger:
                EmptyView()
            }
        }
    }
}
