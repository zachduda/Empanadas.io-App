import CoreSpotlight
import SwiftUI
import UserNotifications

@main
struct EmpanadasApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = DemoLaunch.model()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onOpenURL { model.open($0) }
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                          let route = Spotlight.route(id) else { return }
                    model.navigateFromOutside(to: route)
                }
                .onAppear {
                    QuickActions.handler = { [model] type in model.performQuickAction(type) }
                    ShortcutRoutes.handler = { [model] route in model.navigateFromOutside(to: route) }
                }
        }
        .commands { AppCommands(model: model) }
    }
}

@MainActor
enum QuickActions {
    static let playPrefix = "io.empanadas.app.play."

    static var handler: (@MainActor (String) -> Void)? {
        didSet { flush() }
    }

    /// None while signed out. Set by the app rather than listed in Info.plist so the order can follow the play history (AppModel.updateHomeScreen).
    static func show(_ games: [Game], jumpBackIn: Game?) {
        UIApplication.shared.shortcutItems = games.map { game in
            UIApplicationShortcutItem(type: playPrefix + game.rawValue, localizedTitle: String(localized: "Play \(game.title)"),
                                      localizedSubtitle: game == jumpBackIn ? String(localized: "Jump Back In") : nil,
                                      icon: UIApplicationShortcutIcon(systemImageName: game.systemImage))
        }
    }

    private static var pending: String?

    static func perform(_ type: String) {
        pending = type
        flush()
    }

    private static func flush() {
        guard let type = pending, let handler else { return }
        pending = nil
        handler(type)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        NavigationTitles.usePoppins()
        // A launch from a notification's tap is told to the delegate straight after this.
        UNUserNotificationCenter.current().delegate = PushNotifications.shared
        PushNotifications.registerCategories()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushNotifications.shared.didRegister(deviceToken)
    }

    /// A deleted message's, to take off the lock screen, or a conversation read on another device, whose notifications come off this one.
    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        if let retraction = MessageRetraction(userInfo: userInfo) {
            await PushNotifications.shared.retract(retraction)
            return .newData
        }
        if let gone = MessagesGone(userInfo: userInfo) {
            await DeletedMessages.add(gone)
            return .newData
        }
        if let sync = MessageReadSync(userInfo: userInfo) {
            await PushNotifications.shared.readElsewhere(sync)
            return .newData
        }
        if let retraction = VersusRetraction(userInfo: userInfo) {
            await PushNotifications.shared.retract(retraction)
            return .newData
        }
        return .noData
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Asked again at the next launch or return to the front.
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // A cold launch from a quick action arrives here before SwiftUI has built anything; QuickActions holds it until the model is ready.
        if let item = options.shortcutItem {
            QuickActions.perform(item.type)
        }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        QuickActions.perform(shortcutItem.type)
        completionHandler(true)
    }
}
