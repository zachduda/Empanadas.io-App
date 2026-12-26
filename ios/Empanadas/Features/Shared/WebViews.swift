import SwiftUI
import WebKit

/// The web view belongs to the WebPage, so it survives SwiftUI rebuilding the view around it.
struct WebViewContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct PageBackdrop: View {
    let page: WebPage?

    var body: some View {
        Color(uiColor: page?.pageColor ?? .systemBackground)
            .ignoresSafeArea()
            .animation(.easeOut(duration: 0.2), value: page?.pageColor)
    }
}

extension View {
    func pageBars(_ page: WebPage) -> some View {
        modifier(PageBars(page: page))
    }
}

private struct PageBars: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let page: WebPage

    func body(content: Content) -> some View {
        let scheme = page.pageScheme == colorScheme ? nil : page.pageScheme
        return content
            .toolbarBackground(Color(uiColor: page.pageColor ?? .systemBackground), for: .navigationBar)
            .toolbarBackground(scheme == nil ? Visibility.automatic : .visible, for: .navigationBar, .tabBar)
            .toolbarColorScheme(scheme, for: .navigationBar, .tabBar)
    }
}

struct WebScreen: View {
    @Environment(AppModel.self) private var model
    let page: WebPage
    var title: String?

    var body: some View {
        ZStack {
            PageBackdrop(page: page)
            WebViewContainer(webView: page.webView)
            if let failure {
                failure
            } else if !page.hasContent {
                ProgressView()
                    .controlSize(.large)
            }
        }
        .onChange(of: model.isOnline) { _, online in
            if online && (page.loadError != nil || !page.hasLoaded) { page.reload() }
        }
        .onChange(of: model.connectionChanges) { _, _ in
            if let error = page.loadError, WebPage.isConnectionError(error) { page.reload() }
        }
        // A popup is "Sign In" whichever provider page it is on.
        .navigationTitle((page.isPopup || page.isOnFirstPage ? title : nil) ?? Self.displayTitle(page.title))
        .navigationBarTitleDisplayMode(.inline)
        .pageBars(page)
    }

    /// Without a connection that is said at once rather than under a spinner until WebKit gives up.
    private var failure: ConnectionErrorView? {
        let error = page.loadError
        if let server = error as? WebPage.ServerError {
            return ConnectionErrorView(
                title: String(localized: "Server Error"),
                message: String(localized: "There was an issue connecting to the server. Try again? (\(String(server.status)))"),
                systemImage: "exclamationmark.icloud",
                offersStatus: true
            ) { page.reload() }
        }
        if error is WebPage.ProcessCrashed {
            return ConnectionErrorView(
                title: String(localized: "This Page Stopped"),
                message: String(localized: "Connection might be unstable. Try again?"),
                systemImage: "exclamationmark.triangle"
            ) { page.reload() }
        }
        if !model.isOnline && (error != nil || !page.hasLoaded) {
            return ConnectionErrorView(
                title: String(localized: "You're Offline"),
                message: String(localized: "Waiting for connection…"),
                systemImage: "wifi.slash"
            ) { page.reload() }
        }
        guard let error else { return nil }
        if WebPage.isConnectionError(error) {
            return ConnectionErrorView(offersStatus: true) { page.reload() }
        }
        // Its code, so a report says what.
        return ConnectionErrorView(
            title: String(localized: "Couldn't Load This Page"),
            message: String(localized: "Something went wrong (\(String((error as NSError).code))). Try again."),
            systemImage: "exclamationmark.triangle"
        ) { page.reload() }
    }

    static func displayTitle(_ title: String) -> String {
        let parts = title.components(separatedBy: " | ")
        return parts.count > 1 ? parts.dropFirst().joined(separator: " | ") : title
    }
}

struct WebLink: Identifiable, Hashable {
    let url: URL
    var title: String?

    var id: URL { url }

    static let profilePicture = WebLink(url: SiteURLs.profilePicture, title: String(localized: "Profile Picture"))
    static let verifyEmail = WebLink(url: SiteURLs.verifyEmail, title: String(localized: "Verify Email"))
}

/// Created only once the screen is shown: a NavigationLink builds its destination early, and nobody wants a web view loading for every row in a list.
struct WebDestination: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let url: URL
    var title: String?
    var interceptsRoutes = false

    @State private var page: WebPage?

    var body: some View {
        Group {
            if let page {
                WebScreen(page: page, title: title)
            } else {
                PageBackdrop(page: nil)
            }
        }
        .onAppear {
            guard page == nil else { return }
            let page = model.makePage(url, interceptsRoutes: interceptsRoutes,
                                      closesOnNativeLinks: url == SiteURLs.profilePicture)
            page.close = { [dismiss] in dismiss() }
            self.page = page
        }
        .onDisappear {
            if url == SiteURLs.profilePicture { model.pictureMayHaveChanged() }
            if url == SiteURLs.verifyEmail || url == SiteURLs.account { model.accountMayHaveChanged() }
        }
    }
}

struct ConnectionErrorView: View {
    var title = String(localized: "Can't Reach Empanadas.io")
    var message = String(localized: "Check your connection and try again.")
    var systemImage = "wifi.exclamationmark"
    /// Opaque, to cover the page that failed. The grouped background on a native form (Send Feedback), so it matches.
    var background = Color(uiColor: .systemBackground)
    /// A way to see whether it is the site rather than the connection.
    var offersStatus = false
    let retry: () -> Void

    @State private var showingStatus = false

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        } actions: {
            Button("Try Again", action: retry)
                .buttonStyle(.borderedProminent)
            if offersStatus {
                Button("Check Server Status") { showingStatus = true }
                    .font(.subheadline)
            }
        }
        .background(background)
        .closesOnNavigation($showingStatus)
        .sheet(isPresented: $showingStatus) { StatusPageView() }
    }
}

@MainActor
enum ShareSheet {
    static func present(_ items: [Any]) {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        guard let presenter = Dialogs.frontmost() else { return }
        if let popover = controller.popoverPresentationController {
            let bounds = presenter.view.bounds
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: bounds.midX, y: bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        presenter.present(controller, animated: true)
    }
}

struct WebSheetView: View {
    @Environment(\.dismiss) private var dismiss
    let link: WebLink

    var body: some View {
        NavigationStack {
            switch NativeRoute.of(link.url) {
            case .feedback(let reason)?:
                FeedbackView(reason: reason, inSheet: true)
            default:
                WebDestination(url: link.url, title: link.title, interceptsRoutes: true)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { dismiss() }
                        }
                    }
            }
        }
    }
}
