import WebKit

/// Games play like the app's own screens: no pinch or double-tap zoom, no text selection or long-press callout.
enum GameTouch {
    static let css = """
    html { -webkit-tap-highlight-color: transparent; -webkit-text-size-adjust: 100%; touch-action: manipulation; }
    body { -webkit-user-select: none !important; user-select: none !important; -webkit-touch-callout: none !important; }
    input, textarea, [contenteditable] { -webkit-user-select: auto !important; user-select: auto !important; }
    """

    static let source = """
    (function () {
      var content = 'width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover';
      function lock() {
        var head = document.head || document.documentElement;
        if (!head) return;
        var metas = document.querySelectorAll('meta[name="viewport"]');
        if (!metas.length) {
          var meta = document.createElement('meta');
          meta.name = 'viewport';
          head.appendChild(meta);
          metas = [meta];
        }
        for (var i = 0; i < metas.length; i++) {
          if (metas[i].content !== content) metas[i].content = content;
        }
        if (!document.getElementById('__appGameTouch')) {
          var style = document.createElement('style');
          style.id = '__appGameTouch';
          style.textContent = `\(css)`;
          head.appendChild(style);
        }
      }
      var watch = { childList: true, subtree: true, attributes: true, attributeFilter: ['content'] };
      var observer = new MutationObserver(lock);
      lock();
      observer.observe(document, watch);
      document.addEventListener('DOMContentLoaded', function () {
        lock();
        observer.disconnect();
        if (document.head) observer.observe(document.head, watch);
      });
      ['gesturestart', 'gesturechange'].forEach(function (type) {
        document.addEventListener(type, function (e) { e.preventDefault(); }, { passive: false });
      });
    })();
    """

    @MainActor
    static var userScript: WKUserScript {
        WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
    }
}
