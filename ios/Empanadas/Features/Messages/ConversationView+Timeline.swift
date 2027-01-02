import SwiftUI
import UIKit

extension ConversationView {
    /// The other player's ask for this player's copy, unless put off.
    var pendingAsk: MessageRestore.Theirs? {
        guard let ask = conversation.restore?.theirs, !conversation.laterCopies.contains(ask.device) else { return nil }
        return ask
    }

    var ownAsk: MessageRestore.Mine? {
        guard let mine = conversation.restore?.mine, mine.state != "done",
              !(mine.state == "declined" && conversation.laterCopies.contains("declined:" + mine.device)) else { return nil }
        return mine
    }

    func copyHeadline() -> String {
        if let progress = conversation.copyProgress { return String(localized: "Sending your copy to \(name): \(progress)") }
        if let ask = pendingAsk {
            return ask.started ? String(localized: "\(name) is still waiting for the rest of your copy of these messages.")
                : String(localized: "\(name) is on a new device and asked for your copy of these messages.")
        }
        guard let mine = ownAsk else { return "" }
        switch mine.state {
        case "sending": return MessageHistoryModel.progress(String(localized: "\(name) is sending their copy: received"), walked: mine.done, total: mine.total)
        case "declined": return String(localized: "\(name) didn't send their copy.")
        default: return String(localized: "Asked \(name) for their copy. Read them this code by call or in person, so they know it is this \(AccountAPI.deviceLabel): \(mine.code)")
        }
    }

    func copyWarning(_ ask: MessageRestore.Theirs) -> String {
        let when = ask.created.map { " " + $0.formatted(.relative(presentation: .named)) } ?? ""
        let device = ask.label.isEmpty ? String(localized: "a new device") : ask.label
        return [String(localized: "\(name) asked\(when) from \u{201C}\(device)\u{201D}. It will be able to read every message between you that this \(AccountAPI.deviceLabel) can. Your other conversations aren't included."),
                String(localized: "Only send it if you know \(name) got a new device. Anyone signed in to their account can ask."),
                String(localized: "Call or meet \(name) and have them read you the 16-character code shown where they asked, then type it here.")]
            .joined(separator: "\n\n")
    }

    func joins(_ a: DirectMessage?, _ b: DirectMessage?, _ notes: [Int: [MessageNote]]) -> Bool {
        guard let a, let b, a.kind == nil, b.kind == nil, a.fromMe == b.fromMe, a.sender == b.sender, let first = a.sent, let second = b.sent,
              second.timeIntervalSince(first) < 120, Calendar.current.isDate(first, inSameDayAs: second),
              a.edited == nil, !a.deleted, !b.deleted, !a.untraced, b.replyTo == nil, a.reactions.isEmpty,
              b.id != conversation.unreadFrom, revealed != a.id else { return false }
        return MessageNote.covers(notes[b.id] ?? [], notes[a.id] ?? [])
    }

    var hasSealed: Bool {
        conversation.messages.contains(where: { $0.sealed && !$0.deleted })
    }

    var rows: [Row] {
        var out: [Row] = []
        // One notice at a time: an ask for this player's copy, their own ask, what can't be read here, then devices that changed.
        let copy = conversation.loaded && (pendingAsk != nil || ownAsk != nil || conversation.copyProgress != nil)
        let restore = !copy && conversation.loaded && !historyHintSeen && hasSealed
        if conversation.loaded && conversation.e2ee.on {
            out.append(.encrypted)
            if case .changed(let theirs, _) = conversation.check {
                out.append(.unverified(theirs: theirs))
            } else if !copy && !restore, let fresh = conversation.newDevices {
                out.append(.devices(fresh))
            }
        }
        if copy { out.append(.copy) } else if restore { out.append(.history) }
        let (messageRows, previous) = timeline()
        out += messageRows
        let calendar = Calendar.current
        if let first = conversation.pending.first, previous.map({ !calendar.isDate($0, inSameDayAs: first.at) }) ?? true {
            out.append(.day(first.at))
        }
        out += conversation.pending.map { Row.pending($0) }
        if conversation.hasNewer { out.append(.newer) }
        if conversation.seenMessageID != nil { out.append(.seen) }
        if conversation.theyAreTyping && !conversation.hasNewer { out.append(.typing) }
        return out
    }

