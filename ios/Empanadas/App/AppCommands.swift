import SwiftUI

/// The keyboard shortcuts, listed when ⌘ is held on an iPad and in a Mac's menu bar.
@MainActor
struct AppCommands: Commands {
    let model: AppModel

    private var isOff: Bool { model.session != .signedIn || model.activeGame != nil }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Message") { ask(.compose) }
                .keyboardShortcut("n")
                .disabled(isOff || !model.isOnline)
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                guard !Dialogs.isPresenting else { return }
                model.navigate(to: .settings)
            }
            .keyboardShortcut(",")
            .disabled(isOff)
        }
        CommandMenu("Go") {
            tab(String(localized: "Home"), .home, "1")
            tab(String(localized: "Games"), .games, "2")
            tab(String(localized: "Messages"), .messages, "3")
            tab(String(localized: "Leaderboards"), .leaderboard, "4")
            Divider()
            Button("Search Messages") { ask(.search) }
                .keyboardShortcut("f")
                .disabled(isOff)
        }
    }

    private func tab(_ title: String, _ tab: AppTab, _ key: KeyEquivalent) -> some View {
        Button(title) {
            guard !Dialogs.isPresenting else { return }
            model.selectedTab = tab
        }
        .keyboardShortcut(key)
        .disabled(isOff)
    }

    private func ask(_ ask: MessagesAsk) {
        guard !Dialogs.isPresenting else { return }
        model.askMessages(ask)
    }
}
