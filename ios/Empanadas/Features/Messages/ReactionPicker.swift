import SwiftUI

/// Any emoji, on a site that takes them (Conversation.anyReaction): the usual ones to tap, or the emoji keyboard.
struct ReactionPicker: View {
    @Environment(\.dismiss) private var dismiss
    let mine: String?
    /// Empty takes theirs off, as tapping it anywhere else does.
    let pick: (String) -> Void

    static let common = [
        "👍", "👎", "❤️", "😂", "🤣", "😮", "😢", "😭", "🔥", "🎉", "👏", "🙏",
        "😍", "🥰", "😘", "😎", "🤔", "🙄", "😅", "😬", "😡", "🤯", "😱", "🥳",
        "😴", "🤝", "💪", "👀", "💀", "🤡", "💩", "👻", "💯", "✨", "⭐️", "💔",
        "🏆", "🥇", "🎮", "🚀", "🌶️", "🥟", "🧀", "🐀", "🐱", "🍕", "🍻", "☕️",
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    EmojiField { choose($0) }
                        .frame(height: 44)
                        .padding(.horizontal, 14)
                        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 48), spacing: 4)], spacing: 4) {
                        ForEach(Self.common, id: \.self) { emoji in
                            Button { choose(emoji == mine ? "" : emoji) } label: {
                                Text(verbatim: emoji)
                                    .font(.title)
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                    .background(emoji == mine ? Color.accentColor.opacity(0.18) : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(emoji == mine ? .isSelected : [])
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("React")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func choose(_ emoji: String) {
        pick(emoji)
        dismiss()
    }
}

/// SwiftUI has no way to ask for the emoji keyboard.
private struct EmojiField: UIViewRepresentable {
    let pick: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(pick: pick) }

    func makeUIView(context: Context) -> UITextField {
        let field = Field()
        field.placeholder = String(localized: "Type any emoji")
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.autocorrectionType = .no
        field.delegate = context.coordinator
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {}

    final class Coordinator: NSObject, UITextFieldDelegate {
        let pick: (String) -> Void

        init(pick: @escaping (String) -> Void) { self.pick = pick }

        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            if let emoji = MessageReactions.emoji(in: string) { pick(emoji) }
            return false
        }
    }

    private final class Field: UITextField {
        /// Without one the system goes back to the last keyboard used.
        override var textInputContextIdentifier: String? { "reaction" }
        override var textInputMode: UITextInputMode? {
            UITextInputMode.activeInputModes.first { $0.primaryLanguage == "emoji" } ?? super.textInputMode
        }
    }
}
