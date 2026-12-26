import SwiftUI
import UIKit

struct AdvancedSettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Preferences.frameRateKey) private var frameRate = 0
    @AppStorage(Preferences.showZachKey) private var showZach = false
    @State private var cacheSize: Int64?
    @State private var testingPing = false
    @State private var copied = false
    @State private var warningBeforeRecording = false

    private var log: NetworkLog { NetworkLog.shared }

    var body: some View {
        Form {
            Section {
                Picker("Game Frame Rate", selection: Binding(
                    get: { FrameRate.supportedChoices.contains(frameRate) ? frameRate : 0 },
                    set: { frameRate = $0 }
                )) {
                    Text("Auto (\(FrameRate.screenMaximum) FPS)").tag(0)
                    ForEach(FrameRate.supportedChoices, id: \.self) { fps in
                        Text("\(fps) FPS").tag(fps)
                    }
                }
                .menuUntilLargeText()
                .tint(Palette.secondaryText)
                LabeledContent("Cache Size", value: cacheSize.map { $0.formatted(.byteCount(style: .file, allowedUnits: .mb, spellsOutZero: false)) } ?? "…")
                LabeledContent("Offline Games", value: offlineGamesStatus)
                LabeledContent("Average Ping", value: log.averagePing.map { String(localized: "\($0) ms") } ?? String(localized: "No data"))
                Button {
                    testingPing = true
                    Task {
                        _ = await model.account.ping()
                        testingPing = false
                    }
                } label: {
                    HStack {
                        Text("Refresh Ping")
                        if testingPing { Spacer(); ProgressView() }
                    }
                }
                .disabled(testingPing || !model.isOnline)
            } header: {
                Text("Performance").foregroundStyle(Palette.secondaryText)
            } footer: {
                Text(String(localized: "\(log.latencyCount) Requests") + "\n" + String(localized: "Average time each request took to get a response.")).foregroundStyle(Palette.secondaryText)
            }

            Section {
                ForEach(debugRows, id: \.0) { row in
                    LabeledContent(row.0, value: row.1)
                }
                Button {
                    UIPasteboard.general.string = debugReport
                    Haptics.play("success")
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        copied = false
                    }
                } label: {
                    Label(copied ? String(localized: "Copied") : String(localized: "Copy Debug Info"), systemImage: copied ? "checkmark" : "doc.on.doc")
                }
            } header: {
                Text("Debugging").foregroundStyle(Palette.secondaryText)
            }

            Section {
                Toggle("Show Zach on Leaderboards", isOn: $showZach)
                    .onChange(of: showZach) { _, _ in
                        Haptics.play("selection")
                        Task { await model.leaderboard.reload(app: model) }
                        if model.friendsLeaderboard.board != nil { Task { await model.friendsLeaderboard.reload(app: model) } }
                    }
            } header: {
                Text("Leaderboards").foregroundStyle(Palette.secondaryText)
            } footer: {
                Text("Zach has been doing this a while, so he's hidden from leaderboards to give others hope.").foregroundStyle(Palette.secondaryText)
            }

            Section {
                Toggle("Record Network Requests", isOn: Binding(
                    get: { log.isEnabled },
                    set: { on in
                        if on {
                            Haptics.play("warning")
                            warningBeforeRecording = true
                        } else {
                            log.isEnabled = false
                        }
                    }
                ))
                .alert(ScamWarning.title, isPresented: $warningBeforeRecording) {
                    Button("Cancel", role: .cancel) {}
                    Button("Turn On") { log.isEnabled = true }
                } message: {
                    Text(ScamWarning.message)
                }
                if log.isEnabled {
                    NavigationLink {
                        NetworkLogView()
                    } label: {
                        LabeledContent("Network Log", value: "\(log.entries.count)")
                    }
                }
            } header: {
                Text("Network").foregroundStyle(Palette.secondaryText)
            } footer: {
                Text("Kept locally on your \(AccountAPI.deviceLabel) while the app is open, and deleted when turned off or you sign out. Sensitive details or tokens will not be sent.").foregroundStyle(Palette.secondaryText)
            }
        }
        .readableListWidth()
        .navigationTitle("Advanced")
        .glassNavigationBar()
        .task { cacheSize = await WebEnvironment.cacheSize() }
        .onChange(of: model.offlineGames.isSaving) { _, saving in
            guard !saving else { return }
            Task { cacheSize = await WebEnvironment.cacheSize() }
        }
    }

    private var offlineGamesStatus: String {
        let offline = model.offlineGames
        if offline.isSaving { return String(localized: "Saving…") }
        return offline.isSaved ? String(localized: "Saved") : String(localized: "Waiting for Download…")
    }

    /// In English whatever the app's language: it's sent to us.
    private var debugRows: [(String, String)] {
        let push = switch PushNotifications.shared.permission {
        case .notAsked: "Not Asked"
        case .on: "On"
        case .off: "Off"
        }
        return [
            ("App Version", "\(AppConfig.version) (\(AppConfig.build))"),
            ("System", "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"),
            ("Device", Self.deviceModel),
            ("Locale", Locale.current.identifier),
            ("Signed In", model.session == .signedIn ? "Yes" : "No"),
            ("Connection", model.isOnline ? (model.isLowDataMode ? "Online (Low Data)" : "Online") : "Offline"),
            ("Server Status", model.isOnline ? "\(model.serverStatus.level)".capitalized : "Unknown"),
            ("Low Power Mode", model.isSystemLowPowerMode ? "System" : (model.lowPowerChosen ? "On" : "Off")),
            ("Offline Games", model.offlineGames.isSaving ? "Saving" : (model.offlineGames.isSaved ? "Saved" : "Not Saved")),
            ("Cache", cacheSize.map { $0.formatted(.byteCount(style: .file)) } ?? "…"),
            ("Notifications", push),
            ("Game Center", model.gameCenter.isSignedIn ? "Signed In" : "Not Signed In"),
        ]
    }

    private var debugReport: String {
        debugRows.map { "\($0.0): \($0.1)" }.joined(separator: "\n")
    }

    private static var deviceModel: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { buffer in
            String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }
}