    /// The messages' rows (days, gaps, the unread line, grouping) and the last one's time. Built again only when the messages, the unread line or the message shown revealed change: the screen is drawn again for much else (scrolling to the end, the keyboard, the pill), and each time walked every message.
    func timeline() -> (rows: [Row], lastSent: Date?) {
        // Read every time, so the screen goes on following the messages whether or not the cache is used.
        let all = conversation.messages
        let blocked = Set((group?.members ?? []).filter(\.isBlocked).map(\.id))
        let key = TimelineCache.Key(conversation: ObjectIdentifier(conversation), revision: conversation.revision,
                                    unreadFrom: conversation.unreadFrom, revealed: revealed, encrypted: conversation.expectsEncryption,
                                    unfolded: unfolded, blocked: blocked)
        if timelineCache.key == key { return (timelineCache.rows, timelineCache.lastSent) }
        var out: [Row] = []
        let notes = MessageNote.all(in: all, encrypted: conversation.expectsEncryption, me: MessageStore.owner, partner: conversation.playerID)
        let calendar = Calendar.current
        var previous: Date?
        // In a group: who the last one drawn is from, until something else comes between.
        var writer: String?
        for (index, message) in all.enumerated() {
            let rows = out.count
            if let sent = message.sent {
                if previous.map({ !calendar.isDate($0, inSameDayAs: sent) }) ?? true {
                    out.append(.day(sent))
                } else if let last = previous, sent.timeIntervalSince(last) > MessageTime.gapAfter {
                    out.append(.gap(sent))
                }
            }
            if message.id == conversation.unreadFrom { out.append(.unread) }
            if out.count > rows { writer = nil }
            if isFolded(message) {
                if out.count == rows, case .folded(let run) = out.last, run.last?.sender == message.sender {
                    out[out.count - 1] = .folded(run + [message])
                } else {
                    face(&out)
                    out.append(.folded([message]))
                }
                writer = nil
            } else if message.kind == nil {
                let before = index > 0 ? all[index - 1] : nil
                let after = index + 1 < all.count ? all[index + 1] : nil
                let joinsNext = joins(message, after, notes)
                let theirs = message.fromMe ? nil : message.sender
                if theirs == nil || theirs != writer { face(&out) }
                out.append(.message(message, Grouping(joinsPrevious: joins(before, message, notes), joinsNext: joinsNext,
                                                      named: theirs != nil && theirs != writer, notes: joinsNext ? [] : notes[message.id] ?? [])))
                writer = theirs
            } else {
                face(&out)
                out.append(.event(message))
                writer = nil
            }
            if let sent = message.sent { previous = sent }
        }
        face(&out)
        timelineCache.key = key
        timelineCache.rows = out
        timelineCache.lastSent = previous
        return (out, previous)
    }

    func isFolded(_ message: DirectMessage) -> Bool {
        conversation.isBlocked(message) && !unfolded.contains(message.id)
    }

    /// The last message of someone else's so far ends theirs: its writer's picture goes beside it.
    private func face(_ rows: inout [Row]) {
        guard let last = rows.lastIndex(where: { if case .message = $0 { true } else { false } }),
              case .message(let message, var grouping) = rows[last], message.sender != nil, !message.fromMe, !grouping.faced else { return }
        grouping.faced = true
        rows[last] = .message(message, grouping)
    }

