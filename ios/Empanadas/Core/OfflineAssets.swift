import Foundation

/// Which files saving the games for offline play fetches (OfflineGames), worked out from the games a step at a time: each page, then the stylesheets, scripts and pictures it names, then the fonts and pictures the stylesheets name and the pictures and sounds the scripts name. So a game asking for a new file or version (spin.js?v=6.10.2) is saved without an app update.
/// The same files the site's offline worker keeps for the desktop app (PRECACHE and cacheKey() in html/sw.js). Free of WebKit for direct tests.
enum OfflineAssets {
    /// At the addresses the player opens.
    static var pages: [URL] { Game.allCases.map(\.url) }

    /// Files a game builds the path of in script, so nothing names them whole: most of Spin's sounds (playSound("zap.mp3"), one of nine "Speenz/" + n + ".mp3"), its top medals and the tutorial's Jeffs (_spin.js). Check against the games when one gains a sound or picture.
    static let builtInScript: [URL] = [
        "/Content/Sounds/button.mp3",
        "/Content/Sounds/error.wav",
        "/Content/Sounds/SpinGame/achievement.mp3",
        "/Content/Sounds/SpinGame/cheating_alert.mp3",
        "/Content/Sounds/SpinGame/cheating_confirmed.mp3",
        "/Content/Sounds/SpinGame/extinguish.mp3",
        "/Content/Sounds/SpinGame/golden.mp3",
        "/Content/Sounds/SpinGame/golden_active.mp3",
        "/Content/Sounds/SpinGame/locked.mp3",
        "/Content/Sounds/SpinGame/menu.mp3",
        "/Content/Sounds/SpinGame/prestige.mp3",
        "/Content/Sounds/SpinGame/timetravel.mp3",
        "/Content/Sounds/SpinGame/zap.mp3",
        "/Content/Sounds/SpinGame/Speenz/1.mp3",
        "/Content/Sounds/SpinGame/Speenz/2.mp3",
        "/Content/Sounds/SpinGame/Speenz/3.mp3",
        "/Content/Sounds/SpinGame/Speenz/4.mp3",
        "/Content/Sounds/SpinGame/Speenz/5.mp3",
        "/Content/Sounds/SpinGame/Speenz/6.mp3",
        "/Content/Sounds/SpinGame/Speenz/7.mp3",
        "/Content/Sounds/SpinGame/Speenz/8.mp3",
        "/Content/Sounds/SpinGame/Speenz/9.mp3",
        "/Content/Images/SpinGame/Medals/5.gif",
        "/Content/Images/SpinGame/Medals/6.gif",
        "/Content/Images/Jeff/jeff.gif",
        "/Content/Images/Jeff/jeffbigneck.gif",
        "/Content/Images/Jeff/jeffcoffee.gif",
        "/Content/Images/Jeff/jeffhat.gif",
        "/Content/Images/Jeff/jeffhearts.gif",
    ].map(SiteURLs.page)

    private static let fontStylesheetHost = "fonts.googleapis.com"
    private static let fontFileHost = "fonts.gstatic.com"

    /// The site's own static files (everything under /Content/) and Google Fonts' stylesheets and the font files they name. Not the analytics tag, the clock on api.empanadas.io, or another page of the site: the games carry on without those, as in the desktop app's worker.
    static func isSaved(_ url: URL) -> Bool {
        guard let host = SiteURLs.host(of: url) else { return false }
        let path = url.path(percentEncoded: false)
        switch host {
        case SiteURLs.appHost:
            return path.hasPrefix("/Content/") && !isFallbackFont(path)
        case fontStylesheetHost:
            return path.hasPrefix("/css")
        case fontFileHost:
            return path.count > 1 && !isFallbackFont(path)
        default:
            return false
        }
    }

    static func namesMoreFiles(_ url: URL) -> Bool {
        isStylesheet(url) || isScript(url)
    }

    static func isStylesheet(_ url: URL) -> Bool {
        SiteURLs.host(of: url) == fontStylesheetHost || url.pathExtension.lowercased() == "css"
    }

    static func isScript(_ url: URL) -> Bool {
        SiteURLs.isAppURL(url) && url.pathExtension.lowercased() == "js"
    }

    /// src="..." and href="...": stylesheets, scripts, icons and pictures. Links to other pages, preconnect-only hosts and anything off the site are not saved.
    static func named(inPage html: String, at page: URL) -> [URL] {
        let references = matches(attributePattern, in: html).map(decodingEntities)
        return resolved(references, against: page)
    }

    /// With url(...): fonts and background pictures, relative to the stylesheet. Only the woff2 of a font: every browser the app runs on picks it over the older formats listed after it.
    static func named(inStylesheet css: String, at stylesheet: URL) -> [URL] {
        let references = matches(stylesheetPattern, in: css).filter { reference in
            !reference.hasPrefix("#") && !(reference.contains("#") && reference.lowercased().contains(".svg"))
        }
        return resolved(references, against: stylesheet)
    }

    /// In quotes: the pictures and sounds it loads as the game goes. Not one it builds the path of (builtInScript).
    static func named(inScript js: String, at script: URL) -> [URL] {
        resolved(matches(scriptPattern, in: js), against: script)
    }

    // MARK: - Reading

    private static let attributePattern = try! NSRegularExpression(
        pattern: #"\b(?:src|href)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#,
        options: [.caseInsensitive]
    )

    // data: URLs come out in resolved().
    private static let stylesheetPattern = try! NSRegularExpression(
        pattern: #"url\(\s*(?:"([^"]*)"|'([^']*)'|([^\s"'()]+))\s*\)"#,
        options: [.caseInsensitive]
    )

    private static let scriptPattern = try! NSRegularExpression(
        pattern: #"["'`](/Content/[A-Za-z0-9_\-./]+\.(?:png|gif|webp|jpe?g|svg|ico|mp3|wav|ogg|m4a|woff2))["'`]"#,
        options: [.caseInsensitive]
    )

    private static func matches(_ regex: NSRegularExpression, in text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            for group in 1..<match.numberOfRanges {
                if let range = Range(match.range(at: group), in: text) {
                    return String(text[range])
                }
            }
            return nil
        }
    }

    /// Made absolute, without fragments, in order, once each, keeping only the files that are saved.
    private static func resolved(_ references: [String], against base: URL) -> [URL] {
        var seen = Set<URL>()
        var urls: [URL] = []
        for reference in references {
            let reference = reference.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !reference.isEmpty, let url = URL(string: reference, relativeTo: base)?.absoluteURL,
                  var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { continue }
            components.fragment = nil
            guard let file = components.url, isSaved(file), seen.insert(file).inserted else { continue }
            urls.append(file)
        }
        return urls
    }

    /// Escaped ampersands: css2?family=Montserrat&amp;family=Poppins.
    private static func decodingEntities(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#38;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
    }

    /// After woff2, for older browsers.
    private static func isFallbackFont(_ path: String) -> Bool {
        let path = path.lowercased()
        return [".ttf", ".otf", ".eot", ".woff"].contains { path.hasSuffix($0) }
    }
}
