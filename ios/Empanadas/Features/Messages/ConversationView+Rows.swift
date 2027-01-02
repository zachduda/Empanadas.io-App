import SwiftUI
import UIKit

extension ConversationView {
    @ViewBuilder
    func rowView(_ row: Row) -> some View {
        switch row {
        case .encrypted:
            Label(encryptionNote, systemImage: "lock.fill")
                .font(.caption2)
                .foregroundStyle(Palette.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.bottom, 6)
        case .devices(let fresh):
            VStack(spacing: 12) {
                Label(devicesHeadline(fresh), systemImage: "lock.trianglebadge.exclamationmark")
                    .font(.caption)
                    .multilineTextAlignment(.center)
                HStack {
                    Button("Details") { devicesDetails = devicesNote(fresh) }
                    Button("Got It") { conversation.dismissNewDevices(app: model) }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.readableBordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.bottom, 6)
            .accessibilityElement(children: .contain)
        case .unverified(let theirs):
            VStack(spacing: 12) {
                Label(theirs ? String(localized: "\(name) has a new device or backup since you verified them.")
                        : String(localized: "You have a new device or backup since you verified \(name)."),
                      systemImage: "exclamationmark.shield")
                    .font(.caption)
                    .multilineTextAlignment(.center)
                HStack {
                    Button("Verify Again") { verifyingFriend = true }
                    if !theirs { Button("I Added It") { conversation.takeOwnDevices(app: model) } }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.readableBordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.bottom, 6)
            .accessibilityElement(children: .contain)
        case .history:
            VStack(spacing: 12) {
                Label("Some messages here can't be read on this \(AccountAPI.deviceLabel) yet.",
                      systemImage: "lock.rotation")
                    .font(.caption)
                    .multilineTextAlignment(.center)
                HStack {
                    Button("Restore") {
                        historyStart = .restore
                        gettingHistory = true
                    }
                    Button("Not Now") { historyHintSeen = true }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.readableBordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.bottom, 6)
        case .copy:
            VStack(spacing: 12) {
                Label(copyHeadline(), systemImage: "clock.arrow.circlepath")
                    .font(.caption)
                    .multilineTextAlignment(.center)
                HStack {
                    if conversation.copyProgress != nil {
                        ProgressView().controlSize(.small)
                    } else if let ask = pendingAsk {
                        Button("Review") { reviewingCopy = ask }
                        Button("Later") { conversation.copyLater(ask.device) }
                    } else if let mine = ownAsk, mine.state == "declined" {
                        Button("OK") { conversation.copyLater("declined:" + mine.device) }
                    } else if let mine = ownAsk, mine.state != "sending" {
                        Button("Cancel") { Task { await conversation.cancelAsk(app: model) } }
                    }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.readableBordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .disabled(conversation.working)
            }
            .padding(14)
            .frame(maxWidth: .infinity)
            .background((pendingAsk != nil ? Color.orange : Color.secondary).opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.bottom, 6)
        case .event(let message):
            Label(eventText(message), systemImage: eventSymbol(message))
                .font(.caption.weight(.semibold))
                .foregroundStyle(Palette.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
        case .day(let date):
            HStack(spacing: 10) {
                VStack { Divider() }
                Text(MessageTime.day(date))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Palette.secondaryText)
                    .layoutPriority(1)
                VStack { Divider() }
            }
            .padding(.top, 16)
            .padding(.bottom, 4)
            .accessibilityElement(children: .combine)
        case .gap(let date):
            Text(MessageTime.gap(date))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Palette.secondaryText)
                .padding(.top, 12)
                .padding(.bottom, 4)
        case .unread:
            HStack(spacing: 10) {
                VStack { Divider().overlay(Color.red.opacity(0.5)) }
                Text("New Messages")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Palette.dangerText)
                    .layoutPriority(1)
                VStack { Divider().overlay(Color.red.opacity(0.5)) }
            }
            .padding(.vertical, 8)
            .accessibilityElement(children: .combine)
        case .folded(let messages):
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { folded(messages) }
                VStack(spacing: 6) { folded(messages) }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Palette.secondaryText)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
        case .message(let message, let grouping):
            VStack(alignment: message.fromMe ? .trailing : .leading, spacing: 4) {
                if grouping.named {
                    Text(conversation.writer(of: message))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Palette.secondaryText)
                        .lineLimit(1)
                        .padding(.leading, 13)
                        .padding(.top, 4)
                        .accessibilityHidden(true)
                }
                if let replyTo = message.replyTo, !message.deleted {
                    quote(replyTo, fromMe: message.fromMe)
                }
                Bubble(text: message.hasPhoto ? message.caption : message.shownText, fromMe: message.fromMe, sent: message.sent, faded: false, sender: conversation.writer(of: message),
                       muted: message.deleted || message.sealed,
                       highlighted: conversation.editing?.id == message.id || jumpedTo == message.id,
                       joinsPrevious: grouping.joinsPrevious, joinsNext: grouping.joinsNext,
                       photo: message.hasPhoto ? .message(message) : nil,
                       report: { reporting = (message, $0) })
                    .onTapGesture(count: 2) { heart(message) }
                    .onTapGesture { tapped(message) }
                    .contextMenu { messageActions(message) }
                    .accessibilityAction { tapped(message) }
                    .accessibilityActions { voiceOverActions(message) }
                    .overlay(alignment: .bottomLeading) {
                        if grouping.faced { face(of: message.sender).offset(x: -Self.faceRoom) }
                    }
                if revealed == message.id, let sent = message.sent {
                    Text(sent.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(Palette.secondaryText)
                        .padding(.horizontal, 8)
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
                if !message.deleted && !message.reactions.isEmpty {
                    reactionsView(message)
                }
                if message.untraced {
                    Label(untracedNote(message), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.untraced)
                        .multilineTextAlignment(message.fromMe ? .trailing : .leading)
                        .frame(maxWidth: 300, alignment: message.fromMe ? .trailing : .leading)
                        .padding(.horizontal, 8)
                }
                ForEach(grouping.notes, id: \.self) { note in
                    Label(noteText(note, message), systemImage: noteIcon(note))
                        .font(.caption2)
                        .foregroundStyle(Palette.secondaryText)
                        .multilineTextAlignment(message.fromMe ? .trailing : .leading)
                        .frame(maxWidth: 300, alignment: message.fromMe ? .trailing : .leading)
                        .padding(.horizontal, 8)
                }
                if message.edited != nil && !message.deleted {
                    Text("Edited")
                        .font(.caption2)
                        .foregroundStyle(Palette.secondaryText)
                        .padding(.horizontal, 8)
                }
            }
            .padding(.leading, message.sender == nil || message.fromMe ? 0 : Self.faceRoom)
            .frame(maxWidth: .infinity, alignment: message.fromMe ? .trailing : .leading)
            .offset(x: swipe.id == message.id ? swipe.offset : 0)
            .overlay(alignment: message.fromMe ? .trailing : .leading) {
                if swipe.id == message.id && abs(swipe.offset) > 12 {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .foregroundStyle(Palette.secondaryText)
                        .opacity(min(1, abs(swipe.offset) / Self.swipeToReply))
                        .accessibilityHidden(true)
                }
            }
            .simultaneousGesture(replySwipe(message))
            .padding(.top, grouping.joinsPrevious ? -2 : 4)
        case .pending(let message):
            VStack(alignment: .trailing, spacing: 4) {
                if let replyTo = message.replyTo {
                    quote(replyTo, fromMe: true)
                }
                Bubble(text: message.photo == nil ? message.text : MessageText.photoCaption(message.text), fromMe: true, sent: message.at, faded: message.failed == nil, sender: name,
                       status: message.failed != nil ? String(localized: "Not Sent") : message.waiting != nil ? String(localized: "Waiting to Send") : String(localized: "Sending"),
                       failed: message.failed != nil,
                       photo: message.photo == nil ? nil : .unsent(message), sending: message.failed == nil && message.waiting == nil)
                    .contextMenu { pendingActions(message) }
                    .accessibilityActions { pendingActions(message) }
                // Of those waiting, the first says why for them all.
                if let note = message.failed ?? (conversation.pending.first { $0.waiting != nil }?.id == message.id ? message.waiting : nil) {
                    VStack(alignment: .trailing, spacing: 8) {
                        Label(note, systemImage: message.failed == nil ? "clock" : "exclamationmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(message.failed == nil ? Palette.secondaryText : Palette.dangerText)
                            .multilineTextAlignment(.trailing)
                        HStack(spacing: 10) {
                            Button("Delete", role: .destructive) { conversation.discard(message) }
                                .buttonStyle(.readableBordered)
                            Button(message.stale == true ? String(localized: "Send") : String(localized: "Try Again")) { conversation.retry(message, app: model) }
                                .buttonStyle(.readableProminent)
                        }
                        .font(.caption.weight(.semibold))
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                    }
                    .padding(.top, 4)
                    .padding(.trailing, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        case .newer:
            Button {
                Task { await conversation.showLatest(app: model) }
            } label: {
                Label("Show Latest Messages", systemImage: "arrow.down")
                    .font(.footnote.weight(.semibold))
            }
            .buttonStyle(.readableBordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
        case .seen:
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Label(group == nil ? MessageTime.seen(conversation.seenAt, now: context.date) : seenText, systemImage: "checkmark")
            }
                .font(.caption2)
                .foregroundStyle(Palette.secondaryText)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 4)
        case .typing:
            TypingBubble()
                .overlay(alignment: .bottomLeading) {
                    if group != nil { face(of: conversation.typers.first).offset(x: -Self.faceRoom) }
                }
                .padding(.leading, group == nil ? 0 : Self.faceRoom)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(group == nil ? String(localized: "\(name) is typing") : typingText)
        }
    }

    // MARK: - In a group

    static let faceRoom: CGFloat = 34

    func face(of raw: String?) -> some View {
        let person = raw.flatMap { group?.people[$0] }
        return Button {
            profile = group?.members.first { $0.id == raw } ?? person.map { MessageGroup.Member(person: $0) }
        } label: {
            Avatar(url: person?.pictureURL, size: 28)
        }
        .buttonStyle(.plain)
        .disabled(person?.playerID.isEmpty != false)
        // Group Info has everyone's.
        .accessibilityHidden(true)
    }

    var typingText: String {
        let names = conversation.typers.map { group?.name(of: $0) ?? name }
        return names.count < 2 ? String(localized: "\(names.first ?? name) is typing\u{2026}") : String(localized: "\(MessageGroup.list(names)) are typing\u{2026}")
    }

    private var seenText: String {
        let readers = conversation.seenMessageID.map { conversation.readers(of: $0) } ?? []
        if readers.count > 1, readers.count == (group?.count ?? 0) - 1 { return String(localized: "Seen by everyone") }
        return String(localized: "Seen by \(MessageGroup.list(readers.map { group?.name(of: $0.who) ?? name }))")
    }

    @ViewBuilder
    private func folded(_ messages: [DirectMessage]) -> some View {
        Label(foldedText(messages), systemImage: "hand.raised.fill")
            .multilineTextAlignment(.center)
        Button("Show") { withAnimation(.snappy) { unfolded.formUnion(messages.map(\.id)) } }
            .buttonStyle(.readableBordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
    }

    private func foldedText(_ messages: [DirectMessage]) -> String {
        let who = messages.first.map { conversation.writer(of: $0) } ?? name
        return String(localized: "\(messages.count) messages from \(who), who you blocked")
    }

    /// Toward the middle.
    static let swipeToReply: CGFloat = 56

    func replySwipe(_ message: DirectMessage) -> some Gesture {
        DragGesture(minimumDistance: 16)
            .updating($swipe) { value, swipe, _ in
                guard let reach = replyReach(message, value.translation) else { return }
                if abs(swipe.offset) < Self.swipeToReply && reach >= Self.swipeToReply { Haptics.play("light") }
                swipe = ReplySwipe(id: message.id, offset: message.fromMe ? -reach : reach)
            }
            .onEnded { value in
                guard let reach = replyReach(message, value.translation), reach >= Self.swipeToReply else { return }
                conversation.startReplying(message)
                typing = true
            }
    }

    /// Theirs to the right, the viewer's to the left. Nil for a scroll, or a message that can't be replied to.
    func replyReach(_ message: DirectMessage, _ translation: CGSize) -> CGFloat? {
        let toward = message.fromMe ? -translation.width : translation.width
        guard conversation.canMessage, message.id > 0, !message.deleted,
              toward > 0, abs(translation.width) > abs(translation.height) * 1.5 else { return nil }
        return min(72, toward)
    }

    func isVeiled(_ message: DirectMessage) -> Bool { PhotoBubble.Source.message(message).isVeiled }

    /// A photo opens, once its blur is off; anything else says when it was sent.
    func tapped(_ message: DirectMessage) {
        if let photo = message.photo, message.hasPhoto {
            if isVeiled(message) {
                withAnimation(.snappy) { MessagePhotos.shared.reveal(photo) }
            } else {
                viewingPhoto = message
            }
        } else {
            withAnimation(.snappy) { revealed = revealed == message.id ? nil : message.id }
        }
    }

    func heart(_ message: DirectMessage) {
        guard conversation.canMessage && !message.deleted else { return }
        let love = "\u{2764}\u{FE0F}"
        Task { await conversation.react(message, emoji: message.reactions.mine == love ? "" : love, app: model) }
    }

    /// With the viewer's own when it isn't one of the usual.
    func choices(for message: DirectMessage) -> [String] {
        guard let mine = message.reactions.mine, !conversation.reactionChoices.contains(mine) else { return conversation.reactionChoices }
        return conversation.reactionChoices + [mine]
    }

    @ViewBuilder
    func messageActions(_ message: DirectMessage) -> some View {
        if conversation.canMessage && !message.deleted {
            Button {
                conversation.startReplying(message)
                typing = true
            } label: {
                Label("Reply", systemImage: "arrowshape.turn.up.left")
            }
            Picker("React", selection: Binding(
                get: { message.reactions.mine ?? "" },
                set: { emoji in Task { await conversation.react(message, emoji: emoji, app: model) } }
            )) {
                ForEach(choices(for: message), id: \.self) { emoji in
                    Text(verbatim: emoji).tag(emoji)
                }
            }
            .pickerStyle(.palette)
            if conversation.anyReaction {
                Button { reactingTo = message } label: {
                    Label("More Reactions…", systemImage: "face.smiling")
                }
            }
            if let mine = message.reactions.mine {
                Button {
                    Task { await conversation.react(message, emoji: "", app: model) }
                } label: {
                    Label("Take Off \(mine)", systemImage: "xmark.circle")
                }
            }
        }
        if message.photo != nil, message.hasPhoto, !isVeiled(message) {
            Button { sharePhoto(message) } label: {
                Label("Share Photo", systemImage: "square.and.arrow.up")
            }
        }
        if let words = words(of: message) {
            Button {
                UIPasteboard.general.string = words
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            ForEach(Array(MessageLinks.urls(in: words).prefix(3)), id: \.self) { url in
                Button {
                    openURL(url)
                } label: {
                    Label("Open \(url.host() ?? String(localized: "Link"))", systemImage: "safari")
                }
            }
        }
        if message.fromMe && !message.deleted {
            if conversation.canEdit(message) {
                Button {
                    conversation.startEditing(message)
                    typing = true
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
            }
            Button(role: .destructive) { deleting = message } label: {
                Label("Delete…", systemImage: "trash")
            }
        }
        // The site kept it a while for that.
        if !message.fromMe && message.id > 0 && (message.deleted || !message.sealed) {
            Menu {
                ForEach(ReportReason.allCases) { reason in
                    Button(reason.title) { reporting = (message, reason) }
                }
            } label: {
                Label("Report…", systemImage: "exclamationmark.bubble")
            }
        }
    }

    /// To copy: nil for a photo with no caption, or what can't be read here.
    func words(of message: DirectMessage) -> String? {
        guard !message.deleted, !message.sealed else { return nil }
        let words = message.hasPhoto ? message.caption : message.text
        return words.isEmpty ? nil : words
    }

    @ViewBuilder
    func pendingActions(_ message: PendingMessage) -> some View {
        let words = message.photo == nil ? message.text : MessageText.photoCaption(message.text)
        if !words.isEmpty {
            Button {
                UIPasteboard.general.string = words
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
        }
        let stuck = message.failed != nil || message.waiting != nil
        if !stuck, message.photo != nil {
            Button(role: .destructive) { conversation.discard(message) } label: {
                Label("Don't Send", systemImage: "xmark.circle")
            }
        }
        if stuck {
            Button { conversation.retry(message, app: model) } label: {
                Label(message.stale == true ? String(localized: "Send") : String(localized: "Try Again"), systemImage: "arrow.clockwise")
            }
            Button(role: .destructive) { conversation.discard(message) } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    func untracedNote(_ message: DirectMessage) -> String {
        if message.fromMe { return String(localized: "Can't be traced to one of your devices.") }
        let name = conversation.writer(of: message)
        return String(localized: "Can't be traced to one of \(name)'s devices. If that's unexpected, check with \(name).")
    }

    func noteText(_ note: MessageNote, _ message: DirectMessage) -> String {
        switch note {
        case .plain: return String(localized: "Not encrypted")
        case .time(let date):
            let when = date.formatted(date: .abbreviated, time: .shortened), name = conversation.writer(of: message)
            return message.fromMe ? String(localized: "Your device says this was sent \(when).") : String(localized: "\(name)'s device says this was sent \(when).")
        case .order: return String(localized: "Sent after a message that shows below it.")
        }
    }

    func noteIcon(_ note: MessageNote) -> String {
        switch note {
        case .plain: "lock.open"
        case .time: "clock"
        case .order: "arrow.up.arrow.down"
        }
    }

    @ViewBuilder
    func voiceOverActions(_ message: DirectMessage) -> some View {
        if message.photo != nil, message.hasPhoto {
            if !isVeiled(message) { Button("Share Photo") { sharePhoto(message) } }
        } else if message.sent != nil {
            Button(revealed == message.id ? String(localized: "Hide Time") : String(localized: "Show Time")) {
                withAnimation(.snappy) { revealed = revealed == message.id ? nil : message.id }
            }
        }
        if conversation.canMessage && !message.deleted {
            Button("Reply") {
                conversation.startReplying(message)
                typing = true
            }
            if conversation.anyReaction { Button("More Reactions") { reactingTo = message } }
            ForEach(choices(for: message), id: \.self) { emoji in
                Button(message.reactions.mine == emoji ? String(localized: "Take off \(emoji)") as String : String(localized: "React \(emoji)") as String) {
                    Task { await conversation.react(message, emoji: message.reactions.mine == emoji ? "" : emoji, app: model) }
                }
            }
        }
        if let words = words(of: message) {
            Button("Copy") { UIPasteboard.general.string = words }
            ForEach(Array(MessageLinks.urls(in: words).prefix(3)), id: \.self) { url in
                Button("Open \(url.host() ?? String(localized: "Link"))") { openURL(url) }
            }
        }
        if message.fromMe && !message.deleted {
            if conversation.canEdit(message) {
                Button("Edit") {
                    conversation.startEditing(message)
                    typing = true
                }
            }
            Button("Delete") { deleting = message }
        }
        if !message.fromMe && message.id > 0 && (message.deleted || !message.sealed) {
            ForEach(ReportReason.allCases) { reason in
                Button("Report as \(reason.title)") { reporting = (message, reason) }
            }
        }
    }

    func quote(_ id: Int, fromMe: Bool) -> some View {
        let target = conversation.message(id)
        let who = target.map { $0.fromMe ? String(localized: "You") : conversation.writer(of: $0) } ?? String(localized: "Reply (noun)", defaultValue: "Reply")
        let words = target.map { isFolded($0) ? String(localized: "Message from someone you blocked") : $0.shownText.split(whereSeparator: \.isNewline).joined(separator: " ") } ?? String(localized: "An earlier message")
        return Button { jumpTo = id } label: {
            VStack(alignment: .leading, spacing: 1) {
                Label(who, systemImage: "arrowshape.turn.up.left.fill")
                    .font(.caption2.weight(.semibold))
                Text(verbatim: words)
                    .font(.caption)
                    .oneLineUntilLargeText(4, scale: 1)
            }
            .foregroundStyle(Palette.secondaryText)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 280, alignment: fromMe ? .trailing : .leading)
        .accessibilityLabel(Text("Replying to \(who): \(words)"))
        .accessibilityHint("Shows the message this answers")
    }

    /// Tapping the viewer's takes it off; theirs adds the same.
    @ViewBuilder
    func reactionsView(_ message: DirectMessage) -> some View {
        if let everyone = message.reactions.everyone {
            WrappingRow(spacing: 4, trailing: message.fromMe) {
                ForEach(everyone, id: \.emoji) { groupPill(message, $0) }
            }
            .frame(maxWidth: 300, alignment: message.fromMe ? .trailing : .leading)
            .padding(.horizontal, 8)
        } else {
            pairReactions(message)
        }
    }

    private func groupPill(_ message: DirectMessage, _ shared: MessageReactions.Shared) -> some View {
        let me = model.account.me
        let names = (shared.who.contains { $0 == me } ? [String(localized: "You")] : []) + shared.who.filter { $0 != me }.map { group?.name(of: $0) ?? "" }
        return reactionPill(message, emoji: shared.emoji, mine: message.reactions.mine == shared.emoji, count: shared.who.count,
                            spoken: String(localized: "\(MessageGroup.list(names, most: 8)) reacted \(shared.emoji)"))
            .contextMenu {
                Section("Reacted \(shared.emoji)") {
                    ForEach(Array(names.enumerated()), id: \.offset) { Text(verbatim: $0.element) }
                }
            }
    }

    private func pairReactions(_ message: DirectMessage) -> some View {
        let r = message.reactions
        let both = r.mine != nil && r.mine == r.theirs
        return HStack(spacing: 4) {
            if both, let emoji = r.mine {
                reactionPill(message, emoji: emoji, mine: true, count: 2)
            } else {
                if let emoji = r.theirs { reactionPill(message, emoji: emoji, mine: false, count: 1) }
                if let emoji = r.mine { reactionPill(message, emoji: emoji, mine: true, count: 1) }
            }
        }
        .padding(.horizontal, 8)
    }

    func reactionPill(_ message: DirectMessage, emoji: String, mine: Bool, count: Int, spoken: String? = nil) -> some View {
        let spoken = spoken ?? (count > 1 ? String(localized: "You and \(name) reacted \(emoji)")
            : mine ? String(localized: "You reacted \(emoji)") : String(localized: "\(name) reacted \(emoji)"))
        return Button {
            Task { await conversation.react(message, emoji: mine ? "" : emoji, app: model) }
        } label: {
            HStack(spacing: 2) {
                Text(verbatim: emoji)
                if count > 1 {
                    Text("\(count)").font(.caption2.weight(.bold))
                }
            }
            .font(.footnote)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(mine ? Palette.accent.opacity(0.18) : Color(uiColor: .tertiarySystemFill), in: Capsule())
            .overlay(Capsule().strokeBorder(Color(uiColor: .systemBackground), lineWidth: 2))
        }
        .buttonStyle(.plain)
        // Taking your own off always works, as the site allows; adding theirs needs the box.
        .disabled(!mine && !conversation.canMessage)
        .accessibilityLabel(spoken)
        .accessibilityHint(mine ? String(localized: "Takes your reaction off") : String(localized: "Adds the same reaction"))
    }

    func devicesHeadline(_ fresh: NewDevices) -> String {
        let mine = fresh.mine > 0 || fresh.mineRecovery
        if let group, !fresh.who.isEmpty {
            let names = MessageGroup.list(fresh.who.map { group.name(of: $0) })
            if mine { return String(localized: "Your devices and \(names)'s changed.") }
            return fresh.who.count == 1 ? String(localized: "\(names) has a new device.") : String(localized: "\(names) have new devices.")
        }
        if mine && (fresh.theirs > 0 || fresh.theirsRecovery) { return String(localized: "Your devices and \(name)'s changed.") }
        if mine {
            if fresh.mineRecovery { return String(localized: "Your devices changed.") }
            return fresh.mine == 1 ? String(localized: "You have a new device.") : String(localized: "You have new devices.")
        }
        return fresh.theirs > 0 && !fresh.theirsRecovery
            ? (fresh.theirs == 1 ? String(localized: "\(name) has a new device.") : String(localized: "\(name) has new devices."))
            : String(localized: "\(name)'s devices changed.")
    }

    var devicesTitle: String {
        guard let fresh = conversation.newDevices else { return String(localized: "New Device") }
        return fresh.theirs == 0 && fresh.mine == 0 ? String(localized: "Backup Turned On") : String(localized: "New Device")
    }

    /// The site hands out the keys, so a new device is said, not taken without a word.
    func devicesNote(_ fresh: NewDevices) -> String {
        var parts: [String] = []
        if let group {
            if !fresh.who.isEmpty {
                let names = MessageGroup.list(fresh.who.map { group.name(of: $0) }, most: 8)
                parts.append(String(localized: "New messages are also encrypted for a new device or backup of \(names). If that's unexpected, check with them before sending anything private."))
            }
        } else {
            if fresh.theirs > 0 {
                parts.append(String(localized: "\(name) has \(fresh.theirs) new devices. New messages are encrypted for them too."))
            }
            if fresh.theirsRecovery { parts.append(String(localized: "\(name) turned on Message Backup, so new messages are also encrypted for their backup.")) }
            if fresh.theirs > 0 || fresh.theirsRecovery {
                parts.append(String(localized: "If that's unexpected, check with \(name) before sending anything private."))
            }
        }
        if fresh.mine > 0 { parts.append(String(localized: "Your account has \(fresh.mine) new devices that can read new messages.")) }
        if fresh.mineRecovery {
            parts.append(String(localized: "Message Backup was turned on for your account, so new messages are also encrypted for that backup."))
        }
        if fresh.mine > 0 || fresh.mineRecovery {
            parts.append(String(localized: "If you didn't do this, change your password and check your devices in Encrypted Messages."))
        }
        return parts.joined(separator: " ")
    }

    func eventText(_ message: DirectMessage) -> String {
        if message.auto { return String(localized: "Messages here are end-to-end encrypted.") }
        if message.kind == "e2ee_on" {
            return message.fromMe ? String(localized: "You turned on end-to-end encryption.") : String(localized: "\(name) turned on end-to-end encryption.")
        }
        if message.kind == "e2ee_off" {
            return message.fromMe ? String(localized: "You turned off end-to-end encryption.") : String(localized: "\(name) turned off end-to-end encryption.")
        }
        if let said = group?.note(message, me: model.account.me ?? MessageStore.owner) { return said }
        // Newer than this app. Not the site's own words for it, which could say anything here.
        return String(localized: "Update the app to see what changed here.")
    }

    func eventSymbol(_ message: DirectMessage) -> String {
        switch message.kind {
        case "e2ee_on": "lock.fill"
        case "e2ee_off": "lock.open.fill"
        default: MessageGroup.symbol(message.kind) ?? "info.circle.fill"
        }
    }

    var encryptionNote: String {
        if let group {
            let without = group.isMember ? group.withoutKeys : []
            let all = String(localized: "End-to-end encrypted. Only people in this group can read new messages.")
            return without.isEmpty ? all
                : all + " " + String(localized: "Not yet: \(MessageGroup.list(without)). They need to open Messages on the website or an updated app.")
        }
        let state = switch conversation.e2ee.by ?? "" {
        case "me": String(localized: "End-to-end encryption is on (you turned it on).")
        case "them": String(localized: "End-to-end encryption is on (\(name) turned it on).")
        default: String(localized: "End-to-end encryption is on.")
        }
        let left = conversation.plainLeft
        let progress = left > 0 ? String(localized: "Encrypting earlier messages (\(left) left)…") : left < 0 ? String(localized: "Encrypting earlier messages…") : ""
        let verified = conversation.check == .verified ? String(localized: "You verified \(name).") : ""
        return [state, String(localized: "New messages can only be read by you and \(name)."), verified, progress].filter { !$0.isEmpty }.joined(separator: " ")
    }
}
