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
    @State var profile: PlayerSearch.Result?

    private var shown: [PlayerProfile.Friend] {
        let list = friends ?? []
        let term = filter.trimmingCharacters(in: .whitespaces)
        return term.isEmpty ? list : list.filter { $0.username.localizedCaseInsensitiveContains(term) }
    }

    private var shownOthers: [PlayerSearch.Result] {
        searchedFor == filter.trimmingCharacters(in: .whitespaces) ? others : []
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(shown) { friend in
                        Button {
                            pick(MessagePerson(playerID: friend.playerID, username: friend.username, pfp: friend.pfp))
                        } label: {
                            HStack(spacing: 12) {
                                Avatar(url: friend.pictureURL, size: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(friend.username)
                                        .font(.brand(.body, .bold))
                                        .foregroundStyle(Color.primary)
                                    if let label = friend.label {
                                        HStack(spacing: 5) {
                                            if let dot = Self.dot(for: friend.state) {
                                                Circle()
                                                    .fill(dot)
                                                    .frame(width: 7, height: 7)
                                            }
                                            Text(label)
                                        }
                                        .font(.caption)
                                        .foregroundStyle(Color.secondary)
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
                                        Text(player.username)
                                            .font(.brand(.body, .bold))
                                            .foregroundStyle(Color.primary)
                                        Text(Self.note(for: player.relation))
                                            .font(.caption)
                                            .foregroundStyle(Color.secondary)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .disabled(player.playerID.isEmpty)
                        }
                    } header: {
                        Text("Other Players")
                    } footer: {
                        Text("You can message players once you're friends.")
                    }
                }
            }
            .navigationDestination(item: $profile) { player in
                ProfileView(id: player.playerID, name: player.username)
            }
            .profileDestinations()
            .task(id: filter) {
                let term = filter.trimmingCharacters(in: .whitespaces)
                guard let query = PlayerSearch.term(term) else {
                    others = []
                    searchedFor = term
                    return
                }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                let found = (try? await model.account.searchPlayers(query))?.results ?? []
                guard !Task.isCancelled else { return }
                let friendIDs = Set((friends ?? []).map { PlayerID.raw($0.playerID) ?? $0.playerID })
                others = found.filter { player in
                    !player.isPrivate && player.relation != .me && player.relation != .friends
                        && !friendIDs.contains(PlayerID.raw(player.playerID) ?? player.playerID)
                }
                searchedFor = term
            }
            .overlay {
                if friends == nil, let error {
                    ContentUnavailableView {
                        Label("Couldn't Load Your Friends", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error.localizedDescription)
                    } actions: {
                        Button("Try Again") { Task { await loadFriends() } }
                            .buttonStyle(.borderedProminent)
                    }
                } else if friends == nil {
                    ProgressView()
                } else if friends?.isEmpty == true && filter.isEmpty {
                    ContentUnavailableView("No Friends Yet", systemImage: "person.2",
                                           description: Text("Once you have friends, you can message them here. Search for players above."))
                } else if shown.isEmpty && shownOthers.isEmpty && searchedFor == filter.trimmingCharacters(in: .whitespaces) {
                    ContentUnavailableView.search(text: filter)
                }
            }
            .searchable(text: $filter, prompt: "Search friends and players")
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

    private func loadFriends() async {
        error = nil
        do {
            let own = try await model.account.profile()
            friends = (own.friends?.accepted ?? [])
                .sorted { $0.username.localizedCaseInsensitiveCompare($1.username) == .orderedAscending }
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
        case .outgoing: String(localized: "Friend request sent")
        case .incoming: String(localized: "Wants to be friends")
        default: String(localized: "Not a friend yet")
        }
    }
}
