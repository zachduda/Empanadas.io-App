import SwiftUI

/// The first two others in it, or a symbol for one with nobody else or that the viewer is out of.
struct GroupAvatar: View {
    let group: MessageGroup?
    var size: CGFloat = 40
    var ring = Color(uiColor: .systemBackground)

    var body: some View {
        let faces = group.map { $0.isMember ? Array($0.others.prefix(2)) : [] } ?? []
        ZStack {
            if faces.count == 2 {
                Avatar(url: faces[1].person.pictureURL, size: size * 0.68)
                    .frame(width: size, height: size, alignment: .topTrailing)
                Avatar(url: faces[0].person.pictureURL, size: size * 0.68)
                    .background(Circle().fill(ring).padding(-size * 0.045))
                    .frame(width: size, height: size, alignment: .bottomLeading)
            } else if let only = faces.first {
                Avatar(url: only.person.pictureURL, size: size)
            } else {
                Image(systemName: "person.2.circle.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(Palette.secondaryText)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Side by side, then under the first ones once there's no more room.
struct WrappingRow: UnguidedLayout {
    var spacing: CGFloat
    /// Lined up at the end.
    var trailing = false

    private func rows(_ sizes: [CGSize], width: CGFloat) -> [(items: Range<Int>, size: CGSize)] {
        var out: [(items: Range<Int>, size: CGSize)] = []
        for (index, size) in sizes.enumerated() {
            if let last = out.last, last.size.width + spacing + size.width <= width {
                out[out.count - 1] = (last.items.lowerBound..<(index + 1),
                                      CGSize(width: last.size.width + spacing + size.width, height: max(last.size.height, size.height)))
            } else {
                out.append((index..<(index + 1), size))
            }
        }
        return out
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = self.rows(subviews.map { $0.sizeThatFits(.unspecified) }, width: proposal.width ?? .infinity)
        return CGSize(width: rows.map(\.size.width).max() ?? 0,
                      height: rows.map(\.size.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var y = bounds.minY
        for row in rows(sizes, width: bounds.width) {
            var x = trailing ? bounds.maxX - row.size.width : bounds.minX
            for index in row.items {
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sizes[index]))
                x += sizes[index].width + spacing
            }
            y += row.size.height + spacing
        }
    }
}

/// Friends to put in a group, several at once, under what else is asked.
private struct FriendPicker<Top: View>: View {
    @Environment(AppModel.self) private var model
    /// Raw uuids.
    var without: Set<String> = []
    let most: Int
    var fewest = 1
    @Binding var picked: [PlayerProfile.Friend]
    @ViewBuilder let top: Top
    @State private var friends: [PlayerProfile.Friend]?
    @State private var error: Error?
    @State private var filter = ""

    private var term: String { filter.trimmingCharacters(in: .whitespaces) }
    private var free: [PlayerProfile.Friend] { (friends ?? []).filter { !without.contains($0.raw) && !$0.playerID.isEmpty } }

    var body: some View {
        List {
            if term.isEmpty { top }
            people
        }
        .scrollDismissesKeyboard(.immediately)
        .searchable(text: $filter, prompt: "Search Friends")
        .task { await load() }
        .onChange(of: model.isOnline) { _, online in
            if online, friends == nil { Task { await load() } }
        }
        // The profile lists 250 of them: any after that are found by searching.
        .task(id: filter) {
            guard let friends, friends.count >= 250, let query = PlayerSearch.term(term) else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let found = try? await model.account.searchPlayers(query), !Task.isCancelled else { return }
            let known = Set(friends.map(\.raw))
            let more = found.results.filter { $0.relation == .friends && !known.contains(PlayerID.raw($0.playerID) ?? $0.playerID) }
            if !more.isEmpty { self.friends = NewMessageSheet.sorted(friends + more.map(PlayerProfile.Friend.init)) }
        }
    }

    private var people: some View {
        let shown = term.isEmpty ? free : free.filter { $0.username.localizedCaseInsensitiveContains(term) }
        return Section {
            if friends == nil {
                if let error {
                    Text(model.isOnline ? error.localizedDescription : String(localized: "Your friends show up here once you're back online."))
                        .foregroundStyle(Palette.secondaryText)
                    Button("Try Again") { Task { await load() } }
                        .disabled(!model.isOnline)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            } else if free.count < fewest {
                Text(without.isEmpty ? String(localized: "You need at least two friends to make a group.") : String(localized: "All your friends are already in this group."))
                    .foregroundStyle(Palette.secondaryText)
            } else {
                ForEach(shown) { friend in row(friend) }
                if shown.isEmpty {
                    Text("Nobody by that name.").foregroundStyle(Palette.secondaryText)
                }
            }
        } header: {
            Text(picked.isEmpty ? (fewest > 1 ? String(localized: "Pick two or more friends") : String(localized: "Friends")) : MessageGroup.list(picked.map(\.username), most: 4))
                .foregroundStyle(Palette.secondaryText)
                .textCase(nil)
        }
    }

    private func row(_ friend: PlayerProfile.Friend) -> some View {
        let on = picked.contains { $0.id == friend.id }
        return Button {
            if on { picked.removeAll { $0.id == friend.id } } else { picked.append(friend) }
        } label: {
            HStack(spacing: 12) {
                Avatar(url: friend.pictureURL, size: 40)
                WholeWords(friend.username)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 8)
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(on ? Palette.accent : Palette.secondaryText)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!on && picked.count >= most)
        .accessibilityAddTraits(on ? .isSelected : [])
        .haptic(on: on)
    }

    private func load() async {
        guard friends == nil else { return }
        error = nil
        do {
            friends = NewMessageSheet.sorted(try await model.account.profile().friends?.accepted ?? [])
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error
        }
    }
}

extension PlayerProfile.Friend {
    var raw: String { PlayerID.raw(playerID) ?? playerID.lowercased() }
}

// MARK: - A new group

/// Pushed from New Message.
struct NewGroupView: View {
    @Environment(AppModel.self) private var model
    let made: (MessagePerson) -> Void
    @State private var name = ""
    @State private var picked: [PlayerProfile.Friend] = []
    @State private var working = false
    @State private var problem: String?
    /// By who and what was asked: one made although its answer was lost is found again.
    @State private var nonces: [String: String] = [:]

    private var most: Int { (MessageGroup.Limits.known ?? .init()).max - 1 }

    var body: some View {
        FriendPicker(most: most, fewest: MessageGroup.fewest, picked: $picked) {
            Section {
                TextField("Group Name (Optional)", text: $name)
                    .groupNameField($name)
            } footer: {
                Text("Everyone in it sees the name. Empanadas.io can read it too.").foregroundStyle(Palette.secondaryText)
            }
        }
        .disabled(working)
        .navigationTitle("New Group")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if working {
                    ProgressView()
                } else {
                    Button("Create") { Task { await create() } }
                        .disabled(picked.count < MessageGroup.fewest || !model.isOnline)
                }
            }
        }
        .problemAlert($problem)
    }

    private func create() async {
        guard !working else { return }
        working = true
        defer { working = false }
        let who = picked.map(\.raw), name = MessageGroup.cleaned(self.name)
        let asked = who.sorted().joined(separator: ",") + "|" + name
        let nonce = nonces[asked] ?? MessageText.nonce()
        nonces[asked] = nonce
        do {
            let change = try await model.account.createGroup(who, name: name, nonce: nonce)
            Haptics.play("success")
            model.conversationChanges += 1
            made(change.with)
        } catch {
            Haptics.play("error")
            if (error as? AccountError) == .signedOut { model.observe(.unsure) }
            let names = Dictionary(picked.map { ($0.raw, $0.username) }, uniquingKeysWith: { first, _ in first })
            problem = MessageRefusal.groupChangeText(error) { names[$0] }
        }
    }
}

private struct AddPeopleView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let conversation: ConversationModel
    @State private var picked: [PlayerProfile.Friend] = []
    @State private var problem: String?

    var body: some View {
        let group = conversation.group ?? MessageGroup(id: "")
        FriendPicker(without: Set(group.members.map(\.id)), most: max(0, group.max - group.count), picked: $picked) {}
        .disabled(conversation.working)
        .navigationTitle("Add People")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if conversation.working {
                    ProgressView()
                } else {
                    Button("Add") { Task { await add() } }
                        .disabled(picked.isEmpty || !model.isOnline)
                }
            }
        }
        .problemAlert($problem)
    }

    private func add() async {
        let who = picked.map(\.raw)
        let names = Dictionary(picked.map { ($0.raw, $0.username) }, uniquingKeysWith: { first, _ in first })
        problem = await conversation.change(app: model, names: names) { try await $0.addToGroup($1, who) }
        if problem == nil { dismiss() }
    }
}

// MARK: - Who is in it

struct GroupInfoView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let conversation: ConversationModel
    /// Opened to add people.
    var adding = false
    /// Left from here.
    let left: () -> Void
    @State private var addingPeople = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var removing: MessageGroup.Member?
    @State private var leaving = false
    @State private var problem: String?

