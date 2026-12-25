import SwiftUI

/// Native replacement for the site's /v2/logs page: where the account is signed in, signing one or all of them out, and recent account activity.
struct SessionsView: View {
    @Environment(AppModel.self) private var model
    @State private var sessions = SessionsModel()
    @State private var pendingSignOut: AccountSession?
    @State private var confirmingEverywhere = false

    var body: some View {
        Form {
            if let data = sessions.data {
                content(data)
            } else if let error = sessions.error, !sessions.isLoading {
                Section {
                    Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                    Button("Try Again") { Task { await sessions.refresh(app: model) } }
                }
            } else {
                Section {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
        }
        .disabled(sessions.busy || !model.isOnline)
        .readableListWidth()
        .navigationTitle("Activity & Sessions")
        .navigationBarTitleDisplayMode(.inline)
        .glassNavigationBar()
        .task { await sessions.refresh(app: model) }
        .refreshable {
            await sessions.refresh(app: model)
            Haptics.play(sessions.error == nil ? "light" : "error")
        }
        .onChange(of: model.isOnline) { _, online in
            if online { Task { await sessions.refresh(app: model) } }
        }
        .alert(sessions.notice?.title ?? "", isPresented: Binding(
            get: { sessions.notice != nil },
            set: { if !$0 { sessions.notice = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(sessions.notice?.message ?? "")
        }
    }

    @ViewBuilder
    private func content(_ data: AccountSessions) -> some View {
        let failed = sessions.error != nil && sessions.error != .signedOut
        if !model.isOnline || failed {
            Section {
                OfflineNotice(isOnline: model.isOnline, updatedAt: nil, refreshFailed: failed) {
                    Task { await sessions.refresh(app: model) }
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }

        if let current = data.current {
            Section {
                SessionRow(session: current)
            } header: {
                Text("This Device").foregroundStyle(Palette.secondaryText)
            }
        }

        Section {
            if data.others.isEmpty {
                Text("You aren't signed in anywhere else.")
                    .foregroundStyle(Palette.secondaryText)
            } else {
                ForEach(data.others) { session in
                    SessionRow(session: session)
                        .swipeActions {
                            // No destructive role: the row would go before the question is answered.
                            Button("Sign Out") { pendingSignOut = session }
                                .tint(.red)
                        }
                        .contextMenu {
                            Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                                pendingSignOut = session
                            }
                        }
                }
            }
        } header: {
            Text("Other Sessions").foregroundStyle(Palette.secondaryText)
        } footer: {
            Text((data.others.isEmpty ? "" : String(localized: "Swipe a session to sign it out.") + " ") + String(localized: "Sessions inactive for 30 days or longer are signed out automatically.")).foregroundStyle(Palette.secondaryText)
        }
        .confirmationDialog("Sign out \(pendingSignOut?.name ?? String(localized: "this session"))?",
                            isPresented: Binding(get: { pendingSignOut != nil }, set: { if !$0 { pendingSignOut = nil } }),
                            titleVisibility: .visible, presenting: pendingSignOut) { session in
            Button("Sign Out", role: .destructive) {
                Haptics.play("warning")
                Task { await sessions.signOut(session, app: model) }
            }
        }

        Section {
            Button("Sign Out Everywhere", role: .destructive) {
                Haptics.play("warning")
                confirmingEverywhere = true
            }
            .disabled(data.nothingToSignOut)
            .confirmationDialog("Sign out everywhere?", isPresented: $confirmingEverywhere, titleVisibility: .visible) {
                if data.hasOtherApps {
                    Button("Sign Out Everywhere", role: .destructive) {
                        Task { await sessions.signOutEverywhere(includingApps: true, app: model) }
                    }
                    Button("Sign Out Web Only", role: .destructive) {
                        Task { await sessions.signOutEverywhere(includingApps: false, app: model) }
                    }
                } else {
                    Button("Sign Out Everywhere", role: .destructive) {
                        Task { await sessions.signOutEverywhere(includingApps: true, app: model) }
                    }
                }
            } message: {
                Text(everywhereMessage(data))
            }
        } footer: {
            if data.trustedBrowsers > 0 {
                Text(String(localized: "\(data.trustedBrowsers) browsers skip your 2FA code. Signing out everywhere makes them ask again.")).foregroundStyle(Palette.secondaryText)
            } else {
                Text("Signs out every device except this one. It can take up to 30 minutes to reach them all.").foregroundStyle(Palette.secondaryText)
            }
        }

        Section {
            if data.activity.isEmpty {
                Text("There's no activity to show yet.")
                    .foregroundStyle(Palette.secondaryText)
            } else {
                ForEach(data.activity) { entry in
                    LabeledContent {
                        Text(SessionTime.ago(entry.secondsAgo))
                    } label: {
                        Text(entry.action)
                            .font(.callout)
                    }
                }
            }
        } header: {
            Text("Recent Activity").foregroundStyle(Palette.secondaryText)
        }
    }

    private func everywhereMessage(_ data: AccountSessions) -> String {
        var text = String(localized: "Every other device will be signed out and stop getting notifications and new encrypted messages until it signs in again.")
        if data.hasOtherApps { text += " " + String(localized: "Web Only signs out browsers and leaves your Empanadas.io apps as they are.") }
        return text
    }
}

private struct SessionRow: View {
    let session: AccountSession
    @Environment(\.dynamicTypeSize) private var textSize

    private var details: String {
        [session.ip, session.current ? "" : SessionTime.ago(session.secondsAgo)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Image(systemName: session.systemImage)
                .font(.title3)
                .foregroundStyle(session.current ? Color.green : session.app ? Color.accentColor : Color.secondary)
                .scaledSquare(32, relativeTo: .title3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                WholeWords(session.name)
                    .lineLimit(textSize.isAccessibilitySize ? nil : 2)
                if !details.isEmpty {
                    Text(details)
                        .font(.footnote)
                        .foregroundStyle(Palette.secondaryText)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
