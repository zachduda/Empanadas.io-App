import SwiftUI
import XCTest
@testable import Empanadas

/// Draws the native screens, with a made-up account, at the sizes the app runs at: an iPhone's own screen, upright and (in dark mode) on its side; an iPad both ways round, in Split View, and a wide Mac window; and both devices again with large text. The iPhone's "whole" ones are as tall as what the screen scrolls through, at the default text size, the largest ordinary one (in dark mode) and the largest there is. Nothing is compared: the pictures are for looking at, and the iOS workflow uploads them as the "screenshots" artifact. Only runs when SCREENSHOTS_DIR names a folder (from xcodebuild, TEST_RUNNER_SCREENSHOTS_DIR=...). It signs the simulator's copy in as the made-up account and leaves it signed out, so it is skipped in a plain Cmd-U.
@MainActor
final class ScreenshotTests: XCTestCase {
    private struct Size {
        let name: String
        let size: CGSize
        let horizontal: UIUserInterfaceSizeClass
        var vertical: UIUserInterfaceSizeClass = .regular
        var textSize: UIContentSizeCategory = .large
        /// `more` too.
        var everyScreen = false
        var whole = false
        var dark = false
        /// The launch has no text that grows, and nothing to scroll to.
        var launches: Bool { textSize == .large && !whole }
    }

    private struct Screen {
        let name: String
        var signedIn = true
        var tab: AppTab = .home
        var route: (any Hashable)?
        /// Instead of the tabs.
        var view: (@MainActor () -> AnyView)?
        /// Instead of a screen.
        var launchAt: TimeInterval?
    }

    private static let screens = [
        Screen(name: "home"),
        Screen(name: "games", tab: .games),
        Screen(name: "messages", tab: .messages),
        Screen(name: "leaderboard", tab: .leaderboard),
        Screen(name: "settings", route: SettingsRoute.main),
        Screen(name: "profile", route: ProfileRoute.player(id: nil, name: nil)),
        Screen(name: "updates", route: UpdatesRoute.all),
        Screen(name: "save-points", route: GameDataRoute.savePoints),
        Screen(name: "welcome", signedIn: false),
        Screen(name: "launch-rising", launchAt: 0.2),
        Screen(name: "launch", launchAt: 0.95),
    ]

    private static let more = [
        Screen(name: "conversation", tab: .messages,
               route: MessagesRoute.conversation(id: DemoData.palID, name: "pal")),
        Screen(name: "conversation-closed", tab: .messages,
               route: MessagesRoute.conversation(id: DemoData.strangerID, name: "jellybean")),
        Screen(name: "group", tab: .messages, route: MessagesRoute.conversation(id: DemoData.groupID, name: nil)),
        Screen(name: "group-info", view: { AnyView(GroupInfoDemo()) }),
        Screen(name: "new-group", view: { AnyView(NavigationStack { NewGroupView { _ in } }) }),
        Screen(name: "photos", view: { AnyView(photos) }),
        Screen(name: "photo", view: { AnyView(photo) }),
        Screen(name: "photo-veiled", view: { AnyView(veil) }),
        Screen(name: "find-friends", route: ProfileRoute.findFriends),
        Screen(name: "find-friends-search", view: { AnyView(NavigationStack { FindFriendsView(searching: "pal") }) }),
        Screen(name: "player", route: ProfileRoute.player(id: DemoData.palID, name: "pal")),
        Screen(name: "status", view: { AnyView(BioEditor(profile: ProfileModel(id: nil), current: "Spinning since day one.")) }),
        Screen(name: "restore", view: { AnyView(restoreSheet) }),
        Screen(name: "backup", view: { AnyView(backupSettings) }),
        Screen(name: "notices", view: { AnyView(notices) }),
        Screen(name: "sessions", view: { AnyView(NavigationStack { SessionsView() }) }),
        Screen(name: "feedback", view: { AnyView(NavigationStack { FeedbackView() }) }),
        Screen(name: "advanced", view: { AnyView(NavigationStack { AdvancedSettingsView() }) }),
        Screen(name: "new-message", view: { AnyView(NewMessageSheet { _ in }) }),
        Screen(name: "about-messages", view: { AnyView(AboutMessagesView {}) }),
        Screen(name: "widgets", view: { AnyView(widgets) }),
        Screen(name: "gift", view: { AnyView(gift(.offered)) }),
        Screen(name: "gift-claimed", view: { AnyView(gift(.claimed)) }),
    ]

