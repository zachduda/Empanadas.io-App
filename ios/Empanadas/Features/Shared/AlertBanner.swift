import SwiftUI

extension AppAlert.Style {
    var symbol: String {
        switch self {
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .critical: "exclamationmark.octagon.fill"
        }
    }

    /// Said first by VoiceOver, as the colour and symbol say it.
    var spoken: String {
        switch self {
        case .info: String(localized: "Notice")
        case .success: String(localized: "Good news")
        case .warning: String(localized: "Warning")
        case .critical: String(localized: "Important")
        }
    }

    /// Text and symbols in it read at 4.5:1 or more on the grouped background, light and dark. Critical is the banner's own fill, under white.
    var tint: Color {
        switch self {
        case .info: Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x64A8FF) : UIColor(hex: 0x1F6FD6) })
        case .success: Palette.successText
        case .warning: Palette.warningText
        case .critical: Palette.badge
        }
    }
}

/// The dashboard's alerts for one screen, the most important first, without the ones dismissed here. Nothing at all when there are none.
struct AlertBanners: View {
    @Environment(AppModel.self) private var model
    let screen: AppAlert.Screen

    var body: some View {
        let sent = model.dashboard.data?.alerts ?? []
        let shown = model.alerts.showing(on: screen, from: sent)
        if !shown.isEmpty {
            VStack(spacing: 12) {
                ForEach(shown) { alert in
                    AlertBanner(alert: alert, open: open) {
                        Haptics.play("light")
                        withAnimation(.smooth) { model.alerts.dismiss(alert, current: sent) }
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    /// As a link in an announcement: the app's own screen, another site page in a sheet, anything else in the browser.
    private func open(_ url: URL) {
        guard SiteURLs.isAppURL(url) else {
            model.openExternally(url)
            return
        }
        if let route = NativeRoute.of(url) {
            model.navigate(to: route)
        } else {
            model.openWeb(url)
        }
    }
}

struct AlertBanner: View {
    let alert: AppAlert
    var open: ((URL) -> Void)?
    var dismiss: (() -> Void)?

    @Environment(\.colorSchemeContrast) private var contrast

    private static let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

    private var isCritical: Bool { alert.style == .critical }

    var body: some View {
        NoticeRow(alignment: .top, spacing: 12) {
            Image(systemName: alert.style.symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(isCritical ? Color.white : alert.style.tint)
                .accessibilityLabel(alert.style.spoken)
        } words: {
            VStack(alignment: .leading, spacing: 3) {
                if !alert.title.isEmpty {
                    Text(verbatim: alert.title)
                        .font(.subheadline.weight(.bold))
                }
                Text(verbatim: alert.message)
                    .font(alert.title.isEmpty ? Font.subheadline.weight(.medium) : Font.subheadline)
                    .foregroundStyle(isCritical ? Color.white.opacity(0.95) : Color.primary)
                if let link = alert.link, let open {
                    linkButton(link) { open(link.url) }
                        .padding(.top, 7)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        } close: {
            if alert.dismissible, let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(isCritical ? Color.white.opacity(0.85) : Palette.secondaryText)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // The 44 points to tap reach into the padding, so the X sits in the corner.
                .padding(.top, -12)
                .padding(.trailing, -10)
                .padding(.bottom, -12)
                .accessibilityLabel("Dismiss")
            }
        }
        .foregroundStyle(isCritical ? Color.white : Color.primary)
        .padding(14)
        .background { background }
        .overlay {
            Self.shape.strokeBorder(alert.style.tint.opacity(isCritical ? 0 : (contrast == .increased ? 0.7 : 0.3)), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var background: some View {
        if isCritical {
            Self.shape.fill(alert.style.tint)
        } else {
            Self.shape
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
                .overlay { Self.shape.fill(alert.style.tint.opacity(0.12)) }
        }
    }

    private func linkButton(_ link: AppAlert.Link, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(verbatim: link.label)
                Image(systemName: SiteURLs.isAppURL(link.url) ? "chevron.right" : "arrow.up.right")
                    .font(.caption.weight(.bold))
                    .accessibilityHidden(true)
            }
            .font(.subheadline.weight(.semibold))
            // Dark on the light tints of dark mode, white on the deep ones of light mode.
            .foregroundStyle(isCritical ? alert.style.tint : Color(uiColor: .systemBackground))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(isCritical ? Color.white : alert.style.tint, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint(SiteURLs.isAppURL(link.url) ? "" : String(localized: "Opens in Safari"))
    }
}
