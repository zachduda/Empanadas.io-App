import SwiftUI

enum UpdatesRoute: Hashable {
    case all
    case post(String)
}

extension View {
    func updatesDestinations() -> some View {
        navigationDestination(for: UpdatesRoute.self) { route in
            switch route {
            case .all: UpdatesView()
            case .post(let id): AnnouncementView(id: id)
            }
        }
    }

    /// A screen the app draws (a game, a profile, another post) opens as that screen; another page of the site in a sheet; anywhere else, the browser.
    func postLinks(webSheet: Bool = true) -> some View {
        modifier(PostLinks(webSheet: webSheet))
    }
}

struct UpdatesBell: View {
    let unread: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: unread > 0 ? "bell.badge" : "bell")
                .symbolRenderingMode(unread > 0 ? SymbolRenderingMode.multicolor : .monochrome)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: unread)
        }
        .accessibilityLabel("Updates")
        .accessibilityValue(spokenCount)
    }

    private var spokenCount: String {
        switch unread {
        case 0: ""
        default: String(localized: "\(unread) new posts")
        }
    }
}

struct UpdatesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let updates = model.updates

        ScrollView {
            LazyVStack(spacing: 16) {
                if !updates.posts.isEmpty {
                    ForEach(Array(updates.posts.enumerated()), id: \.element.id) { index, post in
                        AnnouncementCard(post: post, isNew: index < updates.newCount, featured: index == 0)
                    }
                    footer(updates)
                } else if updates.total == 0 {
                    ContentUnavailableView("No Updates Yet", systemImage: "bell",
                                           description: Text("News from Empanadas.io shows up here."))
                        .padding(.top, 60)
                } else if updates.error != nil, !updates.isLoading {
                    loadFailed
                } else {
                    ProgressView()
                        .controlSize(.large)
                        .frame(maxWidth: .infinity, minHeight: 320)
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
            .readableWidth(ReadableWidth.narrow)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Updates")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await updates.refresh(app: model, fresh: true)
            Haptics.play(updates.error == nil ? "light" : "error")
        }
        .task { await updates.open(app: model) }
        .onChange(of: model.isOnline) { _, online in
            if online, updates.posts.isEmpty || updates.error != nil { retry(updates) }
        }
        .postLinks()
    }

    @ViewBuilder
    private func footer(_ updates: UpdatesModel) -> some View {
        if updates.error != nil {
            VStack(spacing: 8) {
                Text(model.isOnline ? String(localized: "Couldn't load the rest.") : String(localized: "You're offline."))
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondaryText)
                if model.isOnline {
                    Button("Try Again") { retry(updates) }
                        .buttonStyle(.readableBordered)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        } else if updates.hasMore {
            ProgressView()
                .padding()
                .frame(maxWidth: .infinity)
                // A short feed fills the screen, so the next page is asked for while the end is still in view.
                .task(id: updates.loads) { await updates.loadMore(app: model) }
        } else {
            Label("You're All Caught Up", systemImage: "checkmark.circle")
                .font(.subheadline)
                .foregroundStyle(Palette.secondaryText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        }
    }

    private func retry(_ updates: UpdatesModel) {
        Task {
            if updates.hasMore {
                await updates.loadMore(app: model)
            } else {
                await updates.refresh(app: model)
            }
        }
    }

    private var loadFailed: some View {
        ContentUnavailableView {
            Label(model.isOnline ? String(localized: "Couldn't Load Updates") : String(localized: "You're Offline"),
                  systemImage: model.isOnline ? "exclamationmark.triangle" : "wifi.slash")
        } description: {
            Text(model.isOnline
                 ? String(localized: "We couldn't reach our announcements right now. Give it another go.")
                 : String(localized: "Updates show up here once you're back online."))
        } actions: {
            if model.isOnline {
                Button("Try Again") { Task { await model.updates.refresh(app: model) } }
                    .buttonStyle(.readableProminent)
            }
        }
        .padding(.top, 60)
    }
}

struct AnnouncementView: View {
    @Environment(AppModel.self) private var model
    let id: String

    @State private var post: Announcement?
    @State private var isMissing = false
    @State private var failed = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let post {
                    AnnouncementCard(post: post, featured: true)
                    Button { model.pushOnCurrentTab(UpdatesRoute.all) } label: {
                        Label("See All Updates", systemImage: "bell").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.readableBordered)
                } else if isMissing {
                    ContentUnavailableView {
                        Label("Not Found", systemImage: "magnifyingglass")
                    } description: {
                        Text("That announcement isn't around anymore.")
                    } actions: {
                        Button("Read the Latest") { model.pushOnCurrentTab(UpdatesRoute.all) }
                            .buttonStyle(.readableProminent)
                    }
                    .padding(.top, 60)
                } else if failed {
                    ContentUnavailableView {
                        Label(model.isOnline ? String(localized: "Couldn't Load It") : String(localized: "You're Offline"),
                              systemImage: model.isOnline ? "exclamationmark.triangle" : "wifi.slash")
                    } description: {
                        Text(model.isOnline
                             ? String(localized: "We couldn't reach our announcements right now. Give it another go.")
                             : String(localized: "This shows up once you're back online."))
                    } actions: {
                        if model.isOnline {
                            Button("Try Again") { Task { await load() } }
                                .buttonStyle(.readableProminent)
                        }
                    }
                    .padding(.top, 60)
                } else {
                    ProgressView()
                        .controlSize(.large)
                        .frame(maxWidth: .infinity, minHeight: 320)
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
            .readableWidth(ReadableWidth.narrow)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Update")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await load()
            Haptics.play(failed ? "error" : "light")
        }
        .task {
            if post == nil { await load() }
        }
        .onChange(of: model.isOnline) { _, online in
            if online, failed { Task { await load() } }
        }
        .postLinks()
    }

    private func load() async {
        failed = false
        do {
            let reply = try await model.account.announcement(id: id)
            post = reply.post
            isMissing = reply.post == nil
            if let post { await model.updates.opened(post.id, app: model) }
        } catch {
            guard !Task.isCancelled else { return }
            failed = post == nil
        }
    }
}

struct AnnouncementCard: View {
    @Environment(AppModel.self) private var model
    let post: Announcement
    var isNew = false
    var featured = false

    private var title: String { post.title.isEmpty ? String(localized: "Announcement") : post.title }

    private var share: some View {
        ShareLink(item: SiteURLs.update(post.id), subject: Text(title)) {
            Image(systemName: "square.and.arrow.up")
                .font(.body.weight(.semibold))
                .foregroundStyle(featured ? Color.white : Palette.accentText)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Share \(title)")
    }

    var body: some View {
        if featured {
            featuredCard
        } else {
            Card {
                if isNew {
                    Text("New")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Palette.badge, in: Capsule())
                }
                WholeWords(title)
                    .font(.brand(.title3, .bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    byline(onBanner: false)
                    share
                }
                Divider()
                details
            }
        }
    }

    private var featuredCard: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                RowOrStack(spacing: 8) {
                    Label("Announcement", systemImage: "megaphone.fill")
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.18), in: Capsule())
                    if isNew {
                        Text("New")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Palette.badge, in: Capsule())
                    }
                }
                WholeWords(title)
                    .font(.brand(.title2, .extraBold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    byline(onBanner: true)
                    share
                }
            }
            .foregroundStyle(.white)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { WaveBanner() }

            VStack(alignment: .leading, spacing: 12) {
                details
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(shape)
        .shadow(color: Palette.bannerTop.opacity(0.18), radius: 14, y: 6)
    }

    @ViewBuilder
    private var details: some View {
        PostBody(blocks: post.blocks)
        if let edited = post.edited, !edited.isEmpty {
            Label("Edited \(PresenceWords.ago(edited))", systemImage: "pencil")
                .font(.caption)
                .foregroundStyle(Palette.secondaryText)
        }
    }

    @ViewBuilder
    private func byline(onBanner: Bool) -> some View {
        if let id = post.author.playerID {
            Button {
                model.pushOnCurrentTab(ProfileRoute.player(id: id, name: post.author.username))
            } label: {
                author(onBanner: onBanner)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows their profile")
        } else {
            author(onBanner: onBanner)
        }
    }

    private func author(onBanner: Bool) -> some View {
        HStack(spacing: 10) {
            Avatar(url: post.author.pictureURL, size: 34)
                .background(.white.opacity(onBanner ? 0.9 : 0), in: Circle())
                .overlay(Circle().stroke(.white.opacity(onBanner ? 0.8 : 0), lineWidth: 2))
            VStack(alignment: .leading, spacing: 1) {
                RowOrStack(spacing: 6, stacked: 2) {
                    WholeWords(post.author.username)
                        .font(.subheadline.weight(.semibold))
                        .oneLineUntilLargeText()
                    if post.author.isAdmin {
                        Label("Staff", systemImage: "checkmark.shield.fill")
                            .font(.caption2.weight(.bold))
                            .lineLimit(1)
                            .foregroundStyle(onBanner ? Color.white : Palette.accentText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(onBanner ? Color.black.opacity(0.22) : Palette.accent.opacity(0.12),
                                        in: Capsule())
                    }
                }
                if !post.date.isEmpty {
                    Text("Posted \(PresenceWords.ago(post.date))")
                        .font(.caption)
                        .foregroundStyle(onBanner ? Color.white : Palette.secondaryText)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct PostBody: View {
    let blocks: [PostBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                content(block)
                    .padding(.top, index == 0 ? 0 : Self.gap(between: blocks[index - 1], and: block))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func gap(between previous: PostBlock, and block: PostBlock) -> CGFloat {
        if case .listItem = previous, case .listItem = block { return 6 }
        return 12
    }

    @ViewBuilder
    private func content(_ block: PostBlock) -> some View {
        switch block {
        case .paragraph(let text):
            Text(text)
        case .heading(let text, let level):
            Text(text)
                .font(level <= 2 ? Font.title3.bold() : Font.headline)
                .accessibilityAddTraits(.isHeader)
        case .listItem(let marker, let text, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker)
                    .monospacedDigit()
                    .frame(minWidth: 16, alignment: .trailing)
                Text(text)
            }
            .padding(.leading, CGFloat(depth) * 18)
        case .quote(let text):
            Text(text)
                .foregroundStyle(Palette.secondaryText)
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.4))
                        .frame(width: 3)
                }
        case .preformatted(let text):
            ScrollView(.horizontal) {
                Text(text)
                    .font(.callout.monospaced())
                    .padding(10)
            }
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        case .image(let url, let alt):
            PostImage(url: url, alt: alt)
        case .rule:
            Divider()
        }
    }
}

/// Left out if it won't load.
private struct PostImage: View {
    @Environment(AppModel.self) private var app: AppModel?
    let url: URL
    let alt: String

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: image.size.width)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityLabel(alt)
                    .accessibilityHidden(alt.isEmpty)
            } else if !failed {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .frame(height: 160)
                    .overlay { ProgressView() }
            } else {
                // Something for the modifiers below to stay on.
                Color.clear.frame(height: 0)
            }
        }
        .task(id: url) { await load() }
        .onChange(of: app?.isOnline) { _, online in
            if online == true, failed { Task { await load() } }
        }
    }

    private func load() async {
        failed = false
        image = await ImageStore.shared.image(for: url)
        failed = image == nil
    }
}

private struct PostLinks: ViewModifier {
    @Environment(AppModel.self) private var model
    let webSheet: Bool

    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            guard SiteURLs.isAppURL(url) else { return .systemAction }
            if let route = NativeRoute.of(url) {
                model.navigate(to: route)
            } else if webSheet {
                model.openWeb(url)
            } else {
                return .systemAction
            }
            return .handled
        })
    }
}
