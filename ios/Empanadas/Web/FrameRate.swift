import UIKit
import WebKit

/// Read when a game's page is made, so a change applies to the next game opened.
enum FrameRate {
    static let choices = [30, 60, 120]

    static var cap: Int {
        let value = UserDefaults.standard.integer(forKey: Preferences.frameRateKey)
        let chosen = choices.contains(value) ? value : 0
        guard PowerMode.isLow else { return chosen }
        return chosen == 0 ? PowerMode.gameFrameRate : min(chosen, PowerMode.gameFrameRate)
    }

    /// Below the screen's most: Auto already runs at that, so a 60 Hz screen offers Auto (60) and 30, not 60 twice.
    @MainActor
    static var supportedChoices: [Int] {
        let maximum = screenMaximum
        return choices.filter { $0 < maximum }
    }

    @MainActor
    static var screenMaximum: Int {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene?.screen.maximumFramesPerSecond ?? 60
    }

    /// 0 when the screen can't go past the cap anyway: holding rAF back there only drops frames.
    @MainActor
    static var effectiveCap: Int {
        let fps = cap
        return fps >= screenMaximum ? 0 : fps
    }

    @MainActor
    static func userScript() -> WKUserScript? {
        let fps = effectiveCap
        guard fps > 0 else { return nil }
        return WKUserScript(source: "(\(shim))(\(fps), \(screenMaximum));", injectionTime: .atDocumentStart,
                            forMainFrameOnly: true, in: .page)
    }

    /// For a game already open when Low Power Mode changes: sets the cap, installing the shim first if the page has none.
    @MainActor
    static func updateScript() -> String {
        let fps = effectiveCap
        return "if (window.__appFrameCap) { window.__appFrameCap(\(fps)); } else if (\(fps) > 0) { (\(shim))(\(fps), \(screenMaximum)); }"
    }

    static let shim = """
    function (fps, screenFps) {
      var interval = fps > 0 ? 1000 / fps : 0;
      var slack = 500 / (screenFps || 60);
      window.__appFrameCap = function (next) { interval = next > 0 ? 1000 / next : 0; };
      var raf = window.requestAnimationFrame.bind(window);
      var queue = new Map();
      var due = new Map();
      var nextId = 0;
      var last = -Infinity;
      var ticking = false;
      function tick(t) {
        if (t - last < interval - slack) { raf(tick); return; }
        last = t - last < interval * 2 ? last + interval : t;
        ticking = false;
        due = queue;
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
      window.cancelAnimationFrame = function (id) { queue.delete(id); due.delete(id); };
    }
    """
}