    /// Down to the newest: how many came while scrolled up, else just the arrow.
    @ViewBuilder
    func latestButton(_ proxy: ScrollViewProxy) -> some View {
        if newBelow > 0 || (!atEnd && !conversation.messages.isEmpty) {
            Button {
                newBelow = 0
                Task {
                    if conversation.hasNewer { await conversation.showLatest(app: model) }
                    withAnimation(.smooth) { proxy.scrollTo("end", anchor: .bottom) }
                }
            } label: {
                if newBelow > 0 {
                    Label(String(localized: "\(newBelow) New Messages"), systemImage: "arrow.down")
                        .font(.footnote.weight(.semibold))
                } else {
                    Image(systemName: "arrow.down")
                        .font(.footnote.weight(.bold))
                        .accessibilityLabel("Latest Messages")
                }
            }
            .buttonStyle(.readableProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    if conversation.hasMore {
                        if conversation.olderFailed {
                            Button("Couldn't Load Earlier Messages. Try Again") {
                                Task { await conversation.loadOlder(app: model) }
                            }
                            .font(.footnote)
                            .padding(.vertical, 8)
                        } else {
                            ProgressView()
                                .padding(.vertical, 8)
                                .task(id: conversation.messages.first?.id) { await conversation.loadOlder(app: model) }
                        }
                    }
                    ForEach(rows) { row in
                        rowView(row)
                    }
                    Color.clear.frame(height: 8).id("end")
                        .onAppear {
                            atEnd = true
                            newBelow = 0
                        }
                        .onDisappear { atEnd = false }
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .readableWidth(ReadableWidth.narrow)
            }
            .defaultScrollAnchor(.bottom)
            .modifier(StaysAtEnd(settling: $settling, loaded: conversation.loaded) { proxy.scrollTo("end", anchor: .bottom) })
            .scrollDismissesKeyboard(.interactively)
            .overlay { placeholder }
            .overlay(alignment: .bottom) {
                latestButton(proxy)
            }
            .animation(.smooth, value: newBelow > 0)
            .animation(.smooth, value: atEnd)
            // Scrolled to at the end, or yours; further up, the pill says so.
            .onChange(of: conversation.messages.last?.id) { old, new in
                if conversation.takeShownLatest() {
                    newBelow = 0
                    withAnimation(.smooth) { proxy.scrollTo("end", anchor: .bottom) }
                    return
                }
                if conversation.takeQuietAppend() { return }
                // Just opened: an animation would aim at where the end was guessed to be.
                if old == nil {
                    proxy.scrollTo("end", anchor: .bottom)
                    return
                }
                // An older page in its place (a jump): nothing came.
                if let old, let new, new < old { return }
                if atEnd || conversation.messages.last?.fromMe == true {
                    withAnimation(.smooth) { proxy.scrollTo("end", anchor: .bottom) }
                } else {
                    let after = old ?? Int.max
                    let came = conversation.messages.filter { !$0.fromMe && $0.kind == nil && $0.id > after && !isFolded($0) }.count
                    if came > 0 || group == nil { newBelow += max(1, came) }
                }
            }
            // One on its way (sent from the box): scroll to it. One landing or deleted leaves the reader where they are.
            .onChange(of: conversation.pending.count) { was, now in
                guard now > was else { return }
                withAnimation(.smooth) { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: typing) { _, focused in
                guard focused else { return }
                withAnimation(.smooth) {
                    if let about = conversation.editing ?? conversation.replying {
                        // High enough to stay clear of the keyboard.
                        proxy.scrollTo("m-\(about.id)", anchor: UnitPoint(x: 0.5, y: 0.25))
                    } else if !conversation.hasNewer {
                        proxy.scrollTo("end", anchor: .bottom)
                    }
                }
            }
            // Its page (around=), else earlier pages until it is there (at most 60, for a site before around=), then scrolled to.
            .task(id: conversation.loaded) {
                guard let target = focus, conversation.loaded else { return }
                let found = await conversation.reveal(target, app: model)
                var pages = 0
                while found == .gone, conversation.message(target) == nil, conversation.hasMore, !conversation.olderFailed, pages < 60, !Task.isCancelled {
                    if conversation.isLoadingOlder {
                        try? await Task.sleep(for: .milliseconds(150))
                        continue
                    }
                    await conversation.loadOlder(app: model)
                    pages += 1
                }
                focus = nil
                try? await Task.sleep(for: .milliseconds(100))
                jumpTo = target
            }
            .onChange(of: jumpTo) { _, id in
                guard let id else { return }
                jumpTo = nil
                settling = false
                Task {
                    let showing = conversation.message(id) != nil
                    switch await conversation.reveal(id, app: model) {
                    case .shown:
                        if let message = conversation.message(id), isFolded(message) { unfolded.insert(id) }
                        if !showing { try? await Task.sleep(for: .milliseconds(100)) }
                        withAnimation(.smooth) {
                            proxy.scrollTo("m-\(id)", anchor: .center)
                            jumpedTo = id
                        }
                        try? await Task.sleep(for: .seconds(2))
                        if jumpedTo == id { withAnimation(.smooth) { jumpedTo = nil } }
                    case .gone: conversation.actionError = String(localized: "That message isn't here any more.")
                    case .unreachable: conversation.actionError = String(localized: "Couldn't load that message. Check your connection and try again.")
                    }
                }
            }
        }
    }

    // In parts: as one expression it is more than the compiler will type-check.
    var watchedList: some View {
        messageList
        .onAppear {
            conversation.appeared(app: model)
            model.openConversation = conversation.playerID
            model.openConversationScreen = screenID
            PushNotifications.shared.conversationShown(with: conversation.playerID)
            takeUnsentReply()
        }
        .onDisappear {
            conversation.disappeared(app: model)
            if model.openConversationScreen == screenID { model.openConversation = nil }
        }
        .onChange(of: model.isOnline) { _, online in
            if online { conversation.backOnline(app: model) }
        }
        .onChange(of: conversation.messages.last?.id) { _, _ in model.conversationChanges += 1 }
        .onChange(of: conversation.messages.count) { _, _ in
            PushNotifications.shared.conversationShown(with: conversation.playerID)
        }
        .onChange(of: conversation.composerEpoch) { _, _ in
            guard typing else { return }
            typing = false
            Task { @MainActor in typing = true }
        }
        .onChange(of: conversation.draft) { _, _ in
            conversation.noteActivity()
            conversation.draftChanged(app: model)
        }
    }

    var unlockingList: some View {
        watchedList
        .modifier(SolidTopEdge())
        .onChange(of: model.messagesArrived) { _, _ in
            Task { await conversation.unlockArrived(app: model) }
        }
    }

    var framedList: some View {
        unlockingList
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .safeAreaInset(edge: .top, spacing: 0) {
            if conversation.offline && conversation.loaded {
                Label("Couldn't reach Empanadas.io. Showing what's saved on this \(AccountAPI.deviceLabel).", systemImage: "wifi.slash")
                    .font(.footnote)
                    .foregroundStyle(Palette.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.bar)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.smooth, value: conversation.offline)
        .background(Color(uiColor: .systemBackground))
        .navigationTitle(conversation.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { titleView }
            ToolbarItem(placement: .topBarTrailing) { moreMenu }
        }
        .navigationDestination(isPresented: $showingProfile) {
            ProfileView(id: conversation.playerID, name: conversation.with?.username)
        }
        .navigationDestination(item: $profile) { ProfileView(id: $0.person.playerID, name: $0.person.username) }
    }
}

/// Scrolled to the end again as its rows, whose heights are guesses until drawn, or what's around it change size.
private struct StaysAtEnd: ViewModifier {
    @Binding var settling: Bool
    let loaded: Bool
    let land: () -> Void

    func body(content: Content) -> some View {
        following(content)
            .task(id: loaded) {
                guard loaded, settling else { return }
                try? await Task.sleep(for: .seconds(1.5))
                settling = false
            }
    }

    @ViewBuilder
    private func following(_ content: Content) -> some View {
        if #available(iOS 18, *) {
            content
                .onScrollGeometryChange(for: [CGFloat].self) {
                    [$0.contentSize.height, $0.containerSize.height, $0.contentInsets.top, $0.contentInsets.bottom]
                } action: { _, _ in
                    if settling { land() }
                }
                .onScrollPhaseChange { _, phase in
                    if settling, phase == .interacting { settling = false }
                }
        } else {
            content
        }
    }
}

/// Beside the inbox, where a bubble passing behind the title made it hard to read.
private struct SolidTopEdge: ViewModifier {
    @Environment(\.openMessages) private var openMessages

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.scrollEdgeEffectStyle(openMessages == nil ? nil : .hard, for: .top)
        } else {
            content
        }
    }
}
