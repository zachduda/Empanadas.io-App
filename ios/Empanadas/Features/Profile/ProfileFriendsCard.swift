import SwiftUI

struct PrivateCard: View {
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
                .foregroundStyle(Palette.secondaryText)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .padding(.vertical, 12)
        }
    }
}

struct ProfileFriendsCard: View {
    @Environment(AppModel.self) private var model
    let data: PlayerProfile
    let friends: PlayerProfile.Friends
    let profile: ProfileModel
    let remove: (Removal) -> Void
    @State private var query = ""
    @AppStorage(FriendsListModel.onlineFirstKey) private var onlineFirst = true

    private var aside: String? {
        if data.showsHighlight(.friends) { return nil }
        return String(localized: "\(friends.total) friends")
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
                group(String(localized: "Sent (requests)", defaultValue: "Sent")) {
                    ForEach(friends.outgoing) { row($0) }
                }
            }

            if friends.accepted.isEmpty {
                VStack(spacing: 10) {
                    Text("Nobody is here, yet! 😭")
                        .foregroundStyle(Palette.secondaryText)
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
                    if friends.accepted.count >= FriendFinder.searchableFrom {
                        FriendFinder(query: $query, onlineFirst: data.isSelf ? $onlineFirst : nil)
                    }
                    let found = friends.accepted(matching: query, onlineFirst: data.isSelf && onlineFirst)
                    ForEach(found) { row($0) }
                    if found.isEmpty {
                        Text("No friends match that name.")
                            .font(.subheadline)
                            .foregroundStyle(Palette.secondaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                }
            }

            if friends.total > friends.accepted.count {
                Text("Showing \(friends.accepted.count.formatted()) of \(friends.total.formatted()).")
                    .font(.caption)
                    .foregroundStyle(Palette.secondaryText)
            }
        }
    }

    private func group<Content: View>(_ title: String?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title {
                Text(title)
                    .font(.caption2.weight(.bold))
                    .textCase(.uppercase)
                    .foregroundStyle(Palette.secondaryText)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 4)
            }
            content()
        }
    }

    private func row(_ friend: PlayerProfile.Friend) -> some View {
        RowOrStack(spacing: 10, stacked: 4) {
            NavigationLink(value: ProfileRoute.player(id: friend.playerID, name: friend.username)) {
                FriendIdentity(friend: friend)
            }
            .buttonStyle(.plain)
            .disabled(friend.playerID.isEmpty)

            if data.isSelf {
                HStack(spacing: 0) {
                    if friend.relation == .friends { FriendMessageButton(playerID: friend.playerID, name: friend.username) }
                    actions(friend)
                        .disabled(profile.working != nil || !model.isOnline)
                }
            }
        }
        .padding(.vertical, 4)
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
                        RowButtonLabel(systemImage: "checkmark", foreground: .white, background: Game.flappy.deepTint)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Accept \(friend.username)")
                    Button(role: .destructive) {
                        Task { await profile.answer(friend.playerID, accept: false, app: model) }
                    } label: {
                        RowButtonLabel(systemImage: "xmark", foreground: Palette.dangerText, background: .red.opacity(0.15))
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
                    ChallengeButton(playerID: friend.playerID)
                    Button(role: .destructive) {
                        remove(Removal(playerID: friend.playerID, username: friend.username, isRequest: false))
                    } label: {
                        Label("Unfriend", systemImage: "person.badge.minus")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.secondaryText)
                        .padding(4)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More for \(friend.username)")
            }
        }
    }
}

/// On a profile's friends and on Find Friends.
struct FriendFinder: View {
    static let searchableFrom = 6

    @Binding var query: String
    /// Nil on someone else's friends: the site says who is online only to their friends.
    var onlineFirst: Binding<Bool>?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Palette.secondaryText)
                    .accessibilityHidden(true)
                TextField(textSize.isAccessibilitySize ? String(localized: "Search") : String(localized: "Search Friends"), text: $query)
                    .accessibilityLabel("Search Friends")
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            if let onlineFirst {
                Menu {
                    Picker("Sort", selection: onlineFirst) {
                        Text("Online First").tag(true)
                        Text("Name").tag(false)
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.friendsText)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Sort Friends")
                .accessibilityValue(onlineFirst.wrappedValue ? String(localized: "Online First") : String(localized: "Name"))
            }
        }
        .padding(.vertical, 4)
    }
}

private struct FriendIdentity: View {
    let friend: PlayerProfile.Friend

    private var detail: String? {
        switch friend.relation {
        case .incoming: return String(localized: "Wants to be friends")
        case .outgoing: return String(localized: "Request Sent")
        default: return PresenceWords.seen(friend.label, state: friend.state)
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Avatar(url: friend.pictureURL, size: 38)
                .presence(friend.state)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    WholeWords(friend.username)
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
                    Text(detail).font(.caption).foregroundStyle(Palette.secondaryText)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
