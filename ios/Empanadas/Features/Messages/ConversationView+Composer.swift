import SwiftUI
import UIKit

extension ConversationView {
    @ViewBuilder
    var placeholder: some View {
        if !conversation.loaded {
            if let error = conversation.error {
                ContentUnavailableView {
                    Label(model.isOnline ? String(localized: "Couldn't Load This Conversation") : String(localized: "You're Offline"),
                          systemImage: model.isOnline ? "exclamationmark.triangle" : "wifi.slash")
                } description: {
                    Text(model.isOnline ? error.localizedDescription : String(localized: "Messages show up here once you're back online."))
                } actions: {
                    if model.isOnline {
                        Button("Try Again") { Task { await conversation.load(app: model) } }
                            .buttonStyle(.readableProminent)
                    }
                }
            } else {
                ProgressView()
                    .controlSize(.large)
            }
        } else if conversation.messages.isEmpty && conversation.pending.isEmpty {
            ContentUnavailableView {
                Label(conversation.canMessage ? String(localized: "Say Hi to \(name)") : String(localized: "Don't Be Shy!"), systemImage: "hand.wave")
            }
        }
    }

    @ViewBuilder
    var footer: some View {
        @Bindable var conversation = conversation
        if conversation.loaded && !conversation.canMessage {
            VStack(spacing: 10) {
                Text(group == nil ? MessageRefusal.text(conversation.reason, name: conversation.with?.username ?? "", maxLength: conversation.maxLength)
                     : MessageRefusal.groupText(conversation.reason))
                    .font(.footnote)
                    .foregroundStyle(Palette.secondaryText)
                    .multilineTextAlignment(.center)
                wayBack
            }
            .frame(maxWidth: .infinity)
            .padding()
            .background(.bar)
        } else if conversation.loaded {
            VStack(alignment: .trailing, spacing: 8) {
                if let replying = conversation.replying {
                    composerBar(cancelLabel: String(localized: "Cancel Reply"), cancel: { conversation.stopReplying() }) {
                        Image(systemName: "arrowshape.turn.up.left")
                            .foregroundStyle(Palette.secondaryText)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(replying.fromMe ? String(localized: "Replying to yourself") : String(localized: "Replying to \(conversation.writer(of: replying))"))
                                .fontWeight(.semibold)
                            Text(verbatim: replying.shownText.split(whereSeparator: \.isNewline).joined(separator: " "))
                                .foregroundStyle(Palette.secondaryText)
                        }
                        .lineLimit(1)
                    }
                }
                if conversation.editing != nil {
                    composerBar(cancelLabel: String(localized: "Cancel Edit"), cancel: { conversation.stopEditing() }) {
                        Label("Editing Message", systemImage: "pencil")
                            .fontWeight(.semibold)
                            .foregroundStyle(Palette.warningText)
                    }
                }
                if conversation.isSendingPhotos { photoStrip }
                HStack(alignment: .bottom, spacing: 10) {
                    if conversation.takesPhotos { photoButton }
                    TextField(prompt, text: $conversation.draft, axis: .vertical)
                        .lineLimit(1...6)
                        .focused($typing)
                        .id(conversation.composerEpoch)
                        .onKeyPress(.return, phases: .down) { press in
                            guard !press.modifiers.contains(.shift), !press.modifiers.contains(.option) else { return .ignored }
                            if conversation.canSend && (model.isOnline || conversation.editing == nil) {
                                conversation.send(app: model)
                            }
                            return .handled
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .background(Color(uiColor: .secondarySystemBackground),
                                    in: RoundedRectangle(cornerRadius: 23, style: .continuous))
                    Button {
                        conversation.send(app: model)
                    } label: {
                        Image(systemName: conversation.editing == nil ? "arrow.up.circle.fill" : "checkmark.circle.fill")
                            .font(.largeTitle)
                            .symbolRenderingMode(.hierarchical)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    }
                    .disabled(!conversation.canSend || (!model.isOnline && conversation.editing != nil))
                    .accessibilityLabel(conversation.editing == nil ? String(localized: "Send") : String(localized: "Save Edit"))
                }
                if let left = conversation.charactersLeft {
                    Text("\(left)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(left < 0 ? Palette.dangerText : Palette.secondaryText)
                        .padding(.trailing, 58)
                        .accessibilityLabel(left < 0 ? String(localized: "\(-left) characters over") : String(localized: "\(left) characters left"))
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 14)
            .readableWidth(ReadableWidth.narrow)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
    }

    /// Their name is cut short at the accessibility sizes.
    private var prompt: String {
        if conversation.isSendingPhotos { return String(localized: "Add a Caption") }
        return textSize.isAccessibilitySize ? String(localized: "Message") : String(localized: "Message \(name)")
    }

    /// Out of a closed conversation, where the viewer can do something about it. Not on the kept copy, which may be wrong by now.
    @ViewBuilder
    private var wayBack: some View {
        if conversation.isFresh {
            Group {
                if let group {
                    if group.isMember, conversation.reason == "alone" { Button("Add People") { groupSheet = .add } }
                } else if conversation.blocked {
                    Button("Unblock \(name)") { Task { await conversation.setBlocked(false, app: model) } }
                } else if conversation.reason == "not_friends" {
                    switch conversation.with?.relation {
                    case .outgoing:
                        Label("Friend Request Sent", systemImage: "paperplane.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Palette.secondaryText)
                    case .incoming:
                        Button("Accept Friend Request") { Task { await conversation.befriend(app: model) } }
                    default:
                        Button("Add Friend") { Task { await conversation.befriend(app: model) } }
                    }
                }
            }
            .buttonStyle(.readableBordered)
            .disabled(conversation.working || !model.isOnline)
        }
    }

    /// What the next send does (a reply, an edit), with a button to call it off.
    func composerBar<Content: View>(cancelLabel: String, cancel: @escaping () -> Void,
                                            @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            content()
            Spacer(minLength: 12)
            Button(action: cancel) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Palette.secondaryText)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(cancelLabel)
        }
        .font(.caption)
        .padding(.leading, 12)
        .padding(.trailing, 2)
        .padding(.vertical, 2)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
