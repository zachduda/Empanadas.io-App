import SwiftUI

enum SettingsRoute: Hashable {
    case main
}

extension View {
    /// Its Manage Game Data too, whichever tab it was opened from.
    func settingsDestinations() -> some View {
        navigationDestination(for: SettingsRoute.self) { _ in SettingsView() }
            .gameDataDestinations()
    }
}

/// Native replacement for the site's /v2/account page; what needs the web (passkeys, connected accounts, email and username changes) opens the site's page.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.hapticsKey) private var haptics = true

    @State private var confirmingSignOut = false
    @State private var confirmingAnalyticsOptOut = false
    @State private var deletingAccount = false
    @State private var clearingCache = false
    @State private var cacheCleared = false
    @State private var confirmingClearCache = false
    @State private var pulling = false

    /// So it is made once (see AppModel.settings).
    private var settings: SettingsModel { model.settings }

    var body: some View {
        @Bindable var settings = model.settings

        Form {
            if showsAlerts {
                Section {
                    AlertBanners(screen: .settings)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            if showsOfflineNotice {
                Section {
                    OfflineNotice(isOnline: model.isOnline, updatedAt: settings.updatedAt,
                                  refreshFailed: settings.loadError != nil, connecting: connecting) {
                        Task { await settings.load(app: model) }
                    }
                } footer: {
                    if !model.isOnline {
                        Text("Your settings can be changed again once you're back online.").foregroundStyle(Palette.secondaryText)
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            accountHeader

            if settings.snapshot != nil {
                Group {
                    appearanceSection
                    privacySection
                    emailSection
                }
                .disabled(!model.isOnline)
            } else if settings.isLoading {
                Section {
                    ProgressView().frame(maxWidth: .infinity)
                }
            } else if let error = settings.loadError {
                Section {
                    Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                    Button("Try Again") { Task { await settings.load(app: model) } }
                } footer: {
                    Text("Everything can still be changed under Account below.").foregroundStyle(Palette.secondaryText)
                }
            }

            accountSection
            notificationsSection
            appSection
            gameCenterSection
            aboutSection
            serverStatusSection

            Section {
                Button(role: .destructive) {
                    Haptics.play("warning")
                    confirmingSignOut = true
                } label: {
                    // Forgetting the key asks the site first, which can take a while on a poor connection: the dialog has gone by then, so the button says what is happening.
                    HStack {
                        Text(model.forgettingMessageKey ? String(localized: "Signing Out…") : String(localized: "Sign Out"))
                        if model.forgettingMessageKey {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(model.forgettingMessageKey)
                // On the button rather than the screen: on an iPad or Mac the question is a popover and points at whatever it is attached to.
                .confirmationDialog("Sign out of Empanadas.io?", isPresented: $confirmingSignOut,
                                    titleVisibility: .visible) {
                    Button("Sign Out", role: .destructive) { model.signOut() }
                    Button("Sign Out and Forget This \(AccountAPI.deviceLabel)", role: .destructive) {
                        model.signOutForgettingMessageKey()
                    }
                } message: {
                    Text("On an \(AccountAPI.deviceLabel) others use, Sign Out and Forget also stops it reading encrypted messages sent after you sign out.")
                }
            }

            Section {
                Button("Delete Account", role: .destructive) {
                    Haptics.play("warning")
                    deletingAccount = true
                }
            } footer: {
                Text("Deleting removes everything. It can't be undone.").foregroundStyle(Palette.secondaryText)
            }
        }
        .readableListWidth()
        .animation(.smooth, value: showsAlerts)
        .animation(.smooth, value: showsOfflineNotice)
        .navigationTitle("Settings")
        .glassNavigationBar()
        .task { await settings.load(app: model, maxAge: CacheAge.account) }
        // For its alerts, which come with the dashboard.
        .task { await model.dashboard.load(app: model, maxAge: CacheAge.dashboard) }
        .refreshable {
            pulling = true
            defer { pulling = false }
            Task { await model.serverStatus.refresh(force: true) }
            await settings.load(app: model)
            Haptics.play(settings.loadError == nil ? "light" : "error")
        }
        .onChange(of: model.isOnline) { _, online in
            if online { Task { await settings.load(app: model) } }
        }
        .navigationDestination(isPresented: $settings.needsCaptcha) {
            WebDestination(url: SiteURLs.page("/v2/captcha"), title: String(localized: "Quick Check"))
        }
        .alert("Couldn't Save", isPresented: Binding(
            get: { settings.saveError != nil && !deletingAccount },
            set: { if !$0 { settings.saveError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(settings.saveError ?? "")
        }
        .alert("Couldn't Forget This \(AccountAPI.deviceLabel)", isPresented: Binding(
            get: { model.signOutError != nil },
            set: { if !$0 { model.signOutError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.signOutError ?? "")
        }
        .closesOnNavigation($deletingAccount)
        .sheet(isPresented: $deletingAccount) {
            DeleteAccountView(settings: settings)
                .presentationDetents([.medium, .large])
        }
    }

    /// The dashboard's alerts for Settings, in a section of their own only when there are some.
    private var showsAlerts: Bool {
        !model.alerts.showing(on: .settings, from: model.dashboard.data?.alerts ?? []).isEmpty
    }

    private var connecting: Bool {
        settings.snapshot != nil && settings.isSlow && !pulling
    }

    private var showsOfflineNotice: Bool {
        guard settings.snapshot != nil else { return false }
        if !model.isOnline || connecting { return true }
        guard let error = settings.loadError else { return false }
        return error != .signedOut
    }

    // MARK: - Sections

    private var accountHeader: some View {
        Section {
            HStack(spacing: 14) {
                Avatar(url: settings.snapshot?.pictureURL, size: 56)

                VStack(alignment: .leading, spacing: 2) {
                    if let account = settings.snapshot?.account {
                        Text(account.username)
                            .font(.headline)
                        if !account.email.isEmpty {
                            AddressText(account.email)
                                .font(.subheadline)
                                .foregroundStyle(Palette.secondaryText)
                        }
                        if let pending = account.pendingEmail {
                            AddressText(String(localized: "Confirm \(pending) from your inbox"))
                                .font(.caption)
                                .foregroundStyle(Palette.warningText)
                        }
                    } else if settings.isLoading {
                        Text("Jeff").font(.headline)
                        Text("jeff@empanadas.io").font(.subheadline)
                    } else {
                        Text("Your Account")
                            .font(.headline)
                    }
                }
                .redacted(reason: settings.snapshot == nil && settings.isLoading ? .placeholder : [])
                .accessibilityHidden(settings.snapshot == nil && settings.isLoading)
            }
            .padding(.vertical, 4)

            NavigationLink("View Profile", value: ProfileRoute.player(id: nil, name: nil))
        }
    }

    private var appearanceSection: some View {
        Section {
            Picker("Theme", selection: setting(\.theme, "theme")) {
                Text("Match Device").tag(0)
                Text("Light").tag(1)
                Text("Dark").tag(2)
            }
            .menuUntilLargeText()
            .tint(Palette.secondaryText)
            .disabled(settings.isSaving("theme"))
        } header: {
            Text("Appearance").foregroundStyle(Palette.secondaryText)
        }
    }

    private var privacySection: some View {
        Section {
            Picker("Profile", selection: setting(\.publicaccount, "publicaccount")) {
                Text("Public").tag(1)
                Text("Friends Only").tag(0)
            }
            .menuUntilLargeText()
            .tint(Palette.secondaryText)
            .disabled(settings.isSaving("publicaccount"))
            if settings.snapshot?.hasBirthday == true {
                Toggle("Show Star Sign", isOn: toggle(\.starsign, "starsign"))
                    .disabled(settings.isSaving("starsign"))
            }
            Toggle("Allow Friend Requests", isOn: toggle(\.allownf, "allownf"))
                .disabled(settings.isSaving("allownf"))
            Toggle("Usage Analytics", isOn: Binding(
                get: { settings.value(\.analytics) == 1 },
                set: { on in
                    Haptics.play(on ? "selection" : "warning")
                    if on {
                        Task { await settings.set(\.analytics, field: "analytics", to: 1, app: model) }
                    } else {
                        confirmingAnalyticsOptOut = true
                    }
                }
            ))
            .disabled(settings.isSaving("analytics"))
            .confirmationDialog("Opt out of analytics?", isPresented: $confirmingAnalyticsOptOut, titleVisibility: .visible) {
                Button("Opt Out & Delete", role: .destructive) {
                    Task { await settings.set(\.analytics, field: "analytics", to: 0, app: model) }
                }
            } message: {
                Text("This deletes the analytics collected for your account. You can opt back in later.")
            }
        } header: {
            Text("Privacy").foregroundStyle(Palette.secondaryText)
        } footer: {
            Text("A friends-only profile hides your profile page and game stats from everyone except accepted friends.").foregroundStyle(Palette.secondaryText)
        }
    }

    private var emailSection: some View {
        Section {
            Toggle("New Sign-In Alerts", isOn: toggle(\.newsignins, "newsignins"))
                .disabled(settings.isSaving("newsignins"))
            Toggle("Game Recaps", isOn: toggle(\.recapemails, "recapemails"))
                .disabled(settings.isSaving("recapemails"))
            Toggle("News & Offers", isOn: toggle(\.promoemails, "promoemails"))
                .disabled(settings.isSaving("promoemails"))
            Toggle("Everything Else", isOn: toggle(\.otheremails, "otheremails"))
                .disabled(settings.isSaving("otheremails"))
        } header: {
            Text("Email").foregroundStyle(Palette.secondaryText)
        } footer: {
            Text("Account and security emails are always sent.").foregroundStyle(Palette.secondaryText)
        }
    }

    private var accountSection: some View {
        Section {
            NavigationLink {
                WebDestination(url: SiteURLs.account, title: String(localized: "Account"))
                    .onAppear { settings.invalidate() }
            } label: {
                Label("Email, Username & Sign-In", systemImage: "person.text.rectangle")
            }
            NavigationLink {
                WebDestination(url: SiteURLs.profilePicture, title: String(localized: "Profile Picture"))
            } label: {
                Label("Profile Picture", systemImage: "person.crop.circle")
            }
            NavigationLink {
                WebDestination(url: SiteURLs.twoFactor, title: String(localized: "Two-Factor Authentication"))
                    .onAppear { settings.invalidate() }
            } label: {
                LabeledContent {
                    if let account = settings.snapshot?.account {
                        Text(account.twoFactor ? String(localized: "On") : String(localized: "Off"))
                    }
                } label: {
                    Label("Two-Factor Authentication", systemImage: "lock.shield")
                }
            }
            NavigationLink {
                SessionsView()
            } label: {
                Label("Activity & Sessions", systemImage: "person.badge.clock")
            }
            NavigationLink(value: GameDataRoute.savePoints) {
                Label("Manage Game Data", systemImage: "clock.arrow.circlepath")
            }
        } header: {
            Text("Account").foregroundStyle(Palette.secondaryText)
        }
    }

    /// Asked once by the system; after that only the Settings app can change it.
    private var notificationsSection: some View {
        let push = PushNotifications.shared
        return Section {
            switch push.permission {
            case .notAsked:
                Button("Turn On Notifications") {
                    Task { await push.requestPermission() }
                }
            case .on:
                LabeledContent("Notifications", value: String(localized: "On"))
                pushSwitch("Messages", .messages)
                pushSwitch("Friend Requests", .friends)
                pushSwitch("Tower Versus Challenges", .challenges)
                pushSwitch("Friends Beating Your Best", .scores)
                pushSwitch("Daily Reward Reminder", .reminders)
                pushSwitch("Announcements", .broadcast)
                Button("Notification Settings") { push.openSystemSettings() }
            case .off:
                LabeledContent("Notifications", value: String(localized: "Off"))
                Button("Turn On in Settings") { push.openSystemSettings() }
            }
        } header: {
            Text("Notifications").foregroundStyle(Palette.secondaryText)
        } footer: {
            Text(String(localized: "Get notified when friends add you, challenge you or message you, plus the occasional update.")
                + (push.permission == .on ? " " + String(localized: "The daily reminder comes at 8 PM if you haven't claimed your peppers, and pauses after three days without a claim. You're told of a beaten best once a day per game at most.") : "")
                + (push.permission == .on && !push.isOn(.messages) ? " " + String(localized: "With Messages off, the app icon still counts them, and you're still told when a new device asks for them.") : ""))
                .foregroundStyle(Palette.secondaryText)
        }
    }

    private func pushSwitch(_ title: LocalizedStringKey, _ kind: PushKind) -> some View {
        let push = PushNotifications.shared
        return Toggle(title, isOn: Binding(get: { push.isOn(kind) }, set: { push.set(kind, on: $0) }))
    }

    private var appSection: some View {
        Section {
            Toggle("Haptics", isOn: $haptics)
                .onChange(of: haptics) { _, on in if on { Haptics.play("medium") } }
            Toggle("Low Power Mode", isOn: Binding(
                get: { model.lowPowerChosen || model.isSystemLowPowerMode },
                set: { model.lowPowerChosen = $0 }
            ))
            .disabled(model.isSystemLowPowerMode)
            Button(action: askToClearCache) {
                LabeledContent("Clear Cache") {
                    HStack(spacing: 6) {
                        if clearingCache {
                            ProgressView()
                        } else if cacheCleared {
                            Image(systemName: "checkmark")
                                .foregroundStyle(Palette.successText)
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: 0.15), value: cacheCleared)
                }
            }
            .foregroundStyle(.primary)
            .disabled(clearingCache)
            .confirmationDialog("Clear Cache?", isPresented: $confirmingClearCache, titleVisibility: .visible) {
                Button("Clear Cache", role: .destructive, action: clearCache)
            } message: {
                Text(model.isOnline
                     ? String(localized: "This removes the games saved for offline play. They won't be saved again until Low Data Mode is off.")
                     : String(localized: "This removes the games saved for offline play. You won't be able to play until you're back online."))
            }
        } header: {
            Text("App").foregroundStyle(Palette.secondaryText)
        } footer: {
            Text(appNote).foregroundStyle(Palette.secondaryText)
        }
    }

    private var appNote: String {
        let note = String(localized: "Haptics are vibrations as you play and tap. Low Power Mode turns down the games' effects to save battery.")
        guard model.isSystemLowPowerMode else { return note }
        return note + " " + String(localized: "Your \(AccountAPI.deviceLabel) is on Low Power Mode, so your games will show reduced effects by default.")
    }

    private func askToClearCache() {
        if model.offlineGames.isSaved, !model.isOnline || model.isLowDataMode {
            confirmingClearCache = true
        } else {
            clearCache()
        }
    }

    private func clearCache() {
        guard !clearingCache else { return }
        clearingCache = true
        Task {
            await WebEnvironment.clearCache()
            clearingCache = false
            cacheCleared = true
            model.cacheCleared()
            Haptics.play("success")
            try? await Task.sleep(for: .seconds(2))
            cacheCleared = false
        }
    }

    private var gameCenterSection: some View {
        let gameCenter = model.gameCenter
        return Section {
            if gameCenter.isSignedIn {
                Toggle("Sync to Game Center", isOn: Binding(
                    get: { gameCenter.postsScores },
                    set: { gameCenter.postsScores = $0 }
                ))
                if let name = gameCenter.playerName {
                    LabeledContent("Synced with", value: name)
                }
            } else if gameCenter.canSignIn {
                Button("Sync to Game Center") { gameCenter.signIn() }
            } else {
                LabeledContent("Game Center", value: String(localized: "Not Synced"))
            }
        } header: {
            Text("Game Center").foregroundStyle(Palette.secondaryText)
        } footer: {
            Text(gameCenterNote).foregroundStyle(Palette.secondaryText)
        }
    }

    /// Once turned down, only the Settings app can sign in.
    private var gameCenterNote: String {
        let gameCenter = model.gameCenter
        guard gameCenter.isSignedIn else {
            let note = String(localized: "Keep the competition going with your friends by syncing your progress with Game Center.")
            return gameCenter.canSignIn ? note : note + " " + String(localized: "To turn it on, sign in to Game Center in the Settings app.")
        }
        return gameCenter.postsScores ? String(localized: "Your best scores are synced as well as your leaderboard placements.")
                                      : String(localized: "Your account will not sync to Game Center.")
    }

    private var aboutSection: some View {
        Section {
            NavigationLink("Send Feedback") { FeedbackView() }
            sheetRow(String(localized: "Privacy Policy"), url: SiteURLs.privacy)
            sheetRow(String(localized: "Terms of Service"), url: SiteURLs.terms, title: String(localized: "Terms"))
            NavigationLink("Advanced") { AdvancedSettingsView() }
        } header: {
            Text("About").foregroundStyle(Palette.secondaryText)
        }
    }

    /// As Server Status does, rather than pushing it.
    private func sheetRow(_ label: String, url: URL, title: String? = nil) -> some View {
        Button {
            model.openWeb(url, title: title ?? label)
        } label: {
            HStack {
                Text(label)
                    .foregroundStyle(Color.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .tertiaryLabel))
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .accessibilityHint("Opens in a sheet")
    }

    /// The light from the site's Updates page, pulsing while kept up to date, with the full status page behind it (StatusPageView).
    private var serverStatusSection: some View {
        Section {
            Button {
                model.showingStatusPage = true
            } label: {
                HStack(spacing: 12) {
                    statusLight
                        .scaledSquare(24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusText)
                            .foregroundStyle(Color.primary)
                        Text("View the full status page")
                            .font(.caption)
                            .foregroundStyle(Palette.secondaryText)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .tertiaryLabel))
                }
                .contentShape(Rectangle())
                .animation(.easeOut(duration: 0.2), value: statusLevel)
            }
            .accessibilityLabel("Server status: \(statusText)")
            .accessibilityHint("Opens the full status page")
            .task { await model.watchServerStatus(every: ServerStatus.maxAge) }
        } header: {
            Text("Server Status").foregroundStyle(Palette.secondaryText)
        }
    }

    private var statusLevel: ServerStatus.Level? {
        model.isOnline ? model.serverStatus.level : nil
    }

    @ViewBuilder
    private var statusLight: some View {
        if let level = statusLevel {
            StatusDot(color: level.color, pulses: level.isLive)
        } else {
            Image(systemName: "wifi.slash")
                .font(.subheadline)
                .foregroundStyle(Palette.secondaryText)
        }
    }

    private var statusText: String {
        statusLevel?.title ?? String(localized: "No Connection")
    }

    // MARK: - Bindings

    private func setting(_ keyPath: WritableKeyPath<AccountSettings, Int>, _ field: String) -> Binding<Int> {
        Binding(
            get: { settings.value(keyPath) },
            set: { value in
                Haptics.play("selection")
                Task { await settings.set(keyPath, field: field, to: value, app: model) }
            }
        )
    }

    private func toggle(_ keyPath: WritableKeyPath<AccountSettings, Int>, _ field: String) -> Binding<Bool> {
        Binding(
            get: { settings.value(keyPath) == 1 },
            set: { on in
                Haptics.play("selection")
                Task { await settings.set(keyPath, field: field, to: on ? 1 : 0, app: model) }
            }
        )
    }
}

private struct DeleteAccountView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let settings: SettingsModel

    @State private var phrase = ""
    @FocusState private var phraseFocused: Bool

    private static var confirmationPhrase: String { String(localized: "DELETE (typed to confirm)", defaultValue: "DELETE") }

    private var confirmed: Bool {
        phrase.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == Self.confirmationPhrase
    }

    private var deleting: Bool { settings.isSaving(SettingsModel.deleteField) }

    var body: some View {
        @Bindable var settings = settings
        return NavigationStack {
            Form {
                Section {
                    Label {
                        Text("This deactivates your account right away. Your friends and messages are removed now, and everything else, game stats included, is erased within 90 days.")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                }
                Section {
                    TextField(Self.confirmationPhrase, text: $phrase)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($phraseFocused)
                        .onSubmit { if confirmed { delete() } }
                        .accessibilityLabel("Type \(Self.confirmationPhrase) to confirm")
                } header: {
                    Text("Type \(Self.confirmationPhrase) to confirm").foregroundStyle(Palette.secondaryText)
                } footer: {
                    Text("We'll email you a link that brings the account back. It works once, for 7 days. Your friends and messages don't come back with it.").foregroundStyle(Palette.secondaryText)
                }
                Section {
                    Button(role: .destructive) {
                        delete()
                    } label: {
                        HStack {
                            Text("Delete My Account")
                            if deleting {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(!confirmed || settings.isSaving)
                }
            }
            .navigationTitle("Delete Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(deleting)
                }
            }
            .interactiveDismissDisabled(deleting)
            .onChange(of: deleting) { _, deleting in model.sheetIsBusy = deleting }
            .onDisappear { model.sheetIsBusy = false }
            .onAppear { phraseFocused = true }
            // The check is on the screen under this.
            .onChange(of: settings.needsCaptcha) { _, needed in if needed { dismiss() } }
            .navigationDestination(isPresented: $settings.needsConfirmation) {
                WebDestination(url: SiteURLs.confirmIdentity, title: String(localized: "Confirm It's You"))
            }
            .alert("Couldn't Delete", isPresented: Binding(
                get: { settings.saveError != nil },
                set: { if !$0 { settings.saveError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(settings.saveError ?? "")
            }
        }
    }

    private func delete() {
        guard confirmed, !settings.isSaving else { return }
        Haptics.play("warning")
        Task {
            if await settings.deleteAccount(confirmation: "DELETE", app: model) {
                dismiss()
                model.accountDeleted()
            }
        }
    }
}
