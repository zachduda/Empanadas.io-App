import SwiftUI

/// Saved through account_change=bio.
struct BioEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let profile: ProfileModel

    @State private var text: String
    private let original: String
    @FocusState private var focused: Bool

    /// Counted as PHP's mb_strlen does: Unicode scalars, not Swift characters.
    static let limit = 200

    init(profile: ProfileModel, current: String?) {
        self.profile = profile
        _text = State(initialValue: current ?? "")
        original = AccountAPI.bioLine(current ?? "")
    }

    private var saving: Bool { profile.working == "bio" }
    private var length: Int { AccountAPI.bioLine(text).unicodeScalars.count }
    private var tooLong: Bool { length > Self.limit }
    private var canSave: Bool {
        !saving && !tooLong && model.isOnline && AccountAPI.bioLine(text) != original
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Type a cool status…", text: $text, axis: .vertical)
                        .lineLimit(3...6)
                        .focused($focused)
                        .submitLabel(.done)
                        // A field that wraps takes Return as a newline rather than a submit, so a Return at the end saves and other newlines become spaces.
                        .onChange(of: text) { old, new in
                            guard new.contains(where: \.isNewline) else { return }
                            if new == old + "\n" {
                                text = old
                                save()
                            } else {
                                text = new.split(whereSeparator: \.isNewline).joined(separator: " ")
                            }
                        }
                } footer: {
                    EndsRow {
                        Text("Shown on your profile, under your name.")
                            .foregroundStyle(Palette.secondaryText)
                    } trailing: {
                        Text("\(length)/\(Self.limit)")
                            .monospacedDigit()
                            .foregroundStyle(tooLong ? Palette.dangerText : Palette.secondaryText)
                            .accessibilityLabel(tooLong
                                ? String(localized: "\(length - Self.limit) characters over the \(Self.limit) limit")
                                : String(localized: "\(length) of \(Self.limit) characters"))
                    }
                }
            }
            .navigationTitle("Status")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Save", action: save)
                            .disabled(!canSave)
                    }
                }
            }
            .interactiveDismissDisabled(saving)
            .onChange(of: tooLong) { _, over in
                AccessibilityNotification.Announcement(
                    over ? String(localized: "Over the \(Self.limit) character limit") : String(localized: "Within the character limit")
                ).post()
            }
            .onAppear { focused = true }
            // The check is on the screen under this.
            .onChange(of: profile.needsCaptcha) { _, needed in if needed { dismiss() } }
            .alert("Couldn't Save", isPresented: Binding(
                get: { profile.actionError != nil },
                set: { if !$0 { profile.actionError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(profile.actionError ?? "")
            }
        }
    }

    private func save() {
        if !saving, AccountAPI.bioLine(text) == original {
            dismiss()
            return
        }
        guard canSave else { return }
        Task {
            if await profile.saveBio(text, app: model) {
                dismiss()
            }
        }
    }
}
