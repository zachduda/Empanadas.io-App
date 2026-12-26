// window.empanadasApp: what the iOS app offers the site, injected at document start into every page's main frame (inert off empanadas.io). The desktop equivalent is window.electronWindow (Content/JS/preload.js in the Empanadas.io-App repo). No window controls, and the site's navbar is hidden since native tabs replace it.
(function () {
  'use strict';

  var host = location.hostname;
  var onSite = location.protocol === 'https:' &&
    (host === 'empanadas.io' || host.slice(-'.empanadas.io'.length) === '.empanadas.io');
  if (!onSite || window.empanadasApp) return;

  var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.empanadas;
  if (!handler) return;

  function call(cmd, args) {
    return handler.postMessage({ cmd: cmd, args: args || {} });
  }

  var NATIVE_CSS = '#nav { display: none !important; }';
  if (/^\/(privacy|terms)(\.html|\.php)?\/?$/.test(location.pathname)) {
    NATIVE_CSS += ' footer { display: none !important; }';
  }

  function mark(root) {
    root.setAttribute('data-native-app', 'ios');
    var style = document.createElement('style');
    style.setAttribute('data-empanadas-app', '');
    style.textContent = NATIVE_CSS;
    root.appendChild(style);
  }

  if (document.documentElement) {
    mark(document.documentElement);
  } else {
    new MutationObserver(function (_records, observer) {
      if (!document.documentElement) return;
      observer.disconnect();
      mark(document.documentElement);
    }).observe(document, { childList: true });
  }

  // WebKit on iOS lacks navigator.vibrate(), which the games already call, so it is filled in with haptics. Vibration API contract: a number or on/off pattern in ms, a new call cancels the previous pattern, 0 or [] cancels. Each "on" is one tap, firmer the longer it asks for, and one over RUMBLE_MIN ms is a continuous rumble that long. The Haptics setting turns these off.
  var buzzTimers = [];
  var MAX_PATTERN = 20;
  var RUMBLE_MIN = 150;
  var rumbling = false;

  function strength(ms) {
    if (ms <= 10) return 'light';
    if (ms <= 40) return 'medium';
    return 'heavy';
  }

  function buzz(style) {
    call('haptic', { style: style }).catch(function () { /* the buzz is optional */ });
  }

  function rumble(ms) {
    rumbling = ms > 0;
    call('rumble', { ms: ms }).catch(function () { /* the buzz is optional */ });
  }

  function vibrate(pattern) {
    buzzTimers.forEach(clearTimeout);
    buzzTimers = [];
    if (rumbling) rumble(0);
    var steps = Array.isArray(pattern) ? pattern : [pattern];
    var at = 0;
    for (var i = 0; i < steps.length && i < MAX_PATTERN; i++) {
      var ms = Math.min(Math.max(Number(steps[i]) || 0, 0), 10000);
      if (i % 2 === 0 && ms > 0) {
        var play = ms > RUMBLE_MIN ? rumble : buzz;
        var arg = ms > RUMBLE_MIN ? ms : strength(ms);
        if (at === 0) {
          play(arg);
        } else {
          buzzTimers.push(setTimeout(play, at, arg));
        }
      }
      at += ms;
    }
    return true;
  }

  if (typeof navigator.vibrate !== 'function') {
    try {
      Object.defineProperty(Navigator.prototype, 'vibrate', {
        value: vibrate, writable: true, configurable: true
      });
    } catch (err) {
      navigator.vibrate = vibrate;
    }
  }

  // For the app to paint the safe areas and overscroll. Sent whenever it changes: stylesheets load without blocking and core.js switches the theme once the account arrives.
  var lastColor = null;

  // Sign-in pages (login_v2.css) and the games draw a gradient with nothing under it. The average of its stops is near enough to paint edges and tell dark from light.
  function gradientColor(image) {
    if (!image || image.indexOf('gradient(') === -1) return null;
    var stops = image.match(/rgba?\([^)]*\)/g) || [];
    var sum = [0, 0, 0];
    var count = 0;
    stops.forEach(function (stop) {
      var parts = stop.match(/[\d.]+/g) || [];
      if (parts.length < 3 || (parts.length > 3 && Number(parts[3]) < 0.05)) return;
      for (var i = 0; i < 3; i++) sum[i] += Number(parts[i]);
      count++;
    });
    if (!count) return null;
    return 'rgb(' + sum.map(function (total) { return Math.round(total / count); }).join(', ') + ')';
  }

  function backgroundOf(el) {
    if (!el) return null;
    var style = getComputedStyle(el);
    var color = style.backgroundColor;
    if (color && color !== 'transparent' && !/^rgba\(.*,\s*0\)$/.test(color)) return color;
    return gradientColor(style.backgroundImage);
  }

  function reportColor() {
    var color = backgroundOf(document.body) || backgroundOf(document.documentElement);
    if (!color || color === lastColor) return;
    lastColor = color;
    call('pageColor', { color: color }).catch(function () { /* not ours to worry about */ });
  }

  function watchColor() {
    reportColor();
    var observer = new MutationObserver(reportColor);
    [document.documentElement, document.body].forEach(function (el) {
      if (el) observer.observe(el, { attributes: true, attributeFilter: ['class', 'style'] });
    });
    // A theme change that fades the background in reports the colour it ends on.
    if (document.body) document.body.addEventListener('transitionend', reportColor);
    window.addEventListener('load', function () {
      reportColor();
      setTimeout(reportColor, 600);
    });
  }

  // A game that draws its own close button marks it data-app-close (Spin's, in spin.html) so the player leaves its native one off: laid over the page, it sat on Spin's rank card, store and settings.
  function reportCloseButton() {
    if (document.querySelector('[data-app-close]')) {
      call('ownCloseButton').catch(function () { /* the native button stays */ });
    }
  }

  function ready() {
    watchColor();
    reportCloseButton();
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', ready);
  } else {
    ready();
  }

  var app = {
    platform: 'ios',
    version: '__APP_VERSION__',
    haptic: function (style) { return call('haptic', { style: String(style || 'light') }); },
    openSettings: function () { return call('openSettings'); },
    // Resolves false outside the player.
    closeGame: function () { return call('closeGame'); },
    openGame: function (game) { return call('openGame', { game: String(game) }); },
    achievement: function (id, quiet) {
      return call('achievement', { id: String(id), quiet: quiet === true });
    },
    share: function (url) { return call('share', { url: String(url) }); },
    // Tower Versus on a version mismatch, as in the desktop app: the current copy of Tower, opened again to query ('vs=<match>'). Resolves { ok, reason } (offline, too_soon); on ok the page is replaced.
    refreshGame: function (query) { return call('refreshGame', { query: query === undefined ? '' : String(query) }); },
    // Resolves { ok, status, pong }, as in the desktop app.
    ping: function () { return call('ping'); },
    clearCache: function () { return call('clearCache'); },
    // Resolves { bytes }, as in the desktop app.
    cacheSize: function () { return call('cacheSize'); }
  };

  Object.freeze(app);
  Object.defineProperty(window, 'empanadasApp', { value: app, writable: false, configurable: false });
})();