struct NetworkLogView: View {
    @State private var filter = ""
    @State private var failuresOnly = false

    private var log: NetworkLog { NetworkLog.shared }

    private var entries: [NetworkLog.Entry] {
        log.entries.filter { entry in
            (!failuresOnly || !entry.succeeded)
                && (filter.isEmpty || entry.endpoint.localizedCaseInsensitiveContains(filter))
        }
    }

    var body: some View {
        List {
            if log.entries.isEmpty {
                ContentUnavailableView("No Requests Yet", systemImage: "network",
                                       description: Text("Use the app and requests will show up here."))
            } else if entries.isEmpty {
                if filter.isEmpty {
                    ContentUnavailableView("No Failures", systemImage: "checkmark.circle",
                                           description: Text("Every request went through."))
                } else {
                    ContentUnavailableView.search(text: filter)
                }
            }
            ForEach(entries) { entry in
                NavigationLink {
                    NetworkLogDetailView(entry: entry)
                } label: {
                    ScreenshotProtected { NetworkLogRow(entry: entry) }
                }
            }
        }
        .searchable(text: $filter, prompt: "Filter by Endpoint")
        .captureGuard()
        .navigationTitle("Network Log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Toggle("Failures Only", isOn: $failuresOnly)
                    Button("Clear", role: .destructive) { log.clear() }
                } label: {
                    Image(systemName: failuresOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .accessibilityLabel("Filter")
                        .accessibilityValue(failuresOnly ? String(localized: "Failures Only") : "")
                }
            }
        }
    }
}

private struct NetworkLogRow: View {
    let entry: NetworkLog.Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            EndsRow {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(entry.method)
                        .font(.caption.monospaced().weight(.semibold))
                    Text(entry.status.map(String.init) ?? (entry.error ?? String(localized: "Failed")))
                        .font(.caption.monospaced())
                        .foregroundStyle(entry.succeeded ? Palette.successText : Palette.dangerText)
                }
            } trailing: {
                Text(entry.date, format: .dateTime.hour().minute().second())
                    .font(.caption)
                    .foregroundStyle(Palette.secondaryText)
            }
            Text(entry.endpoint)
                .font(.footnote.monospaced())
                .lineLimit(2)
            Text("\(entry.duration.formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow))) · \(Int64(entry.responseBytes).formatted(.byteCount(style: .file)))")
                .font(.caption2)
                .foregroundStyle(Palette.secondaryText)
        }
        .padding(.vertical, 2)
    }
}

private struct NetworkLogDetailView: View {
    let entry: NetworkLog.Entry
    @State private var warningBeforeSharing = false
    @State private var sharing = false

    var body: some View {
        List {
            Section {
                LabeledContent("Method", value: entry.method)
                LabeledContent("Endpoint") {
                    ScreenshotProtected(interactive: true) {
                        Text(entry.endpoint).font(.footnote.monospaced()).textSelection(.enabled)
                    }
                }
                LabeledContent("Status", value: entry.status.map(String.init) ?? String(localized: "None"))
                if let error = entry.error {
                    LabeledContent("Error", value: error)
                }
                LabeledContent("Time", value: entry.date.formatted(date: .omitted, time: .standard))
                LabeledContent("Duration", value: entry.duration.formatted(.units(allowed: [.seconds, .milliseconds], width: .abbreviated)))
                LabeledContent("Size", value: Int64(entry.responseBytes).formatted(.byteCount(style: .file)))
            }
            if let request = entry.requestBody {
                jsonSection(String(localized: "Request"), request)
            }
            if let response = entry.responseBody {
                jsonSection(String(localized: "Response"), response)
            }
        }
        .captureGuard()
        .navigationTitle(entry.method)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Haptics.play("warning")
                    warningBeforeSharing = true
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Share")
            }
        }
        .alert(ScamWarning.title, isPresented: $warningBeforeSharing) {
            Button("Cancel", role: .cancel) {}
            Button("Share Anyway") { sharing = true }
        } message: {
            Text(ScamWarning.message)
        }
        .closesOnNavigation($sharing)
        .sheet(isPresented: $sharing) {
            TextShareSheet(text: shareText)
                .presentationDetents([.medium, .large])
        }
    }

    private func jsonSection(_ title: String, _ text: String) -> some View {
        Section(title) {
            ScrollView(.horizontal) {
                ScreenshotProtected(interactive: true) {
                    Text(text)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    private var shareText: String {
        var lines = ["\(entry.method) \(entry.endpoint)", "Status: \(entry.status.map(String.init) ?? entry.error ?? "None")"]
        if let body = entry.requestBody { lines += ["", "Request:", body] }
        if let body = entry.responseBody { lines += ["", "Response:", body] }
        return lines.joined(separator: "\n")
    }
}

private struct TextShareSheet: UIViewControllerRepresentable {
    let text: String

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
