import SwiftUI
import UIKit

// MARK: - New message

/// Friends first; under them, public-profile players who aren't friends, which open the profile (only friends can be messaged).
struct NewMessageSheet: View {
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) var dismiss
    let pick: (MessagePerson) -> Void

    @State var friends: [PlayerProfile.Friend]?
    @State var error: Error?
    @State var filter = ""
    @State var others: [PlayerSearch.Result] = []
    @State var searchedFor = ""
    @State var searchFailed = false
    @State var profile: PlayerSearch.Result?

    private var term: String { filter.trimmingCharacters(in: .whitespaces) }

    private var shown: [PlayerProfile.Friend] {
        let list = friends ?? []
        return term.isEmpty ? list : list.filter { $0.username.localizedCaseInsensitiveContains(term) }
    }

    private var shownOthers: [PlayerSearch.Result] {
        searchedFor == term ? others : []
    }

    var body: some View {
        NavigationStack {
            List {
                if term.isEmpty, MessageGroup.Limits.known != nil, (friends?.count ?? 0) >= MessageGroup.fewest {
                    Section {
                        NavigationLink {
                            NewGroupView(made: pick)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "person.2.fill")
                                    .foregroundStyle(.white)
                                    .frame(width: 40, height: 40)
                                    .background(Palette.accentFill, in: Circle())
                                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("New Group").font(.body.weight(.semibold))
                                    Text("Message several friends at once")
                                        .font(.caption)
                                        .foregroundStyle(Palette.secondaryText)
                                }
                            }
                        }
                        .disabled(!model.isOnline)
                    }
                }
                Section {
                    ForEach(shown) { friend in
                        Button {
                            pick(MessagePerson(playerID: friend.playerID, username: friend.username, pfp: friend.pfp))
                        } label: {
                            HStack(spacing: 12) {
                                Avatar(url: friend.pictureURL, size: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    WholeWords(friend.username)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(Color.primary)
                                    if let seen = PresenceWords.seen(friend.label, state: friend.state) {
                                        HStack(spacing: 5) {
                                            if let dot = Self.dot(for: friend.state) {
                                                Circle()
                                                    .fill(dot)
                                                    .scaledSquare(7, relativeTo: .caption)
                                            }
                                            Text(seen)
                                        }
                                        .font(.caption)
                                        .foregroundStyle(Palette.secondaryText)
                                    }
                                }
                            }
                        }
                        .disabled(friend.playerID.isEmpty)
                    }
                }
                if !shownOthers.isEmpty {
                    Section {
                        ForEach(shownOthers) { player in
                            Button { profile = player } label: {
                                HStack(spacing: 12) {
                                    Avatar(url: player.pictureURL, size: 40)
                                    VStack(alignment: .leading, spacing: 2) {
                                        WholeWords(player.username)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(Color.primary)
                                        Text(Self.note(for: player.relation))
                                            .font(.caption)
                                            .foregroundStyle(Palette.secondaryText)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                        .accessibilityHidden(true)
                                }
                            }
                            .disabled(player.playerID.isEmpty)
                        }
                    } header: {
                        Text("Other Players").foregroundStyle(Palette.secondaryText)
                    } footer: {
                        Text("You can message players once you're friends.").foregroundStyle(Palette.secondaryText)
                    }
                }
            }
            .navigationDestination(item: $profile) { player in
                ProfileView(id: player.playerID, name: player.username)
            }
            .profileDestinations()
            .task(id: filter) {
                if PlayerSearch.term(term) != nil {
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled else { return }
                }
                await search()
            }
            .onChange(of: model.isOnline) { _, online in
                guard online else { return }
                if friends == nil { Task { await loadFriends() } }
                if searchFailed { Task { await search() } }
            }
            .overlay {
                if friends == nil, let error {
                    problem(String(localized: "Couldn't Load Your Friends"), error.localizedDescription,
                            offline: String(localized: "Your friends show up here once you're back online.")) { await loadFriends() }
                } else if friends == nil {
                    ProgressView()
                } else if friends?.isEmpty == true && term.isEmpty {
                    ContentUnavailableView("No Friends Yet", systemImage: "person.2",
                                           description: Text("Once you have friends, you can message them here. Search for players above."))
                } else if shown.isEmpty && shownOthers.isEmpty && searchedFor == term {
                    if searchFailed {
                        problem(String(localized: "Couldn't Search"), AccountError.network.localizedDescription,
                                offline: String(localized: "Players can be searched for once you're back online.")) { await search() }
                    } else {
                        ContentUnavailableView.search(text: term)
                    }
                }
            }
            .searchable(text: $filter, prompt: "Search Friends and Players")
            .navigationTitle("New Message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task { await loadFriends() }
        }
    }

    private func problem(_ title: String, _ text: String, offline: String, retry: @escaping () async -> Void) -> some View {
        ContentUnavailableView {
            Label(model.isOnline ? title : String(localized: "You're Offline"),
                  systemImage: model.isOnline ? "exclamationmark.triangle" : "wifi.slash")
        } description: {
            Text(model.isOnline ? text : offline)
        } actions: {
            if model.isOnline {
                Button("Try Again") { Task { await retry() } }
                    .buttonStyle(.readableProminent)
            }
        }
    }

    private func search() async {
        let term = self.term
        guard let query = PlayerSearch.term(term) else {
            others = []
            searchFailed = false
            searchedFor = term
            return
        }
        let found = try? await model.account.searchPlayers(query)
        guard !Task.isCancelled, term == self.term else { return }
        let friendIDs = Set((friends ?? []).map { PlayerID.raw($0.playerID) ?? $0.playerID })
        others = (found?.results ?? []).filter { player in
            !player.isPrivate && player.relation != .me && player.relation != .friends
                && !friendIDs.contains(PlayerID.raw(player.playerID) ?? player.playerID)
        }
        // The site lists 250 friends with the profile: any after that are found by searching.
        if let friends {
            let unlisted = (found?.results ?? []).filter { player in
                player.relation == .friends && !friendIDs.contains(PlayerID.raw(player.playerID) ?? player.playerID)
            }
            if !unlisted.isEmpty { self.friends = Self.sorted(friends + unlisted.map(PlayerProfile.Friend.init)) }
        }
        searchFailed = found == nil
        searchedFor = term
    }

    static func sorted(_ friends: [PlayerProfile.Friend]) -> [PlayerProfile.Friend] {
        friends.sorted { $0.username.localizedCaseInsensitiveCompare($1.username) == .orderedAscending }
    }

    private func loadFriends() async {
        error = nil
        do {
            let own = try await model.account.profile()
            friends = Self.sorted(own.friends?.accepted ?? [])
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error
        }
    }

    private static func dot(for state: String?) -> Color? {
        switch state {
        case "online": Palette.online
        case "idle": Palette.idle
        default: nil
        }
    }

    private static func note(for relation: Relationship) -> String {
        switch relation {
        case .outgoing: String(localized: "Friend Request Sent")
        case .incoming: String(localized: "Wants to be friends")
        default: String(localized: "Not a Friend Yet")
        }
    }
}
