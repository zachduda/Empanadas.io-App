import SwiftUI
import UIKit

extension View {
    /// profileDestinations() adds it, so every stack that shows a profile can show a conversation too.
    func messagesDestinations() -> some View {
        navigationDestination(for: MessagesRoute.self) { route in
            MessagesGate {
                switch route {
                case .conversation(let id, let name): ConversationView(id: id, name: name)
                case .message(let id, let name, let messageID): ConversationView(id: id, name: name, focus: messageID)
                }
            }
            // A friend's link only opens screens the app draws, never a page in the signed-in web sheet.
            .postLinks(webSheet: false)
            // Another picked beside the inbox takes this one's place in the stack: it starts over.
            .id(route)
            .modifier(HidesFirstBack())
        }
    }
}

private struct OpenMessagesKey: EnvironmentKey {
    static let defaultValue: (@MainActor (MessagesRoute) -> Void)? = nil
}

extension EnvironmentValues {
    /// Set where the inbox has the conversation beside it (MessagesTab): opens it there rather than over the inbox.
    var openMessages: (@MainActor (MessagesRoute) -> Void)? {
        get { self[OpenMessagesKey.self] }
        set { self[OpenMessagesKey.self] = newValue }
    }
}

private struct HidesFirstBack: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.openMessages) private var openMessages

    func body(content: Content) -> some View {
        content.navigationBarBackButtonHidden(openMessages != nil && model.messagesPath.count <= 1)
    }
}

/// The inbox, with the conversation beside it where there is room: a full-width iPad window, or a Mac.
struct MessagesTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var height

    private var sideBySide: Bool { sizeClass == .regular && UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        MessagesGate(tab: .messages) {
            if sideBySide { split } else { stack }
        }
        .onChange(of: sideBySide, initial: true) { _, beside in model.messagesSideBySide = beside }
    }

    private var stack: some View {
        @Bindable var model = model
        return NavigationStack(path: $model.messagesPath) {
            destinations(MessagesView().glassNavigationBar())
        }
        // A phone on its side has little room for both it and the message box. Not from the conversation, whose height would change as it opens: it could end up away from the newest message.
        .toolbar(height == .compact && !model.messagesPath.isEmpty ? .hidden : .automatic, for: .tabBar)
    }

    private var split: some View {
        @Bindable var model = model
        return NavigationSplitView(columnVisibility: .constant(.all)) {
            MessagesView()
                .glassNavigationBar()
                .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 420)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            NavigationStack(path: $model.messagesPath) {
                destinations(noneOpen)
            }
            .keepsSidewaysDrags()
        }
        .navigationSplitViewStyle(.balanced)
        .environment(\.openMessages) { route in
            var path = NavigationPath()
            path.append(route)
            model.messagesPath = path
        }
    }

    private var noneOpen: some View {
        ContentUnavailableView("No Conversation Open", systemImage: "bubble.left.and.bubble.right",
                               description: Text("Pick one to read it here."))
    }

    private func destinations(_ root: some View) -> some View {
        root
            .navigationDestination(for: WebLink.self) { link in
                WebDestination(url: link.url, title: link.title, interceptsRoutes: true)
            }
            .profileDestinations()
    }
}
