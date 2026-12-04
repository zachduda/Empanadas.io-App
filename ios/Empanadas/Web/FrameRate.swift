import UIKit
import WebKit

/// Settings' Game Frame Rate: Auto (the screen's own rate) or a cap on how
/// often a game's requestAnimationFrame callbacks run. Read when a game's page
/// is made, so a change applies to the next game opened.
enum FrameRate {
    static let choices = [30, 60, 120]

    static var cap: Int {
        let value = UserDefaults.standard.integer(forKey: Preferences.frameRateKey)
        return choices.contains(value) ? value : 0
    }

    /// The caps this screen can reach; the rest are hidden.
    @MainActor
    static var supportedChoices: [Int] {
        let maximum = screenMaximum
        return choices.filter { $0 <= maximum }
    }

    @MainActor
    static var screenMaximum: Int {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene?.screen.maximumFramesPerSecond ?? 60
    }

    @MainActor
    static func userScript() -> WKUserScript? {
        let fps = cap
        guard fps > 0 else { return nil }
        return WKUserScript(source: "(\(shim))(\(fps));", injectionTime: .atDocumentStart,
                            forMainFrameOnly: true, in: .page)
    }

    /// Same as capFrames() in the desktop app's Content/JS/game-preload.js.
    static let shim = """
    function (fps) {
      var interval = 1000 / fps;
      var raf = window.requestAnimationFrame.bind(window);
      var queue = new Map();
      var nextId = 0;
      var last = -Infinity;
      var ticking = false;
      function tick(t) {
        if (t - last < interval - 1) { raf(tick); return; }
        last = t - last < interval * 2 ? last + interval : t;
        ticking = false;
        var due = queue;
        queue = new Map();
        due.forEach(function (cb) {
          try { cb(t); } catch (e) { setTimeout(function () { throw e; }); }
        });
      }
      window.requestAnimationFrame = function (cb) {
        var id = ++nextId;
        queue.set(id, cb);
        if (!ticking) { ticking = true; raf(tick); }
        return id;
      };
      window.cancelAnimationFrame = function (id) { queue.delete(id); };
    }
    """
}