    private static func gift(_ phase: JeffGifts.Phase) -> some View {
        let gift = JeffGift(id: 1, message: "Thanks for playing! Have a snack on me.",
                            items: [.init(kind: "peppers", amount: 500), .init(kind: "spins", amount: 2500, isForSpin: true),
                                    .init(kind: "auto_spinners", amount: 3, isForSpin: true)])
        return MainTabView().overlay { JeffGiftView(gift: gift, phase: phase, claim: {}, close: {}) }
    }

    /// The Friends and Leaderboard widgets on an iPhone SE's Home Screen and a larger phone's, but for what the Home Screen does to them.
    private static var widgets: some View {
        let now = Date()
        let dashboard = DemoData.answer(for: SiteURLs.appDashboard).flatMap { try? JSONDecoder().decode(Dashboard.self, from: $0) }
        let board = DemoData.answer(for: SiteURLs.appLeaderboard).flatMap { try? JSONDecoder().decode(Leaderboard.self, from: $0) }
        let friends = dashboard.map { HomeScreenWidget.friends($0.friends, asOf: now) }
        let boards = board.map { HomeScreenWidget.boards($0, dashboard: dashboard, asOf: now) }
        let games = WidgetBoard.all(HomeScreenWidget.snapshot(dashboard: dashboard, lastPlayed: [:]).games)
        let pictures = [DemoData.picture].compactMap(SiteURLs.resolve).reduce(into: [URL: UIImage]()) { $0[$1] = UIImage(data: DemoData.plate) }

        func widget(_ size: CGSize, _ tint: UInt32, _ content: some View) -> some View {
            content
                .padding(16)
                .frame(width: size.width, height: size.height)
                .background { GameBackground(tint: tint) }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        func people(_ size: CGSize, _ snapshot: FriendsSnapshot?, signedIn: Bool = true, at date: Date) -> some View {
            widget(size, FriendsWidgetView.tint, FriendsWidgetView(snapshot: snapshot, signedIn: signedIn, pictures: pictures, now: date, large: size.height > 200))
        }
        func ranks(_ size: CGSize, _ game: WidgetBoard, friends: Bool = false, signedIn: Bool = true) -> some View {
            widget(size, game.tint, LeaderboardWidgetView(board: game, friends: friends, snapshot: boards, signedIn: signedIn, pictures: pictures, now: now, large: size.height > 200))
        }
        let (medium, large) = (CGSize(width: 321, height: 148), CGSize(width: 321, height: 324))
        let (wide, tall) = (CGSize(width: 364, height: 170), CGSize(width: 364, height: 382))
        return ScrollView {
            VStack(spacing: 14) {
                people(medium, friends, at: now)
                people(wide, friends, at: now.addingTimeInterval(3000))
                people(large, friends, at: now)
                people(medium, nil, signedIn: false, at: now)
                ForEach(games.prefix(4), id: \.id) { ranks($0.id == "spin" ? wide : medium, $0, friends: $0.id == "tower_daily") }
                ranks(large, games[0])
                ranks(tall, games[1], friends: true)
                ranks(medium, games[0], signedIn: false)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    /// Two picked, and one still being made ready.
    private static var photos: some View {
        let draft = PhotoDraft.of(DemoData.palID), plate = DemoData.plate
        draft.add([{ plate }, { plate }, { try await Task.sleep(for: .seconds(60)); return nil }], maxBytes: nil, webp: true) { _ in }
        draft.advance(draft.items[2].id, to: 0.62)
        return NavigationStack { ConversationView(id: DemoData.palID, name: "pal") }
    }

    private static var veil: some View {
        let still = UIImage(data: DemoData.plate) ?? UIImage()
        return VStack(spacing: 20) {
            ForEach([CGSize(width: 260, height: 195), CGSize(width: 200, height: 170)], id: \.width) { size in
                PhotoVeil(photo: OpenedPhoto(still: still), size: size) { _ in }
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }

    private static var photo: some View {
        var message = DirectMessage(id: DemoData.photoID, fromMe: false, text: MessageText.photoWords("lunch is served"), sent: Date(timeIntervalSince1970: 1_764_147_600))
        message.photo = DemoData.photo?.opens
        return PhotoViewer(message: message, sender: "pal")
    }

    private static var notices: some View {
        let link = AppAlert.Link(url: SiteURLs.page("/v2/updates"), label: "Read More")
        return ScrollView {
            VStack(spacing: 16) {
                OfflineNotice(isOnline: false, updatedAt: Date().addingTimeInterval(-600), refreshFailed: false)
                OfflineNotice(isOnline: true, updatedAt: Date(), refreshFailed: true, retry: {})
                OfflineNotice(isOnline: true, updatedAt: nil, refreshFailed: false, connecting: true)
                LowPowerNotice(dismiss: {})
                AlertBanner(alert: AppAlert(id: 1, title: "Scheduled Maintenance", message: "The site is down for an hour tonight.",
                                            style: .warning, link: link), open: { _ in }, dismiss: {})
                AlertBanner(alert: AppAlert(id: 2, message: "Accounts are unavailable right now.", style: .critical, dismissible: false))
            }
            .padding()
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private static var backupSettings: some View {
        let view = MessageHistoryView()
        let day: TimeInterval = 86_400
        view.history.state = AccountAPI.RecoveryState(
            available: true, set: true, attemptsLeft: 10, cloud: true,
            passkeys: [AccountAPI.BackupPasskey(credential: "a", name: "iCloud Keychain", created: Date().addingTimeInterval(-40 * day))],
            accountPasskeys: ["a", "b"])
        view.history.devices = [
            AccountAPI.MessageDevice(device: "a", label: "iPhone", seen: Date(), current: true),
            AccountAPI.MessageDevice(device: "b", label: "Chrome on Windows", seen: Date().addingTimeInterval(-3 * day), current: false),
        ]
        view.history.storage = MessageStorage(used: 132_000_000, limit: 500_000_000, photos: 84, clearing: 12_000_000)
        view.history.photoDays = 90
        return NavigationStack { Form { view.advanced }.navigationTitle("Advanced").navigationBarTitleDisplayMode(.inline) }
    }

    @ViewBuilder private static var restoreSheet: some View {
        if let answer = DemoData.answer(for: SiteURLs.page("/v2/gamehistory.php")),
           let page = try? JSONDecoder().decode(SavePointsPage.self, from: answer), let point = page.points.first {
            RestoreSheet(point: point, now: page.current, saves: SavePointsModel())
        }
    }

    private var directory: URL!
    private var wasSignedIn = false
    private var lastSeenUpdate: String?
    private var playHistory: [Game: Date] = [:]

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["SCREENSHOTS_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SCREENSHOTS_DIR (TEST_RUNNER_SCREENSHOTS_DIR for xcodebuild) to draw the screenshots.")
        }
        directory = URL(filePath: path, directoryHint: .isDirectory)
        wasSignedIn = UserDefaults.standard.bool(forKey: Preferences.signedInKey)
        lastSeenUpdate = UserDefaults.standard.string(forKey: Preferences.updatesSeenKey)
        playHistory = PlayHistory.load()
    }

    override func tearDown() async throws {
        guard directory != nil else { return }
        OfflineStore.clear()
        MessageStore.forget()
        MessageKeychain.inMemory = nil
        OfflineGamesRecord.forget()
        UserDefaults.standard.set(wasSignedIn, forKey: Preferences.signedInKey)
        UserDefaults.standard.set(lastSeenUpdate, forKey: Preferences.updatesSeenKey)
        PlayHistory.save(playHistory)
    }

    func testDrawsTheScreensAtEachSize() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let bounds = scene.screen.bounds.size
        let portrait = CGSize(width: min(bounds.width, bounds.height), height: max(bounds.width, bounds.height))
        let landscape = CGSize(width: portrait.height, height: portrait.width)

        let device: String
        let sizes: [Size]
        if UIDevice.current.userInterfaceIdiom == .pad {
            device = "ipad"
            sizes = [
                Size(name: "portrait", size: portrait, horizontal: .regular),
                Size(name: "landscape", size: landscape, horizontal: .regular),
                Size(name: "split-view", size: CGSize(width: ((landscape.width - 10) / 2).rounded(), height: landscape.height),
                     horizontal: .compact),
                Size(name: "mac-window", size: CGSize(width: 1600, height: 1000), horizontal: .regular),
                Size(name: "large-text", size: portrait, horizontal: .regular, textSize: .accessibilityLarge, everyScreen: true),
            ]
        } else {
            device = "iphone"
            sizes = [
                Size(name: "portrait", size: portrait, horizontal: .compact),
                Size(name: "landscape-dark", size: landscape, horizontal: .compact, vertical: .compact, everyScreen: true, dark: true),
                Size(name: "whole", size: portrait, horizontal: .compact, everyScreen: true, whole: true),
                Size(name: "whole-larger-text-dark", size: portrait, horizontal: .compact, textSize: .extraExtraExtraLarge,
                     everyScreen: true, whole: true, dark: true),
                Size(name: "whole-largest-text", size: portrait, horizontal: .compact,
                     textSize: .accessibilityExtraExtraExtraLarge, everyScreen: true, whole: true),
            ]
        }

        let folder = directory.appending(path: device, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        for size in sizes {
            // An iPad's window is drawn at either size; a phone has to turn for its safe area.
            if device == "iphone" { try await turn(scene, to: size.vertical == .compact ? .landscapeRight : .portrait) }
            for screen in Self.screens.filter({ size.launches || $0.launchAt == nil }) + (size.everyScreen ? Self.more : []) {
                let image = try await draw(screen, size: size, in: scene)
                let name = "\(screen.name)-\(size.name)"
                let png = try XCTUnwrap(image.pngData())
                try png.write(to: folder.appending(path: name + ".png"))
                let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
                attachment.name = "\(device)-\(name)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    private func turn(_ scene: UIWindowScene, to orientation: UIInterfaceOrientationMask) async throws {
        let landscape = orientation != .portrait
        guard scene.interfaceOrientation.isLandscape != landscape else { return }
        // A busy runner can take a while, or miss the first request.
        for attempt in 0..<40 where scene.interfaceOrientation.isLandscape != landscape {
            if attempt % 10 == 0 { scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientation)) }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertEqual(scene.interfaceOrientation.isLandscape, landscape, "the simulator didn't turn")
        // The safe area settles.
        try await Task.sleep(for: .seconds(1))
    }

    /// Each way in, a few times over: where it lands has depended on what was laid out first.
    func testAConversationOnItsSideOpensAtTheNewest() async throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("An iPad keeps its tab bar.") }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await turn(scene, to: .landscapeRight)
        let bounds = scene.screen.bounds.size
        let size = CGSize(width: max(bounds.width, bounds.height), height: min(bounds.width, bounds.height))
        UserDefaults.standard.set(true, forKey: Preferences.signedInKey)
        for round in 1...3 {
            for (kept, tapped) in [(false, false), (false, true), (true, false), (true, true)] {
                // Kept: as the last one left it.
                if !kept { DemoData.seed() }
                let model = AppModel(account: AccountAPI(protocolClasses: [DemoSite.self]))
                model.selectedTab = .messages
                let route = MessagesRoute.conversation(id: DemoData.palID, name: "pal")
                if !tapped { model.messagesPath.append(route) }
                let host = UIHostingController(rootView: MainTabView().environment(model).environment(\.scenePhase, .active))
                host.traitOverrides.horizontalSizeClass = .compact
                host.traitOverrides.verticalSizeClass = .compact
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(origin: .zero, size: size)
                window.rootViewController = host
                window.isHidden = false
                defer {
                    window.isHidden = true
                    window.rootViewController = nil
                }
                if tapped {
                    try await Task.sleep(for: .seconds(1))
                    model.messagesPath.append(route)
                }
                // The first one can take a busy runner a while.
                for _ in 0..<40 where (Self.messageList(in: window)?.contentSize.height ?? 0) < size.height { try await Task.sleep(for: .milliseconds(250)) }
                try await Task.sleep(for: .seconds(2))
                window.layoutIfNeeded()
                let way = "round \(round), \(kept ? "kept" : "not kept"), \(tapped ? "tapped" : "already open")"
                let list = try XCTUnwrap(Self.messageList(in: window), way)
                let end = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
                XCTAssertGreaterThan(end, 0, way)
                XCTAssertEqual(list.contentOffset.y, end, accuracy: 12, way)
            }
        }
        try await turn(scene, to: .portrait)
    }

    private static func messageList(in view: UIView) -> UIScrollView? {
        func all(_ view: UIView) -> [UIScrollView] {
            guard !view.isHidden else { return [] }
            return view.subviews.flatMap { all($0) } + [view as? UIScrollView].compactMap { $0 }
        }
        return all(view).filter { !($0 is UICollectionView) && !($0 is UITextView) }.max { $0.contentSize.height < $1.contentSize.height }
    }

    private func draw(_ screen: Screen, size: Size, in scene: UIWindowScene) async throws -> UIImage {
        DemoData.seed()
        UserDefaults.standard.set(screen.signedIn, forKey: Preferences.signedInKey)
        let model = AppModel(account: AccountAPI(protocolClasses: [DemoSite.self]))
        model.selectedTab = screen.tab
        if let route = screen.route {
            if screen.tab == .messages { model.messagesPath.append(route) } else { model.homePath.append(route) }
        }

        let root: AnyView
        if let launchAt = screen.launchAt {
            root = AnyView(LaunchScene(elapsed: launchAt))
        } else if let view = screen.view {
            root = view()
        } else if screen.signedIn {
            root = AnyView(MainTabView())
        } else {
            root = AnyView(WelcomeView())
        }
        // Outside a scene it is .background, where the messages wait. The value style is MainTabView's.
        let host = UIHostingController(rootView: root.environment(model).environment(\.scenePhase, .active)
            .labeledContentStyle(ReadableValues()))
        host.traitOverrides.horizontalSizeClass = size.horizontal
        host.traitOverrides.verticalSizeClass = size.vertical
        host.traitOverrides.preferredContentSizeCategory = size.textSize
        host.overrideUserInterfaceStyle = screen.signedIn && screen.launchAt == nil && !size.dark ? .light : .dark

        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size.size)
        window.rootViewController = host
        // As RootView does the app's own.
        window.tintColor = UIColor(Palette.accent)
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        // The answers from DemoSite, the pictures, the charts' animation.
        try await Task.sleep(for: .seconds(2))
        window.layoutIfNeeded()
        if size.whole { try await grow(window) }

        let screenBounds = scene.screen.bounds
        let format = UIGraphicsImageRendererFormat.preferred()
        format.preferredRange = .standard
        // The tall ones take minutes to encode at 3x.
        if size.whole { format.scale = 2 }
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
        return renderer.image { context in
            // Where the window fits on the simulator's screen. Wider than that (landscape on a portrait simulator, the Mac window), drawHierarchy leaves out what is off screen, so the layers are drawn instead: right for layout, though blurs come out flat.
            if screenBounds.contains(window.frame) {
                _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            } else {
                window.layer.render(in: context.cgContext)
            }
        }
    }

    /// Until nothing is left to scroll to, and what moved meanwhile is at rest. A few times over, since a list only knows its height once its rows are laid out.
    private func grow(_ window: UIWindow) async throws {
        var resting = false
        for _ in 0..<8 {
            guard let scroll = Self.scrollViews(in: window).max(by: { $0.contentSize.height < $1.contentSize.height }) else { return }
            let insets = scroll.adjustedContentInset
            let hidden = (scroll.contentSize.height + insets.top + insets.bottom - scroll.bounds.height).rounded(.up)
            if hidden > 0 {
                window.frame.size.height += hidden
                window.layoutIfNeeded()
            } else if resting {
                return
            }
            resting = hidden <= 0
            try await Task.sleep(for: .milliseconds(resting ? 600 : 300))
        }
    }

    private static func scrollViews(in view: UIView) -> [UIScrollView] {
        [view as? UIScrollView].compactMap { $0 } + view.subviews.flatMap { scrollViews(in: $0) }
    }
}

private struct GroupInfoDemo: View {
    @Environment(AppModel.self) private var model
    @State private var conversation = ConversationModel(playerID: DemoData.groupID, name: nil)

    var body: some View {
        GroupInfoView(conversation: conversation) {}
            .task { await conversation.load(app: model) }
    }
}