    private var group: MessageGroup { conversation.group ?? MessageGroup(id: conversation.playerID) }
    private var runs: Bool { group.runs(model.account.me) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 8) {
                        GroupAvatar(group: group, size: 84, ring: Color(uiColor: .systemGroupedBackground))
                        Text(conversation.title)
                            .font(.title2.weight(.bold))
                            .multilineTextAlignment(.center)
                            .accessibilityAddTraits(.isHeader)
                        Text(group.isMember ? group.countText
                             : MessageRefusal.groupText(group.state.rawValue) + " " + String(localized: "You can still read what you had."))
                            .font(.subheadline)
                            .foregroundStyle(Palette.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                }
                .listRowBackground(Color.clear)
                if group.isMember { inside }
            }
            .disabled(conversation.working)
            .navigationTitle("Group Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(isPresented: $addingPeople) { AddPeopleView(conversation: conversation) }
            .profileDestinations()
        }
        .onAppear { if adding { addingPeople = true } }
        .alert("Name This Group", isPresented: $renaming) {
            TextField("Group Name", text: $newName)
                .groupNameField($newName)
            Button("Save") {
                let name = MessageGroup.cleaned(newName)
                guard name != group.name else { return }
                change { try await $0.renameGroup($1, name) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Everyone in it sees the name. Empanadas.io can read it too.")
        }
        .confirmationDialog(removing.map { String(localized: "Remove \($0.person.username)?") } ?? "", isPresented: Binding(
            get: { removing != nil },
            set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { member in
            Button("Remove", role: .destructive) { change { try await $0.removeFromGroup($1, member.id) } }
        } message: { _ in
            Text("They keep the messages they have and get no new ones. Only you can add them back.")
        }
        .confirmationDialog(String(localized: "Leave \(conversation.title)?"), isPresented: $leaving, titleVisibility: .visible) {
            Button("Leave Group", role: .destructive) {
                Task {
                    problem = await conversation.leave(app: model)
                    if problem == nil { left() }
                }
            }
        } message: {
            Text(LeaveGroupText.message(runs: runs && group.count > 1))
        }
        .problemAlert($problem)
    }

    @ViewBuilder
    private var inside: some View {
        Section {
            Button {
                newName = group.name
                renaming = true
            } label: {
                LabeledContent {
                    Text(group.name.isEmpty ? String(localized: "None") : group.name)
                } label: {
                    Text("Name").foregroundStyle(Color.primary)
                }
            }
            .disabled(!model.isOnline)
        } footer: {
            if group.name.isEmpty {
                Text("Without a name, it's called after who is in it.").foregroundStyle(Palette.secondaryText)
            }
        }
        Section {
            if !group.isFull {
                Button { addingPeople = true } label: {
                    Label("Add People", systemImage: "person.badge.plus")
                }
                .disabled(!model.isOnline)
            }
            ForEach(group.listed) { member in row(member) }
        } header: {
            Text("\(group.count) of up to \(group.max) people").foregroundStyle(Palette.secondaryText).textCase(nil)
        } footer: {
            Text(runs ? String(localized: "Anyone here can add their friends, who are in right away. Swipe a name to remove someone.")
                 : String(localized: "Anyone here can add their friends, who are in right away.")).foregroundStyle(Palette.secondaryText)
        }
        Section {
            Button(role: .destructive) { leaving = true } label: {
                Label {
                    Text("Leave Group")
                } icon: {
                    Image(systemName: "rectangle.portrait.and.arrow.right").foregroundStyle(.red)
                }
            }
            .disabled(!model.isOnline)
        }
    }

    @ViewBuilder
    private func row(_ member: MessageGroup.Member) -> some View {
        if member.isMe || member.person.playerID.isEmpty {
            words(member)
        } else {
            NavigationLink(value: ProfileRoute.player(id: member.person.playerID, name: member.person.username)) { words(member) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if runs { remove(member).tint(.red) }
                }
                .contextMenu {
                    if runs { remove(member) }
                }
        }
    }

    private func remove(_ member: MessageGroup.Member) -> some View {
        Button(role: .destructive) { removing = member } label: {
            Label("Remove", systemImage: "person.badge.minus")
        }
        .disabled(!model.isOnline)
    }

    private func words(_ member: MessageGroup.Member) -> some View {
        let about = Self.about(member)
        return HStack(spacing: 12) {
            Avatar(url: member.person.pictureURL, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                WholeWords(member.person.username)
                    .font(.body.weight(.semibold))
                if !about.isEmpty {
                    Text(about)
                        .font(.caption)
                        .foregroundStyle(Palette.secondaryText)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func about(_ member: MessageGroup.Member) -> String {
        [member.isMe ? String(localized: "You") : nil,
         member.isOwner ? String(localized: "Owner") : nil,
         member.isBlocked ? String(localized: "Blocked") : member.person.relation == .friends ? String(localized: "Friend") : nil,
         member.hasKeys || member.isMe ? nil : String(localized: "Can't read messages here yet")]
            .compactMap { $0 }.joined(separator: " \u{00B7} ")
    }

    private func change(_ ask: @escaping @MainActor (AccountAPI, String) async throws -> GroupChange) {
        Task { problem = await conversation.change(app: model, ask) }
    }
}

enum LeaveGroupText {
    static func message(runs: Bool) -> String {
        let all = String(localized: "You won't get its new messages, and nobody can add you back for a day.")
        return runs ? all + " " + String(localized: "Whoever has been in it longest runs it from then on.") : all
    }
}

private extension View {
    func groupNameField(_ name: Binding<String>) -> some View {
        autocorrectionDisabled()
            .onChange(of: name.wrappedValue) { _, typed in
                let kept = MessageText.prefix(typed, scalars: (MessageGroup.Limits.known ?? .init()).nameLength)
                if kept != typed { name.wrappedValue = kept }
            }
    }

    func problemAlert(_ problem: Binding<String?>) -> some View {
        alert("Couldn't Do That", isPresented: Binding(get: { problem.wrappedValue != nil }, set: { if !$0 { problem.wrappedValue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem.wrappedValue ?? "")
        }
    }
}
