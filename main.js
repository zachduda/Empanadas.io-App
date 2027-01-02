'use strict';

// Empanadas.io for the desktop: the main process.
// The screens (shell/, served from app://shell) are the app's own, drawn from the site's JSON API for native apps (lib/api.js) and kept for offline (lib/answers.js). Sign-in happens in the player's browser (lib/signin.js). The games are the site's own, kept on this computer (lib/gamebundle.js) and played from disk in a separate view under the site's address (playGame(), lib/gameprotocol.js).
// Two sessions:
// - default: screens, API and the site's account pages (openSiteWindow()); goes to the network like any browser.
// - persist:play: the games; its https requests are answered by lib/gameprotocol.js and its empanadas.io cookies mirror the default session's (lib/cookiebridge.js) so games save to the signed-in account.

const {
	app, BrowserWindow, WebContentsView, clipboard, ClipboardItem, dialog, ipcMain, Menu, nativeImage, nativeTheme, net, Notification,
	powerMonitor, protocol, safeStorage, screen, shell, session, systemPreferences, Tray
} = require('electron');
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const updater = require('./updater');
const pgp = require('./lib/pgp');

const {
	isAppUrl, isAuthUrl, isSsoUrl, isPopupUrl, isHandoffUrl, isConfirmedUrl,
	isBrowserSignInUrl, isAuthDeepLink, authRedeemUrl, browserUserAgent,
	AUTH_HOSTS
} = require('./lib/urls');
const windowState = require('./lib/windowstate');
const badge = require('./lib/badge');
const background = require('./lib/background');
const jsonfile = require('./lib/jsonfile');
const signin = require('./lib/signin');
const { createMessageNotes, addedIn, isNews } = require('./lib/messagenotes');
const { createApi, ApiError, isPasskeyLink } = require('./lib/api');
const macPasskeys = require('./lib/macpasskeys');
const { createKeyStore } = require('./lib/dmkeys');

function createDeviceBook(file) {
	const keyOf = (account, player) => String(account) + ':' + String(player);
	// Asked for and set with every answer of an open conversation.
	let all = null;
	const book = () => all || (all = jsonfile.read(file, {}) || {});
	return {
		get: (account, player) => book()[keyOf(account, player)] || null,
		set(account, player, value) {
			const key = keyOf(account, player);
			if (key in book() && JSON.stringify(all[key]) === JSON.stringify(value)) return;
			all[key] = value;
			jsonfile.write(file, all);
		},
		players(account) {
			const start = String(account) + ':';
			return Object.keys(book()).filter((key) => key.startsWith(start)).map((key) => key.slice(start.length));
		},
		forgetAccount(account) {
			all = Object.fromEntries(Object.entries(book()).filter(([key]) => !key.startsWith(String(account) + ':')));
			jsonfile.write(file, all);
		}
	};
}
const { createAnswers } = require('./lib/answers');
const { createMessageCache } = require('./lib/dmcache');
const { photoType, photoMoves } = require('./lib/dme2ee');
const { plainWebp } = require('./shell/js/dm_photo');
const { createSearchIndex, searchTerms } = require('./lib/dmsearch');
const { createSealer } = require('./lib/sealedfile');
const gamebundle = require('./lib/gamebundle');
const { createGameHandler } = require('./lib/gameprotocol');
const { createCookieBridge, clearSiteCookies } = require('./lib/cookiebridge');
const { createImageCache } = require('./lib/imagecache');
const { createResources, revisionOfDir } = require('./lib/resources');
const { createServerStatus, PAGE: STATUS_PAGE } = require('./lib/serverstatus');
const routes = require('./lib/routes');
const { createVersusHub } = require('./lib/versushub');
const { createPresence } = require('./lib/presence');
const { toastXml, tagOf, createKept } = require('./lib/toasts');
const { createNotices, wanted, SWITCHES: NOTICE_SWITCHES, DEFAULTS: NOTICE_DEFAULTS } = require('./lib/notices');

const isMac = process.platform === 'darwin';
const isWindows = process.platform === 'win32';

const SITE = 'https://empanadas.io';
const PLAY_PARTITION = 'persist:play';
const SHELL_ORIGIN = 'app://shell';
const SHELL_URL = SHELL_ORIGIN + '/index.html';
const SHELL_ROOT = path.join(__dirname, 'shell');
// Always the app's own copy: it shows while the site's copy is checked.
const LOADING_ORIGIN = 'app://loading';
const LOADING_URL = LOADING_ORIGIN + '/index.html';
const LOADING_ROOT = path.join(__dirname, 'Content', 'Loading');
const SHELL_PRELOAD = path.join(__dirname, 'Content/JS/shell-preload.js');
const GAME_PRELOAD = path.join(__dirname, 'Content/JS/game-preload.js');
const AUTH_PRELOAD = path.join(__dirname, 'Content/JS/auth-preload.js');
const OVERLAY_PRELOAD = path.join(__dirname, 'Content/JS/overlay-preload.js');
const BAR_URL = SHELL_ORIGIN + '/bar.html';
const TOASTS_URL = SHELL_ORIGIN + '/toasts.html';
// shell/app.css .toast max-width, with room for its shadow, and its distance from the bottom.
const TOASTS_WIDTH = 380 + 18 + 24;
const TOASTS_MARGIN = 18;

// shell/app.css --titlebar. A game is laid out below it so its Back button and title stay visible.
const TITLEBAR_HEIGHT = 44;
// In full screen the bar hides; the cursor at the top edge brings it back over the game or screen.
const BAR_REVEAL_EDGE = 2;
const BAR_REVEAL_KEEP = 24;
const BAR_REVEAL_POLL = 50;
const BAR_HIDE_DELAY = 400;
// shell/app.css .bar-view transition.
const BAR_SLIDE = 200;
const GAME_BACKGROUND = '#1e1e91';
const GAME_TITLES = { spin: 'Spin', flappy: 'Flappy', tower: 'Tower', goop: "Goop's Galaxy" };

// Sync interval of the kept games, and how old a copy may be before a game starts without checking for a newer version.
const BUNDLE_RESYNC = 6 * 60 * 60 * 1000;
const BUNDLE_FRESH_FOR_PLAY = 30 * 60 * 1000;
const BUNDLE_RETRY = 60 * 1000;
// A game asking for a fresh copy of itself (Tower Versus on a version mismatch): at most this often, waiting this long for the site.
const GAME_REFRESH_EVERY = 15 * 1000;
const GAME_REFRESH_TIMEOUT = 8000;
const DASHBOARD_POLL = 3 * 60 * 1000;
const RESTORE_SETTLE = 1000;
// How long a link opened while signed out waits for the sign-in.
const LINK_KEEP = 15 * 60 * 1000;
// As often as the Messages screen's inbox, so a notification is never more than this late. An open conversation asks far more often (shell/js/screens/messages.js).
const MESSAGES_POLL = 20 * 1000;
const PRESENCE_POLL = 60 * 1000;
// Away from the computer, in seconds.
const AWAY_AFTER = 5 * 60;
// For notifications only, unless a screen has asked since.
const FRIENDS_FIRST = 15 * 1000;
const FRIENDS_EVERY = 30 * 60 * 1000;
const SCORES_EVERY = 15 * 60 * 1000;
const POSTS_EVERY = 30 * 60 * 1000;

// SHELL_API is the contract between the site-served screens and this main process and preload: bump it whenever the screens need something new of either (an IPC channel or field), and publish the screens to the site's new folder.
// 2: the Messages screen. muteConversation, hideConversation and unreadMessages came later; screens say to update when an older main process doesn't know them.
const SHELL_API = 2;
// How long the loading screen waits for the list and changed files before carrying on with disk (the check finishes in the background for the next launch).
const RESOURCES_WAIT = 6000;
// The check is waited for after that.
const LOADING_MIN = 900;
// Before the app gives up on site screens and shows its own.
const SHELL_READY_WAIT = 15000;

// Standard and secure, so an origin of their own with modules and fetch.
protocol.registerSchemesAsPrivileged([{
	scheme: 'app',
	privileges: { standard: true, secure: true, supportFetchAPI: true, codeCache: true }
}]);

app.commandLine.appendSwitch('disable-webgl');
app.commandLine.appendSwitch('disable-webgl2');

// No window, no GPU process, network service in this process.
const LEAN_BACKGROUND = process.argv.includes(background.LEAN_ARG);
if (LEAN_BACKGROUND) {
	app.disableHardwareAcceleration();
	for (const [name, value] of background.LEAN_SWITCHES) {
		if (value === undefined) app.commandLine.appendSwitch(name);
		else app.commandLine.appendSwitch(name, value);
	}
}

// Older builds set this on every launch and it stays in preferences; macOS adds its own Enter Full Screen once it is gone.
if (isMac) systemPreferences.removeUserDefault('NSFullScreenMenuItemEverywhere');

app.enableSandbox();

const log = (...args) => console.log(...args);

let win = null;
let game = null;
let gameFullscreen = false;
// The window went full screen because the game asked (requestFullscreen), so it leaves with the game.
let gameMadeFullscreen = false;
let barRevealed = false;
let barWatch = null;
let barHideAt = 0;
let barView = null;
let barViewTimer = null;
let toastView = null;
let toastsHeight = 0;
let quitting = false;
let closingForReal = false;
let handingOff = false;
let bg = null;
let backgroundSettings = null;

let play = null;
let api = null;
let answers = null;
let dmCache = null;
let searchIndex = null;
let messageKeys = null;
let deviceBook = null;
let bundle = null;
let images = null;
let bridge = null;
let pendingSignIn = null;
let accountState = null;
let prefs = null;
let playHistory = null;
let userAgent = '';
let notices = null;
let keptNotes = null;
let pendingFriends = 0;
let unreadMessages = 0;
// So each comes off once its conversation is read anywhere or its message deleted.
const messageNotes = createMessageNotes({ thread: (id, opts) => api.thread(id, opts) });
// null until the first answer since signing in.
let lastMessageId = null;
let pendingRoute = null;
let pendingPlay = null;
let pendingPlayQuery = '';
let linkAfterSignIn = null;
// For the welcome screen: 'expired', 'deleted' or 'signed_out'.
let signedOutWhy = null;
let resources = null;
let startup = null;
let loadingState = { phase: 'starting' };
// And the watchdog for site screens that never do.
let shellReady = false;
let readyTimer = null;

const authContents = new WeakSet();
const siteContents = new WeakSet();
const siteWindows = new Set();
let openingAuthWindow = false;

if (process.defaultApp) {
	if (process.argv.length >= 2) {
		app.setAsDefaultProtocolClient('empanadas-io', process.execPath, [path.resolve(process.argv[1])]);
	}
} else {
	app.setAsDefaultProtocolClient('empanadas-io');
}

// The installer's shortcut has the same one, which is what lets Windows show and name the notifications.
if (process.platform === 'win32' && app.isPackaged) {
	app.setAppUserModelId('io.empanadas.app');
	// How Windows finds the app again for a notification clicked after it quit, so never changed.
	app.setToastActivatorCLSID('{8E1D7C52-3B0A-4F6E-9C47-5A2B61F0D9E3}');
}

const gotTheLock = app.requestSingleInstanceLock();

const linkIn = (argv) => (argv || []).find((arg) => typeof arg === 'string' && arg.startsWith('empanadas-io:'));

if (!gotTheLock) {
	app.quit();
} else {
	app.on('second-instance', (_event, commandLine) => {
		const link = linkIn(commandLine);
		if (bg && !link) {
			leaveBackground({ open: true });
			return;
		}
		if (link) handleDeepLink(link);
		else showWindow();
	});
	const first = linkIn(process.argv);
	if (first) app.whenReady().then(() => handleDeepLink(first));
}

app.on('open-url', (event, url) => {
	event.preventDefault();
	if (app.isReady()) handleDeepLink(url);
	else app.whenReady().then(() => handleDeepLink(url));
});

function handleDeepLink(url) {
	if (typeof url !== 'string' || url.length > 2048 || !url.startsWith('empanadas-io:')) return;
	try {
		if (new URL(url).protocol !== 'empanadas-io:') return;
	} catch (err) {
		return;
	}

	// The tray-only process has no window or stores: a full one takes the link.
	if (LEAN_BACKGROUND) {
		if (bg) leaveBackground({ open: true, link: url });
		return;
	}
	if (isPasskeyLink(url)) {
		if (api) api.passkeyLink(url).catch(() => {});
		if (!bg) showWindow();
		return;
	}
	if (signin.isSignInLink(url)) {
		finishSignIn(url);
		return;
	}
	if (isAuthDeepLink(url)) {
		finishBrowserConnect(url);
		return;
	}
	const route = routes.deepLinkRoute(url);
	if (!route) return;
	if (bg) {
		leaveBackground({ open: true, link: url });
		return;
	}
	if (!isSignedIn()) {
		linkAfterSignIn = { route, at: Date.now() };
		showWindow();
		toast('Sign in to open that link.', 'info');
		return;
	}
	goTo(route);
}

function openOutside(url) {
	return shell.openExternal(url).catch((err) => {
		console.warn('[browser] could not open a link: ' + err.message);
		toast("Couldn't open your browser.", 'error');
	});
}

// --- From the web-wrapper app ------------------------------------------------

function migrateFromWebShell() {
	const userData = app.getPath('userData');
	const marker = path.join(userData, 'native-app.json');
	const done = jsonfile.read(marker);
	if (done && done.migrated) return done;

	const from = path.join(userData, 'Local Storage');
	const to = path.join(userData, 'Partitions', 'play', 'Local Storage');
	try {
		if (fs.existsSync(from) && !fs.existsSync(to)) {
			fs.mkdirSync(path.dirname(to), { recursive: true });
			fs.cpSync(from, to, { recursive: true });
		}
	} catch (err) {
		console.warn('[migrate] could not copy the games\' storage: ' + err.message);
	}
	const old = jsonfile.read(path.join(userData, 'offline.json'));
	const result = { migrated: true, at: Date.now(), hadSignIn: !!(old && old.signedIn), firstRun: true };
	jsonfile.write(marker, Object.assign({}, result, { firstRun: false }));
	return result;
}

// The camera only for the app's own screens (pairing QR codes), never the microphone.
const isShellUrl = (url) => typeof url === 'string' && (url === SHELL_ORIGIN || url.startsWith(SHELL_ORIGIN + '/'));
const videoOnly = (types) => Array.isArray(types) && types.length > 0 && types.every((t) => t === 'video');

async function cameraAllowed() {
	if (!isMac) return true;
	try {
		return systemPreferences.getMediaAccessStatus('camera') === 'granted' || await systemPreferences.askForMediaAccess('camera');
	} catch (err) {
		return false;
	}
}

function lockDownPermissions(ses) {
	// Copying only: reading the clipboard is another permission.
	const ALLOWED = new Set(['fullscreen', 'pointerLock', 'clipboard-sanitized-write']);
	const allows = (permission, origin) => ALLOWED.has(permission) && (isAppUrl(origin) || (permission === 'clipboard-sanitized-write' && isShellUrl(origin)));
	ses.setPermissionRequestHandler((contents, permission, callback, details) => {
		const origin = (details && details.requestingUrl) || contents.getURL();
		if (permission === 'media') {
			if (!isShellUrl(origin) || !videoOnly(details && details.mediaTypes)) { callback(false); return; }
			cameraAllowed().then(callback, () => callback(false));
			return;
		}
		callback(allows(permission, origin));
	});
	ses.setPermissionCheckHandler((_contents, permission, origin, details) => {
		if (permission === 'media') return isShellUrl(origin) && !!details && details.mediaType === 'video';
		return allows(permission, origin);
	});
	ses.setDevicePermissionHandler(() => false);
	if (ses.setBluetoothPairingHandler) ses.setBluetoothPairingHandler(() => {});
}

// Google refuses OAuth from a user agent it recognises as an embedded browser. Matters only in site windows' sign-in popups (connecting a provider); app sign-in is in the browser.
function useBrowserUserAgentForAuth(ses) {
	const clean = browserUserAgent(app.userAgentFallback, app.getName());
	const filter = { urls: [...AUTH_HOSTS].map((host) => 'https://' + host + '/*') };
	ses.webRequest.onBeforeSendHeaders(filter, (details, callback) => {
		if (!isAuthUrl(details.url)) {
			callback({ requestHeaders: details.requestHeaders });
			return;
		}
		const headers = Object.assign({}, details.requestHeaders);
		for (const name of Object.keys(headers)) {
			if (name.toLowerCase() === 'user-agent') delete headers[name];
		}
		headers['User-Agent'] = clean;
		callback({ requestHeaders: headers });
	});
}

const CONTENT_TYPES = {
	'.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8',
	'.css': 'text/css; charset=utf-8', '.json': 'application/json', '.svg': 'image/svg+xml', '.png': 'image/png',
	'.gif': 'image/gif', '.webp': 'image/webp', '.woff2': 'font/woff2', '.ico': 'image/x-icon',
	'.wasm': 'application/wasm', '.bin': 'application/octet-stream'
};

const SHELL_CSP = [
	"default-src 'none'", "script-src 'self'", "style-src 'self'", "img-src 'self' data: blob:",
	"font-src 'self'", "connect-src 'self'", "base-uri 'none'", "form-action 'none'", "frame-ancestors 'none'"
].join('; ');

// What opens a HEIC (Content/Photo) and what checks photos for nudity (Content/Safety): workers of their own, which may run WebAssembly and only read their own files.
const WORKER_CSP = "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; connect-src 'self'";

// app://loading/...: the loading screen, only ever the app's own. Pictures come from the cache at /__img?u=.
function decodePath(pathname) {
	let decoded;
	try {
		decoded = decodeURIComponent(pathname);
	} catch (err) {
		return null;
	}
	if (decoded === '/' || decoded === '') decoded = '/index.html';
	if (decoded.includes('\0') || decoded.includes('\\')) return null;
	return decoded;
}

function bundledFile(decoded, ownRoot) {
	const roots = [
		['/fonts/', path.join(__dirname, 'Content', 'Fonts')],
		['/images/', path.join(__dirname, 'Content', 'Images')],
		['/photo/', path.join(__dirname, 'Content', 'Photo')],
		['/safety/', path.join(__dirname, 'Content', 'Safety')],
		['/', ownRoot]
	];
	if (decoded === '/icon.png') return path.join(__dirname, 'icon.png');
	for (const [prefix, root] of roots) {
		if (!decoded.startsWith(prefix)) continue;
		const file = path.normalize(path.join(root, decoded.slice(prefix.length)));
		return file.startsWith(root + path.sep) ? file : null;
	}
	return null;
}

function shellFile(pathname) {
	const decoded = decodePath(pathname);
	if (!decoded) return null;
	const fromSite = resources ? resources.resolve(decoded.slice(1)) : null;
	return fromSite || bundledFile(decoded, SHELL_ROOT);
}

function loadingFile(pathname) {
	const decoded = decodePath(pathname);
	return decoded ? bundledFile(decoded, LOADING_ROOT) : null;
}

async function shellProtocol(request) {
	const url = new URL(request.url);
	if (url.host !== 'shell' && url.host !== 'loading') return new Response('Not found', { status: 404 });

	if (url.host === 'shell' && url.pathname === '/__img') {
		const picture = await images.get(url.searchParams.get('u'));
		if (!picture) return new Response('', { status: 404 });
		return new Response(picture.body, { headers: { 'content-type': picture.type, 'cache-control': 'max-age=600' } });
	}
	if (url.host === 'shell' && url.pathname === '/__photo') {
		const id = url.searchParams.get('m'), nonce = url.searchParams.get('n');
		const picture = url.searchParams.get('k') !== photoPass(id || nonce) ? null
			: await (id ? photoPicture(id) : api.outgoingPhoto(nonce, dmCache.unsent).then((p) => p.picture)).catch(() => null);
		if (!picture) return new Response('', { status: 404 });
		const shown = url.searchParams.has('still') && photoMoves(picture) ? plainWebp(picture) : picture;
		return new Response(shown, { headers: { 'content-type': photoType(shown), 'x-content-type-options': 'nosniff', 'cache-control': 'no-store' } });
	}

	const file = url.host === 'shell' ? shellFile(url.pathname) : loadingFile(url.pathname);
	// A file from the site is kept under its hash.
	const decoded = decodePath(url.pathname) || '';
	const type = file && CONTENT_TYPES[path.extname(decoded).toLowerCase()];
	if (!file || !type) return new Response('Not found', { status: 404 });
	try {
		const body = await fs.promises.readFile(file);
		const headers = { 'content-type': type, 'x-content-type-options': 'nosniff', 'cache-control': 'no-cache' };
		if (type.startsWith('text/html')) headers['content-security-policy'] = SHELL_CSP;
		else if (/^\/(photo|safety)\//.test(decoded)) headers['content-security-policy'] = WORKER_CSP;
		return new Response(body, { headers });
	} catch (err) {
		return new Response('Not found', { status: 404 });
	}
}

function passThrough(request, signal) {
	const init = { bypassCustomProtocolHandlers: true, signal };
	if (request.body) init.duplex = 'half';
	return play.fetch(request, init);
}

// What the site's games read to know they are in the app (dashboard.php sets it for the web-wrapper app): their close buttons then go back to the dashboard, which closes the game here.
function setAppCookie() {
	const cookie = {
		url: SITE + '/', name: 'IUNA', value: '1', path: '/', secure: true, httpOnly: false, sameSite: 'lax',
		expirationDate: Math.floor(Date.now() / 1000) + 2 * 365 * 24 * 60 * 60
	};
	return session.defaultSession.cookies.set(cookie).catch(() => {});
}

function setUpSessions() {
	userAgent = app.userAgentFallback;
	const main = session.defaultSession;
	play = session.fromPartition(PLAY_PARTITION);
	for (const ses of [main, play]) {
		ses.setUserAgent(userAgent);
		lockDownPermissions(ses);
	}
	useBrowserUserAgentForAuth(main);
	main.protocol.handle('app', shellProtocol);

	const userData = app.getPath('userData');
	bundle = gamebundle.createBundle({
		dir: path.join(userData, 'Games'),
		fetch: (url, init) => main.fetch(url, init),
		userAgent: () => userAgent,
		log
	});
	play.protocol.handle('https', createGameHandler({
		bundle,
		passThrough,
		online: () => net.isOnline(),
		log
	}));

	bridge = createCookieBridge(main.cookies, play.cookies, { log });
	bridge.start();
	setAppCookie();

	images = createImageCache({
		dir: path.join(userData, 'Pictures'),
		fetch: (url, init) => main.fetch(url, init),
		userAgent: () => userAgent
	});
	setTimeout(() => images.prune(), 60 * 1000).unref();

	const sealer = createSealer(safeStorage);
	answers = createAnswers(path.join(userData, 'Answers'), { sealer, sealed: ['conversations'] });
	dmCache = createMessageCache(path.join(userData, 'Messages'), sealer);
	searchIndex = createSearchIndex(path.join(userData, 'Messages'), sealer);
	messageKeys = createKeyStore(path.join(userData, 'message-keys.json'), safeStorage);
	deviceBook = createDeviceBook(path.join(userData, 'message-devices.json'));

	// Off when running from source unless asked for, so developers see shell/; EMPANADAS_RESOURCES=off disables it in the installed app too.
	const resourcesSetting = String(process.env.EMPANADAS_RESOURCES || '').toLowerCase();
	resources = createResources({
		dir: path.join(userData, 'Resources'),
		fetch: (url, init) => main.fetch(url, init),
		api: SHELL_API,
		appVersion: app.getVersion(),
		// A set published from older screens under this version doesn't replace this build's.
		bundledRevision: revisionOfDir(path.join(__dirname, 'shell')),
		verify: (statement, signature) => {
			const keys = updater.loadReleaseKeys();
			if (!keys) throw new Error('no release-keys.json');
			pgp.verifyDetached(statement, signature, keys);
		},
		userAgent: () => userAgent,
		enabled: resourcesSetting === 'off' ? false : (app.isPackaged || resourcesSetting === 'on'),
		log
	});
	api = createApi({
		fetch: (url, init) => main.fetch(url, Object.assign({ bypassCustomProtocolHandlers: true }, init)),
		userAgent: () => userAgent,
		onSignedOut: () => markSignedOut('expired'),
		openExternal: (url) => {
			if (!url.startsWith('https://empanadas.io/')) throw new Error('not the site');
			return shell.openExternal(url);
		},
		macPasskeys: macPasskeys.available() ? macPasskeys : null,
		dmKeys: messageKeys,
		deviceBook,
		// An answer landing after sign-out isn't kept.
		searchIndex: {
			add: (...a) => { if (accountState.get().signedIn) searchIndex.add(...a); },
			unreadable: (...a) => { if (accountState.get().signedIn) searchIndex.unreadable(...a); },
			remove: (...a) => searchIndex.remove(...a),
			person: (...a) => { if (accountState.get().signedIn) searchIndex.person(...a); }
		}
	});

	let lastEmit = 0;
	let emitTimer = null;
	bundle.onChange(() => {
		const send = () => {
			emitTimer = null;
			lastEmit = Date.now();
			sendToShell('games', gamesStatus());
		};
		if (emitTimer) return;
		const wait = Math.max(0, 400 - (Date.now() - lastEmit));
		emitTimer = setTimeout(send, wait);
	});
}

function isSignedIn() {
	return !!(accountState && accountState.get().signedIn);
}

function sessionInfo() {
	const state = accountState.get();
	const request = pendingSignIn ? pendingSignIn.get() : null;
	return {
		signedIn: !!state.signedIn,
		username: state.signedIn ? String(state.username || '') : '',
		why: state.signedIn ? null : signedOutWhy,
		signingIn: !!request,
		mode: request ? request.mode : null
	};
}

function notifySession(extra) {
	syncVersusHub();
	sendToShell('session', Object.assign(sessionInfo(), extra || {}));
	buildAppMenu();
	updateQuickPlay();
}

function startSignIn(mode) {
	const request = pendingSignIn.start(mode === 'create' ? 'create' : 'login');
	shell.openExternal(request.url).catch((err) => {
		log('[signin] could not open the browser: ' + err.message);
		sendToShell('signin', { state: 'failed', error: { code: 'browser', message: "Couldn't open your browser. Try again." } });
	});
	notifySession();
	return sessionInfo();
}

function cancelSignIn() {
	pendingSignIn.clear();
	notifySession();
	return sessionInfo();
}

let finishingSignIn = false;

async function finishSignIn(link) {
	const code = signin.signInCode(link);
	const request = pendingSignIn.get();
	showWindow();
	// The same link delivered again after it signed in.
	if (code && !request && isSignedIn()) return;
	if (!code || !request) {
		log('[signin] ignored a sign-in link the app was not waiting for');
		sendToShell('signin', { state: 'failed', error: { code: 'expired', message: 'That sign-in link has expired. Sign in again from here.' } });
		return;
	}
	if (finishingSignIn) return;
	finishingSignIn = true;
	sendToShell('signin', { state: 'finishing' });
	try {
		// The last account's cookies could otherwise ride along.
		await clearSiteCookies(session.defaultSession.cookies);
		const reply = await api.redeemSignIn(code, request.verifier);
		pendingSignIn.clear();
		answers.clear();
		searchIndex.clear();
		lastSiteSearch = null;
		stopBackfill();
		dmCache.clear();
		playHistory.reset();
		forgetNotices();
		accountState.set({ signedIn: true, username: (reply.account && reply.account.username) || '' });
		await setAppCookie();
		await bridge.syncAtoB().catch(() => {});
		runSignedInHandoff();
		scheduleBundleSync(2000);
		presence.check();
		notifySession({ justSignedIn: true });
		sendToShell('signin', { state: 'done' });
		const waiting = linkAfterSignIn;
		linkAfterSignIn = null;
		if (waiting && Date.now() - waiting.at < LINK_KEEP) goTo(waiting.route);
	} catch (err) {
		const error = errorOf(err);
		if (error.code === 'expired') pendingSignIn.clear();
		sendToShell('signin', { state: 'failed', error });
		notifySession();
	} finally {
		finishingSignIn = false;
		if (isMac) app.focus({ steal: true });
	}
}

function runSignedInHandoff() {
	const hidden = new BrowserWindow({
		show: false,
		webPreferences: {
			partition: PLAY_PARTITION,
			preload: AUTH_PRELOAD,
			sandbox: true,
			contextIsolation: true,
			nodeIntegration: false,
			webviewTag: false,
			devTools: false
		}
	});
	const done = () => { if (!hidden.isDestroyed()) hidden.destroy(); };
	const timer = setTimeout(done, 20 * 1000);
	hidden.on('closed', () => clearTimeout(timer));
	const stop = (event, url) => {
		if (!isAppUrl(url) || new URL(url).pathname !== '/v2/auth/js.php') {
			event.preventDefault();
			setImmediate(done);
		}
	};
	hidden.webContents.on('will-navigate', stop);
	hidden.webContents.on('will-redirect', stop);
	hidden.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
	hidden.loadURL(SITE + '/v2/auth/js.php?r=' + encodeURIComponent('/v2/dashboard')).catch(() => done());
}

let signingOut = false;

async function signOut() {
	if (signingOut) return sessionInfo();
	signingOut = true;
	try {
		await closeGame();
		closeSiteWindows();
		await api.signOut();
		await Promise.all([clearSiteCookies(session.defaultSession.cookies), clearSiteCookies(play.cookies)])
			.then(setAppCookie)
			.catch((err) => console.warn('[signout] cookies not cleared: ' + err.message));
		markSignedOut('signed_out');
	} finally {
		signingOut = false;
	}
	return sessionInfo();
}

function markSignedOut(why) {
	if (!accountState.get().signedIn) return;
	accountState.set({ signedIn: false, username: '' });
	signedOutWhy = why;
	answers.clear();
	searchIndex.clear();
	lastSiteSearch = null;
	stopBackfill();
	dmCache.clear();
	playHistory.reset();
	api.forgetToken();
	forgetNotices();
	pendingPlay = null;
	pendingRoute = null;
	closeGame();
	notifySession();
}

// Whoever signs in next starts with none of the last player's.
function forgetNotices() {
	presence.forget();
	pendingFriends = 0;
	unreadMessages = 0;
	lastMessageId = null;
	groupUnread.clear();
	friendsAskedAt = 0;
	scoresAskedAt = 0;
	postAskedAt = 0;
	clearTimeout(friendsTimer);
	friendsTimer = null;
	notices.clear();
	messageNotes.clear();
	for (const key of [...upNotes.keys(), ...inAppNotes.keys()]) closeNote(key);
	keptNotes.clear();
	setBadge(0);
}

function errorOf(err) {
	if (err instanceof ApiError) {
		return Object.assign({ code: err.code, message: err.message }, Number.isInteger(err.status) ? { status: err.status } : {},
			Number.isInteger(err.attemptsLeft) ? { attemptsLeft: err.attemptsLeft } : {}, err.kept ? { kept: true } : {}, err.retryAfter ? { retryAfter: err.retryAfter } : {}, err.who ? { who: err.who } : {});
	}
	return { code: 'unknown', message: (err && err.message) || 'Something went wrong.' };
}

function forShell(body) {
	if (!body || typeof body !== 'object' || Array.isArray(body)) return body;
	const out = Object.assign({}, body);
	delete out.csrf;
	return out;
}

const LOADERS = {
	account: () => api.account(),
	conversations: (params) => api.conversations({ before: params && params.before }),
	messages: (params) => loadThread(params || {}),
	messageSearch: (params) => searchMessages(params || {}),
	dashboard: () => api.dashboard(),
	leaderboard: (params) => api.leaderboard({ friends: params.friends === true }),
	profile: (params) => api.profile(params && params.id),
	search: (params) => api.search(params && params.q, params && params.page),
	feedbackForm: () => api.feedbackForm(),
	savePoints: (params) => api.savePoints(params && params.before),
	announcement: (params) => api.announcement(params || {})
};

// Whose conversations are kept on this computer (lib/dmcache.js); cleared at sign-out.
function keptAccountId() {
	const entry = answers.load('account');
	const id = entry && entry.body && entry.body.account && entry.body.account.id;
	return id ? String(id) : null;
}

// Who the kept messages are to and from is part of what opens them, so it can't wait for the site.
function knowKeptAccount(account) {
	const inbox = answers.load('conversations');
	api.knowAccount(account, inbox && inbox.body && inbox.body.me);
}

// Only the Settings screen loads the account otherwise, and nothing is kept or searched without its id.
async function ownAccountId() {
	if (!keptAccountId() && isSignedIn()) {
		const generation = answers.generation;
		try {
			answers.save('account', await api.account(), generation);
		} catch (err) { /* offline: asked again next time */ }
	}
	return keptAccountId();
}

// Older pages come from this computer when it has them, else the site, kept as they come. After the newest page meets what was kept, edits and deletions among the kept ones are asked for, so older pages are current too.
async function loadThread({ id, before, after, since, around }) {
	const account = await ownAccountId();
	// A page from the middle (search result, quote) isn't kept: what is kept is one unbroken run of the newest.
	if (around) return api.thread(id, { around });
	if (before && account) {
		const page = dmCache.older(account, id, before);
		if (page) {
			knowKeptAccount(account);
			return api.revealCached(id, page);
		}
	}
	const generation = dmCache.generation;
	let recorded = null;
	const keep = account ? (body) => { recorded = dmCache.record(account, id, body, { before, after, since }, generation); } : null;
	const body = await api.thread(id, { before, after, since, keep });
	// Said when opening it cleared that it was marked unread.
	if (Number.isInteger(body.unread)) setUnreadMessages(body.unread);
	if (!before && !after && recorded && recorded.joined && recorded.since) {
		const newest = (Array.isArray(body.messages) ? body.messages : []).reduce((most, m) => Math.max(most, Number(m && m.id) || 0), 0);
		api.thread(id, { after: newest || undefined, since: recorded.since, keep: (b) => dmCache.record(account, id, b, { after: newest, since: recorded.since }, generation) })
			.catch(() => { /* the kept copy is caught up next time */ });
	}
	return body;
}

// The site's answer (what it can read) with this computer's encrypted conversations (lib/dmsearch.js), newest first, a page at a time. Encrypted ones go with the site page they fall in, so pages stay in order; offline, all of them.
// lastSiteSearch is the site's last answer, reused when a search is asked again while encrypted conversations are walked (refresh): only what this computer found since is new.
let lastSiteSearch = null;

async function searchMessages({ q, id, before, refresh }) {
	if (!searchTerms(q)) throw new ApiError('invalid', 'Type something to search for.');
	const account = await ownAccountId();
	if (account) knowKeptAccount(account);
	let site = null;
	let failed = null;
	const asked = JSON.stringify([account, q, id || null, before || null]);
	if (refresh && lastSiteSearch && lastSiteSearch.asked === asked) {
		site = lastSiteSearch.site;
	} else {
		try {
			site = await api.searchMessages(q, { id, before });
			if (!before) lastSiteSearch = { asked, site };
		} catch (err) {
			if (err instanceof ApiError && err.code === 'invalid') throw err;
			failed = err instanceof ApiError && err.code === 'rate_limited' ? new ApiError('rate_limited', "You're searching too quickly. Wait a minute and try again.") : err;
		}
	}
	const raw = id ? String(id).toLowerCase().replace(/-/g, '') : null;
	const encrypted = site && Array.isArray(site.encrypted) ? site.encrypted.map((u) => String(u).toLowerCase().replace(/-/g, '')) : null;
	if (account && encrypted) startBackfill(account, raw ? encrypted.filter((p) => p === raw) : encrypted);
	const floor = site && site.has_more ? Number(site.next) || 0 : 0;
	const local = account ? searchIndex.search(account, q, { player: raw, before: Number(before) || 0, after: floor }) : { results: [], unsearchable: 0 };
	if (failed && !local.results.length) throw failed;
	const seen = new Set();
	const results = [];
	for (const r of (site && Array.isArray(site.results) ? site.results : [])) {
		if (r && r.message && !seen.has(r.message.id)) { seen.add(r.message.id); results.push(r); }
	}
	for (const r of local.results) {
		if (seen.has(r.id)) continue;
		seen.add(r.id);
		results.push({
			with: Object.assign({ id: r.player, username: '', pfp: null }, r.who || {}),
			message: Object.assign({ id: r.id, from_me: r.from_me, text: r.text, sent: r.sent, encrypted: true }, r.sender ? { sender: r.sender, sender_name: r.sender_name } : null),
			local: true
		});
	}
	results.sort((a, b) => b.message.id - a.message.id);
	return {
		terms: site ? site.terms : searchTerms(q),
		results,
		has_more: !!(site && site.has_more),
		next: site ? site.next : null,
		too_short: !!(site && site.too_short),
		offline: !!failed && failed.code !== 'rate_limited',
		slow_down: !!failed && failed.code === 'rate_limited',
		indexing: backfill.queue.length > 0 || backfill.running,
		unsearchable: local.unsearchable
	};
}

// Walked back a page at a time, newest first, so everything this computer can open is searchable; then kept up with newer ones. One page every BACKFILL_PAUSE.
const BACKFILL_PAUSE = 1500;
const backfill = { queue: [], running: false, turn: 0 };

function stopBackfill() {
	backfill.queue = [];
	backfill.running = false;
	backfill.turn++;
}

const idsOf = (body) => (Array.isArray(body.messages) ? body.messages : []).map((m) => Number(m && m.id)).filter((n) => n > 0);

function startBackfill(account, players) {
	for (const p of players) if (/^[0-9a-f]{32}$/.test(p) && !backfill.queue.includes(p)) backfill.queue.push(p);
	if (backfill.running || !backfill.queue.length) return;
	backfill.running = true;
	const turn = ++backfill.turn;
	const step = async () => {
		if (turn !== backfill.turn) return;
		const player = backfill.queue[0];
		if (!player || !accountState.get().signedIn) {
			backfill.running = false;
			return;
		}
		const generation = searchIndex.generation;
		const moved = () => turn !== backfill.turn || searchIndex.generation !== generation;
		try {
			const kept = searchIndex.progress(account, player);
			// Walked before it was noted how far up that reached: once more, as there may be gaps.
			const at = kept.reached ? kept : { before: null, done: false, reached: null };
			// peek: walked to search, not opened, so one taken out of the inbox stays out.
			const body = await api.thread(player, at.done ? { after: at.reached, peek: true } : { before: at.before || undefined, peek: true });
			const ids = idsOf(body);
			if (moved()) {
				/* walked again from the newest */
			} else if (at.done) {
				const newest = Math.max(at.reached, ...ids);
				searchIndex.setProgress(account, player, { before: at.before, done: true, reached: newest });
				if (!body.has_newer || newest === at.reached) backfill.queue.shift();
			} else {
				const oldest = ids.length ? Math.min(...ids) : null;
				const done = !body.has_more || !oldest;
				searchIndex.setProgress(account, player, { before: oldest, done, reached: at.reached || (ids.length ? Math.max(...ids) : null) });
				if (done) backfill.queue.shift();
			}
		} catch (err) {
			if (turn === backfill.turn) backfill.queue.shift();
		}
		const t = setTimeout(step, BACKFILL_PAUSE);
		if (t.unref) t.unref();
	};
	step();
}

async function cachedThread(params) {
	const account = keptAccountId();
	if (!account || !params || !params.id || params.before || params.after) return null;
	const page = dmCache.thread(account, params.id);
	if (!page) return null;
	knowKeptAccount(account);
	try {
		return { ok: true, data: forShell(await api.revealCached(params.id, page)), savedAt: null, fresh: false };
	} catch (err) {
		return null;
	}
}

function keepAs(key, params) {
	if (key === 'profile') return params && params.id ? null : 'profile';
	if (key === 'announcement') return params && !params.id && !params.page ? 'updates' : null;
	if (key === 'conversations') return params && params.before ? null : 'conversations';
	if (key === 'leaderboard') return params && params.friends === true ? 'leaderboard-friends' : key;
	return ['account', 'dashboard'].includes(key) ? key : null;
}

// An encrypted conversation's last message stays unreadable there, as on the site.
function withoutOpenedPreviews(body) {
	if (!body || !Array.isArray(body.conversations)) return body;
	return Object.assign({}, body, {
		conversations: body.conversations.map((c) => (c && c.last && c.last.encrypted)
			? Object.assign({}, c, { last: Object.assign({}, c.last, { preview: '\u{1F512} Encrypted message' }) })
			: c)
	});
}

function cachedScreen(key, params) {
	const kept = keepAs(key, params);
	const entry = kept ? answers.load(kept) : null;
	return entry ? { ok: true, data: forShell(entry.body), savedAt: entry.savedAt, fresh: false } : null;
}

async function loadScreen(key, params) {
	const loader = Object.hasOwn(LOADERS, key) ? LOADERS[key] : null;
	if (!loader) return { ok: false, error: { code: 'invalid', message: 'Unknown screen.' } };
	const generation = answers.generation;
	try {
		const body = await loader(params || {});
		// Signed out or another account in while it was on its way.
		if (generation !== answers.generation) return { ok: false, error: { code: 'signed_out', message: 'Signed out.' } };
		const kept = keepAs(key, params);
		const before = goopOpen();
		if (kept) answers.save(kept, key === 'conversations' ? withoutOpenedPreviews(body) : body, generation);
		if (key === 'dashboard') afterDashboard(body);
		if (before !== goopOpen()) {
			buildAppMenu();
			updateQuickPlay();
		}
		if (key === 'account') afterAccount(body);
		if (key === 'conversations' && !(params && params.before)) afterConversations(body);
		if (key === 'profile' && kept) afterOwnProfile(body);
		if (key === 'leaderboard') afterLeaderboard(body);
		if (key === 'announcement' && kept) afterAnnouncement(body);
		return { ok: true, data: forShell(body), savedAt: Date.now(), fresh: true };
	} catch (err) {
		const cached = key === 'messages' ? await cachedThread(params) : cachedScreen(key, params);
		return Object.assign({ ok: false, error: errorOf(err) }, cached ? { data: cached.data, savedAt: cached.savedAt } : {});
	}
}

// This computer can open more than it could: what it kept, and what search couldn't read, is asked for again.
function readAgain() {
	const account = keptAccountId();
	if (!account) return;
	dmCache.forgetAccount(account);
	searchIndex.rewalk(account);
}

// Deleted on the site, in many conversations: not kept or found on this computer either. ids: none for everything the player sent.
function forgetDeleted(ids) {
	const account = keptAccountId();
	if (!account) return;
	dmCache.forgetAccount(account);
	for (const player of searchIndex.players(account)) {
		if (ids) for (const id of ids) searchIndex.remove(account, player, id);
		else searchIndex.removeMine(account, player);
	}
}

// Photos in conversations, opened here: the Messages screen shows one at an address only it is told, as the site's own windows can ask for app:// pictures too.
const photoSecret = crypto.randomBytes(32);
const photoPass = (id) => crypto.createHmac('sha256', photoSecret).update(String(id)).digest('hex');

const photoAt = (id) => '/__photo?m=' + Number(id) + '&k=' + photoPass(id);
// One not sent yet, by its message's nonce.
const outgoingAt = (nonce) => '/__photo?n=' + encodeURIComponent(nonce) + '&k=' + photoPass(nonce);

const keptPhotos = () => {
	const account = keptAccountId();
	return account ? dmCache.photos(account) : null;
};
const photoPicture = (id) => api.photo(id, keptPhotos());

async function savePhoto(id) {
	const picture = await photoPicture(id);
	const webp = photoType(picture) === 'image/webp';
	const to = await dialog.showSaveDialog(win, {
		defaultPath: path.join(app.getPath('pictures'), 'empanadas-photo-' + Number(id) + (webp ? '.webp' : '.jpg')),
		filters: [webp ? { name: 'WebP', extensions: ['webp'] } : { name: 'JPEG', extensions: ['jpg', 'jpeg'] }]
	});
	if (to.canceled || !to.filePath) return { saved: false };
	try {
		await fs.promises.writeFile(to.filePath, picture);
	} catch (err) {
		throw new ApiError('not_saved', "The photo couldn't be saved there. Try another folder.");
	}
	return { saved: true };
}

// png: as the screen drew it, as nativeImage opens no WebP.
async function copyPhoto(id, png) {
	const picture = nativeImage.createFromBuffer(png instanceof Uint8Array ? Buffer.from(png) : await photoPicture(id));
	if (picture.isEmpty()) throw new ApiError('bad_photo', "This photo can't be copied.");
	await clipboard.write([new ClipboardItem({ 'image/png': new Blob([picture.toPNG()], { type: 'image/png' }) })]);
	return { copied: true };
}

const ACTIONS = {
	addFriend: (p) => api.addFriend(p.id),
	answerFriend: (p) => api.answerFriend(p.id, p.accept === true),
	answerNote: async (p) => answerInApp(p.key, p.index),
	removeFriend: (p) => api.removeFriend(p.id),
	updateBio: (p) => api.updateBio(p.text),
	updateSetting: (p) => api.updateSetting(p.field, p.value),
	sendFeedback: (p) => api.sendFeedback(p),
	restoreSavePoint: (p) => api.restoreSavePoint(p.id),
	claimDaily: () => api.claimDailyReward(),
	claimReward: (p) => api.claimReward(p.id),
	sendMessage: (p) => api.sendMessage(p.id, p.text, p.nonce, p.replyTo, p.plainOk === true),
	reactMessage: (p) => api.reactMessage(p.message, p.emoji, p.id),
	typingMessage: (p) => api.typingMessage(p.id, p.on === true),
	readMessages: (p) => api.readMessages(p.id, p.upTo),
	unreadMessages: (p) => api.unreadMessages(p.id),
	sealHistory: (p) => api.sealHistory(p.id, p.after),
	recoveryState: () => api.recoveryState(),
	setUpRecovery: (p) => api.setUpRecovery(String(p.pin || '')),
	changeRecoveryPin: (p) => api.changeRecoveryPin(p.passkey === true ? { passkey: true } : { pin: String(p.old || '') }, String(p.pin || '')),
	finishBackup: () => api.finishBackup(),
	recoveryOff: () => api.recoveryOff(),
	recoveryCloudOff: () => api.recoveryCloudOff(),
	setUpPasskeyRecovery: () => api.setUpPasskeyRecovery(),
	recoveryPinOff: () => api.recoveryPinOff(),
	openRecovery: (p) => api.openRecovery(String(p.pin || '')),
	addBackupPasskey: (p) => api.addBackupPasskey(p.passkey === true ? { passkey: true } : { pin: String(p.pin || '') }),
	removeBackupPasskey: (p) => api.removeBackupPasskey(String(p.credential || '')),
	openPasskeyRecovery: () => api.openPasskeyRecovery(),
	openCloudRecovery: () => api.openCloudRecovery(),
	passkeyCancel: () => api.passkeyCancel(),
	pairRequest: () => api.pairRequest(),
	pairState: () => api.pairState(),
	pairCancel: () => api.pairCancel(),
	pairFind: (p) => api.pairFind(String(p.code || '')),
	restoreAsk: (p) => api.restoreAsk(p.id),
	restoreCancel: (p) => api.restoreCancel(p.id),
	restoreDecline: (p) => api.restoreDecline(p.id, String(p.device || '')),
	restoreStart: (p) => api.restoreStart(p.id, String(p.device || ''), String(p.code || '')),
	historyStep: async () => {
		const step = await api.historyStep();
		if (step.received) readAgain();
		return step;
	},
	cancelHistory: async () => api.cancelHistory(),
	historyReceived: async () => {
		readAgain();
		return api.historyReceived();
	},
	keptRead: async () => dmCache.kept(),
	keptWrite: async (p) => ({ saved: isSignedIn() && dmCache.keep(p.data) }),
	blockPlayer: (p) => api.blockPlayer(p.id, p.block === true),
	muteConversation: (p) => api.muteConversation(p.id, p.for),
	createGroup: (p) => api.createGroup(p.members, p.name, p.nonce),
	addToGroup: (p) => api.addToGroup(p.id, p.members),
	removeFromGroup: (p) => api.removeFromGroup(p.id, p.member),
	renameGroup: (p) => api.renameGroup(p.id, p.name),
	leaveGroup: (p) => api.leaveGroup(p.id),
	hideConversation: async (p) => {
		const reply = await api.hideConversation(p.id, p.delete === true);
		// Deleted for both: not kept or found on this computer either.
		const account = keptAccountId();
		if (p.delete === true && account) {
			dmCache.forget(account, p.id);
			searchIndex.removeMine(account, p.id);
		}
		return reply;
	},
	messageSettings: async (p) => {
		const reply = await api.messageSettings({ readReceipts: p.readReceipts, typing: p.typing, encrypt: p.encrypt, photoDays: p.photoDays });
		if (reply.deleted) forgetDeleted(reply.messages);
		return reply;
	},
	messageStorage: () => api.messageStorage(),
	clearPhotos: async () => {
		const reply = await api.clearPhotos();
		forgetDeleted(reply.messages);
		return reply;
	},
	eraseMessages: async () => {
		const reply = await api.eraseMessages();
		forgetDeleted();
		return reply;
	},
	messageDevices: () => api.messageDevices(),
	forgetDevice: (p) => api.forgetDevice(String(p.device || '')),
	pairAsks: () => api.pairAsks(),
	forgetMessageKey: () => api.forgetMessageKey(),
	editMessage: (p) => api.editMessage(p.id, p.message, p.text, p.encrypted === true, typeof p.nonce === 'string' ? p.nonce : '', p.plainOk === true),
	deleteMessage: (p) => api.deleteMessage(p.message, p.id),
	openPhoto: async (p) => {
		await photoPicture(p.message);
		return { src: photoAt(p.message) };
	},
	holdPhoto: async (p) => Object.assign({ src: outgoingAt(p.nonce) }, await api.holdPhoto(p.nonce, p.bytes)),
	keepPhoto: async (p) => ({ kept: isSignedIn() && await api.keepPhoto(p.nonce, dmCache.unsent) }),
	unsentPhoto: async (p) => {
		await api.outgoingPhoto(p.nonce, dmCache.unsent);
		return { src: outgoingAt(p.nonce) };
	},
	dropPhoto: async (p) => { api.dropPhoto(p.nonce, dmCache.unsent); },
	sendPhoto: async (p) => {
		const reply = await api.sendPhoto(p.id, p.caption, p.nonce, p.replyTo, dmCache.unsent, keptPhotos());
		return reply.message && reply.message.id ? Object.assign({}, reply, { src: photoAt(reply.message.id) }) : reply;
	},
	savePhoto: (p) => savePhoto(p.message),
	copyPhoto: (p) => copyPhoto(p.message, p.png),
	prepareMessages: () => api.prepareMessages(),
	setEncrypted: (p) => api.setEncrypted(p.id, p.on === true),
	friendCode: (p) => api.friendCode(p.id),
	verifyFriend: (p) => api.verifyFriend(p.id, String(p.code || '')),
	unverifyFriend: (p) => api.unverifyFriend(p.id),
	takeDevices: (p) => api.takeDevices(p.id),
	reportMessage: (p) => api.reportMessage(p.message, p.reason, p.note, p.text),
	deleteAccount: (p) => api.deleteAccount(p.confirmation)
};

async function act(action, params) {
	const run = Object.hasOwn(ACTIONS, action) ? ACTIONS[action] : null;
	if (!run || !params || typeof params !== 'object') return { ok: false, error: { code: 'invalid', message: 'Unknown action.' } };
	try {
		// An open game would save its old progress over the restored one: it closes, and its last save lands, first.
		if (action === 'restoreSavePoint' && (game || startingGame)) {
			await closeGame();
			await wait(RESTORE_SETTLE);
		}
		const account = keptAccountId();
		const reply = await run(params);
		if (action === 'updateSetting' && params.field === 'theme') applyTheme(Number(params.value));
		if (reply && Number.isInteger(reply.unread)) setUnreadMessages(reply.unread);
		if (action === 'claimDaily') closeNote('daily');
		if (action === 'addFriend') notices.friendSettled(params.id, 'outgoing');
		if (action === 'removeFriend') settleFriend(params.id, null);
		if (action === 'answerFriend') settleFriend(params.id, params.accept === true ? 'friends' : null);
		if (action === 'deleteAccount') {
			closeSiteWindows();
			await Promise.all([clearSiteCookies(session.defaultSession.cookies), clearSiteCookies(play.cookies)])
				.then(setAppCookie)
				.catch((err) => console.warn('[delete] cookies not cleared: ' + err.message));
			if (account) {
				messageKeys.forget(account);
				deviceBook.forgetAccount(account);
			}
			markSignedOut('deleted');
		}
		return { ok: true, data: forShell(reply) };
	} catch (err) {
		if (err instanceof ApiError && err.code === 'confirm_identity') openSitePage('confirmIdentity');
		return { ok: false, error: errorOf(err) };
	}
}

function afterAccount(body) {
	const settings = body && body.settings;
	if (settings && Number.isInteger(settings.theme)) applyTheme(settings.theme);
	if (body && body.account && body.account.username) accountState.set({ username: body.account.username });
}

function afterDashboard(body) {
	if (!body) return;
	if (body.account && body.account.username && body.account.username !== accountState.get().username) {
		accountState.set({ username: body.account.username });
	}
	pendingFriends = Math.max(0, Number(body.friends && body.friends.pending) || 0);
	if (body.messages && Number.isInteger(body.messages.unread)) unreadMessages = Math.max(0, body.messages.unread);
	updateBadge();
	if (body.account) notices.begin(body.account.uuid);
	tell(notices.daily(body.daily));
	if (notices.friendsMoved(body.friends) || Date.now() - friendsAskedAt > FRIENDS_EVERY) checkFriendsSoon();
}

// The dashboard only counts requests; the player's own profile says whose they are.
let friendsAskedAt = 0;
let scoresAskedAt = 0;
let postAskedAt = 0;

// Not while the app is starting.
let friendsTimer = null;
function checkFriendsSoon() {
	if (friendsTimer) return;
	friendsTimer = setTimeout(() => {
		friendsTimer = null;
		if (isSignedIn() && !bg && net.isOnline()) checkFriends();
	}, friendsAskedAt ? 0 : FRIENDS_FIRST);
	if (friendsTimer.unref) friendsTimer.unref();
}

async function checkFriends() {
	friendsAskedAt = Date.now();
	const result = await loadScreen('profile', {});
	if (!result.ok) friendsAskedAt = 0;
}

function afterOwnProfile(body) {
	friendsAskedAt = Date.now();
	if (!body || !body.profile || !body.profile.is_self) return;
	notices.begin(body.profile.id);
	tell(notices.friends(body.friends));
}

function afterLeaderboard(body) {
	if (!body || body.scope !== 'friends') return;
	scoresAskedAt = Date.now();
	notices.begin(body.you);
	tell(notices.scores(body));
}

function afterAnnouncement(body) {
	postAskedAt = Date.now();
	tell(notices.post(body));
}

// What the screens haven't asked for lately themselves.
async function checkNews() {
	if (wants('scores') && Date.now() - scoresAskedAt > SCORES_EVERY) {
		scoresAskedAt = Date.now();
		await loadScreen('leaderboard', { friends: true });
	}
	if (wants('posts') && Date.now() - postAskedAt > POSTS_EVERY) {
		postAskedAt = Date.now();
		await loadScreen('announcement', {});
	}
}

const wants = (kind) => wanted(prefs && prefs.get(), kind);

const inFront = () => !!(win && !win.isDestroyed() && win.isFocused());

// A game in front gets a toast, the app's own screens a banner they draw, and anything else the computer's notification.
function tell({ show = [], over = [] }) {
	for (const key of over) closeNote(key);
	for (const notice of show) showNotice(notice);
}

function showNotice(notice) {
	if (notice.about && notice.about.versus && inFront()) showInApp(notice);
	else if (gameInFront()) toast(notice.toast || (notice.kind === 'friends' || notice.kind === 'posts' ? notice.body : notice.title), 'info');
	else if (inFront()) banner(notice);
	else notify(notice);
}

function banner({ key, title, body, route, inApp, picture, about, conversations }) {
	const friend = about && about.friend;
	sendToShell('banner', { key, title, body, route: inApp || route, picture: picture || null, friend: friend ? friend.id : null, conversations: conversations || null });
}

// Tower challenges shown in the app itself, by key, with their answers: over a game in its toasts (shell/js/toasts.js), else a banner.
const inAppNotes = new Map();
const IN_APP_FOR = 30;

function showInApp(notice) {
	const { key, title, body, about } = notice;
	endInApp(key);
	const until = notice.until || Date.now() + 1000 * Math.min(notice.lasts > 0 ? notice.lasts : IN_APP_FOR, IN_APP_FOR);
	const lasts = until - Date.now();
	if (lasts <= 0) return;
	inAppNotes.set(key, { notice: Object.assign({}, notice, { until }), timer: setTimeout(() => endInApp(key), lasts) });
	sendInApp({ key, title, body, lasts, answers: answersTo(about).map(({ text }) => text) });
}

function sendInApp(note) {
	if (gameInFront() && toastView && !toastView.webContents.isDestroyed()) toastView.webContents.send('overlay:note', note);
	else sendToShell('banner', note);
}

function endInApp(key) {
	const entry = inAppNotes.get(key);
	if (!entry) return;
	clearTimeout(entry.timer);
	inAppNotes.delete(key);
	if (toastView && !toastView.webContents.isDestroyed()) toastView.webContents.send('overlay:note', { key, over: true });
	sendToShell('banner', { key, over: true });
}

// index: which answer, -1 to open what it is about, or null when it was only put away.
function answerInApp(key, index) {
	const entry = inAppNotes.get(String(key));
	if (!entry) return;
	endInApp(entry.notice.key);
	const answer = answersTo(entry.notice.about)[index];
	if (answer) answer.run();
	else if (index === -1) openRoute(entry.notice.route);
	if (gameInFront()) game.view.webContents.focus();
}

// A game opened or closed under them.
function moveInApp() {
	for (const { notice } of [...inAppNotes.values()]) {
		endInApp(notice.key);
		showNotice(notice);
	}
}

function settleFriend(id, relation) {
	notices.friendSettled(id, relation);
	closeNote('friend-' + String(id || '').toLowerCase().replace(/-/g, ''));
}

// What a notification can be answered with. Kept as what it is about, so one from before the app quit can be too.
function answersTo(about) {
	if (about && about.friend) return friendAnswers(about.friend);
	if (about && about.versus) return versusAnswers(about.versus);
	if (about && about.message) return [{ text: 'Mark as Read', run: () => readFromNotification(about.message.to, about.message.message) }];
	return [];
}

function friendAnswers(friend) {
	const answer = (accept) => async () => {
		const result = await act('answerFriend', { id: friend.id, accept });
		if (result.ok) {
			refreshDashboard();
			return;
		}
		notify({ title: "Couldn't " + (accept ? 'accept ' : 'decline ') + friend.name + "'s friend request", body: result.error.message + ' Click to open their profile.',
			route: { screen: 'profile', id: String(friend.id).toLowerCase() } });
	};
	return [{ text: 'Accept', run: answer(true) }, { text: 'Decline', run: answer(false) }];
}

function updateBadge() {
	setBadge(pendingFriends + unreadMessages);
}

function setUnreadMessages(count) {
	unreadMessages = Math.max(0, Number(count) || 0);
	updateBadge();
}

// The inbox only counts the devices asking for the player's messages: which they are is asked for while there are any.
let checkingDevices = false;
async function checkDevices(inbox) {
	if (checkingDevices) return;
	checkingDevices = true;
	try {
		const asks = Number(inbox.pairing_waiting) > 0 && wants('devices') ? await api.pairAsks().then((r) => r.asks, () => null) : null;
		if (isSignedIn()) tell(notices.devices(inbox, asks));
	} finally {
		checkingDevices = false;
	}
}

// Each group's unread when last seen.
const groupUnread = new Map();

// The badge, and a notification for a message newer than any shown: sender and words for one conversation, a count for more.
function afterConversations(body) {
	const list = body && Array.isArray(body.conversations) ? body.conversations : null;
	if (!list) return;
	if (Number.isInteger(body.unread)) setUnreadMessages(body.unread);
	messageNotes.retire(list);
	checkDevices(body);
	const incoming = list.filter((c) => c && c.with && c.last && !c.last.from_me && isNews(c, body.me, groupUnread.get(c.with.id)));
	for (const c of list) if (c && c.with && c.group) groupUnread.set(c.with.id, c.marked_unread ? 0 : Number(c.unread) || 0);
	const newest = incoming.reduce((most, c) => Math.max(most, Number(c.last.id) || 0), 0);
	const known = lastMessageId;
	lastMessageId = Math.max(known || 0, newest);
	if (known === null || newest <= known || !wants('messages')) return;
	const fresh = incoming.filter((c) => Number(c.last.id) > known && !c.muted);
	if (!fresh.length) return;
	const conversations = fresh.map((c) => c.with.id);
	const c = fresh[0];
	const name = String(c.with.username || (c.group ? 'a group' : 'A friend'));
	const writer = String(c.last.sender_name || 'Someone');
	const added = !!c.group && addedIn(c) && !!c.marked_unread, behind = !!c.group && !added && !!(c.last.kind || c.last.blocked);
	const many = fresh.length + (fresh.some((f) => f.group) ? ' conversations' : ' friends');
	if (gameInFront()) {
		toast(fresh.length > 1 ? 'New messages from ' + many + '.' : added ? writer + ' added you to ' + name + '.' : 'New message ' + (c.group ? 'in ' : 'from ') + name + '.', 'info');
		return;
	}
	// Never an encrypted conversation's words (as on iPhone), nor any with Message Previews off.
	const words = behind ? (c.marked_unread ? 'You were added to this group.' : 'New messages.') : c.group ? writer + (added ? ' added you to this group.' : ' sent a message.') : !c.last.encrypted && prefs.get().messagePreviews !== false && c.last.preview ? String(c.last.preview) : 'Sent you a message.';
	const from = behind ? null : c.group ? (c.group.members || []).find((m) => m && m.id === c.last.sender) : c.with;
	const notice = fresh.length === 1
		? { kind: 'messages', group: 'dm-' + c.with.id, title: name, body: words, picture: (from && from.pfp) || null, route: { screen: 'messages', id: c.with.id } }
		: { kind: 'messages', group: 'messages', title: 'New Messages', body: 'From ' + many + '.', route: { screen: 'messages' } };
	if (inFront()) {
		banner(Object.assign({ conversations }, notice));
		return;
	}
	const message = Number(c.last.id) || 0;
	messageNotes.add(notify(fresh.length === 1 && !added ? Object.assign({ about: { message: { to: c.with.id, name: c.with.username, message } } }, notice) : notice), fresh);
}

function setBadge(count) {
	try {
		if (isMac || process.platform === 'linux') app.setBadgeCount(count);
		if (isWindows && win && !win.isDestroyed()) {
			const pixels = badge.badgeBitmap(count);
			win.setOverlayIcon(pixels ? nativeImage.createFromBitmap(pixels, { width: badge.SIZE, height: badge.SIZE }) : null,
				pixels ? count + ' unread' : '');
		}
	} catch (err) {
		// Not every desktop has a badge.
	}
}

// Held while up, by key: one collected as garbage no longer answers a click.
const upNotes = new Map();
const NOTES_HELD = 50;
const PICTURE_WAIT = 2000;
let noteCount = 0;

function closeNote(key) {
	endInApp(key);
	sendToShell('banner', { key, over: true });
	const kept = upNotes.get(key);
	if (!kept) return;
	forgetNote(key, kept);
	try { if (kept.note) kept.note.close(); } catch (err) { /* already gone */ }
}

function forgetNote(key, entry) {
	clearTimeout(entry.timer);
	entry.over = true;
	if (upNotes.get(key) !== entry) return;
	upNotes.delete(key);
	if (isWindows) keptNotes.drop(key);
}

async function notePicture(address) {
	const kept = address && images ? await Promise.race([images.get(address), wait(PICTURE_WAIT)]).catch(() => null) : null;
	const picture = kept ? nativeImage.createFromBuffer(kept.body) : null;
	return picture && !picture.isEmpty() ? picture : null;
}

// Windows reads a notification's picture from a file, for as long as it is up.
async function notePictureFile(address, picture) {
	const file = path.join(app.getPath('userData'), 'Pictures', 'note-' + crypto.createHash('sha256').update(address).digest('hex') + '.png');
	await fs.promises.mkdir(path.dirname(file), { recursive: true });
	await fs.promises.writeFile(file, picture.resize({ width: 128, height: 128, quality: 'best' }).toPNG());
	return file;
}

// One said again under the same key replaces the first. picture: an address on the site. about: what it can be answered with on Mac and Windows (answersTo), and for a message, replied to.
// lasts: seconds until it comes off. Returns { close }, or null where notifications can't be shown.
function notify({ key = null, title, body, route = null, group = null, picture = null, about = null, lasts = 0 }) {
	try {
		if (!Notification.isSupported()) return null;
	} catch (err) {
		return null;
	}
	const id = key || 'note-' + process.pid + '-' + (++noteCount);
	closeNote(id);
	const entry = { note: null, timer: null, over: false };
	upNotes.set(id, entry);
	if (upNotes.size > NOTES_HELD) {
		const [oldest, held] = upNotes.entries().next().value;
		clearTimeout(held.timer);
		upNotes.delete(oldest);
	}
	if (lasts > 0) {
		entry.timer = setTimeout(() => closeNote(id), Math.min(lasts * 1000, 2 ** 31 - 1));
		if (entry.timer.unref) entry.timer.unref();
	}
	const show = (icon) => {
		if (entry.over) return;
		try {
			const answers = isMac || isWindows ? answersTo(about) : [];
			const reply = isMac || isWindows ? !!(about && about.message) : false;
			const texts = answers.map(({ text }) => text);
			const note = new Notification(Object.assign({ title, body, silent: false, id }, group ? { groupId: group } : {},
				isWindows ? { toastXml: toastXml({ id, title, body, picture: icon, actions: texts, reply }) } : Object.assign(
					icon ? { icon } : {}, texts.length ? { actions: texts.map((text) => ({ type: 'button', text })) } : {}, reply ? { hasReply: true, replyPlaceholder: 'Message' } : {})));
			entry.note = note;
			const answered = (type, given = {}) => {
				forgetNote(id, entry);
				answerNote({ route, about }, type, given);
			};
			note.on('click', () => answered('click'));
			if (reply) note.on('reply', (details, legacyText) => answered('reply', { reply: details && typeof details.reply === 'string' ? details.reply : legacyText }));
			if (answers.length) note.on('action', (details, legacyIndex) => answered('action', { index: details && Number.isInteger(details.actionIndex) ? details.actionIndex : legacyIndex }));
			// Timed out on Windows, it waits in the notification centre and can still be clicked.
			note.on('close', (details) => { if (!details || details.reason !== 'timedOut') forgetNote(id, entry); });
			note.on('failed', () => forgetNote(id, entry));
			if (isWindows) keptNotes.keep(id, { route, about });
			note.show();
		} catch (err) {
			forgetNote(id, entry);
		}
	};
	if (picture) notePicture(picture).then((found) => (found && isWindows ? notePictureFile(picture, found) : found)).catch(() => null).then(show);
	else show(null);
	return { close: () => { if (upNotes.get(id) === entry) closeNote(id); } };
}

function answerNote({ route, about }, type, { index, reply }) {
	if (type === 'reply' && about && about.message && !bg) replyFromNotification(about.message, reply);
	else if (type === 'action' && !bg && answersTo(about)[index]) answersTo(about)[index].run();
	else openRoute(route);
}

function openRoute(route) {
	if (bg) {
		leaveBackground(Object.assign({ open: true }, route ? { link: routes.linkOf(route) } : {}));
		return;
	}
	showWindow();
	if (route) goTo(route);
}

// Windows' notification centre keeps them after the app quits, and starts it again for one that is clicked or answered.
function answerOldNotes() {
	if (!isWindows) return;
	try {
		Notification.handleActivation(({ type, arguments: args, actionIndex, reply }) => {
			const id = tagOf(args);
			const up = upNotes.get(id);
			if (up && up.note) return;
			const kept = keptNotes.take(id);
			if (kept) answerNote(kept, type, { index: actionIndex, reply });
			else if (type === 'click') openRoute(null);
		});
		// Windows can only reach the app once this has been asked for.
		Notification.isSupported();
	} catch (err) {
		console.warn('[notifications] old ones will not open: ' + err.message);
	}
}

async function readFromNotification(id, upTo) {
	try {
		const read = await api.readMessages(id, upTo || undefined);
		if (read && Number.isInteger(read.unread)) setUnreadMessages(read.unread);
	} catch (err) { /* read next time it opens */ }
	checkMessages();
}

// Sent as the conversation's box sends it, then read. A failure says so and a click opens the conversation.
async function replyFromNotification(reply, text) {
	const words = String(text || '').trim();
	if (!words || !isSignedIn()) return;
	const nonce = crypto.randomBytes(16).toString('hex');
	let failure = null;
	for (let attempt = 0; attempt < 2; attempt++) {
		try {
			await api.sendMessage(reply.to, words, nonce);
			failure = null;
			break;
		} catch (err) {
			failure = err;
			if (!(err instanceof ApiError) || err.code !== 'network') break;
		}
	}
	if (failure) {
		// Back in the conversation's box, to send from there.
		if (!sendToShell('data', { key: 'replyUnsent', result: { id: reply.to, text: words } })) dmCache.keepDraft(reply.to, words);
		notify({ title: 'Your reply to ' + (reply.name || 'them') + " wasn't sent", body: (failure.message || 'Try again.') + ' Click to open the conversation.',
			route: { screen: 'messages', id: reply.to } });
		return;
	}
	await readFromNotification(reply.to, reply.message);
}

// --- Tower Versus ------------------------------------------------------------
// The hub's notes while the app is open: a challenge becomes a notification with Accept and Decline (a click opens it in Tower), taken away when it is called off or runs out.

let versusHub = null;

function syncVersusHub() {
	if (!versusHub) versusHub = createVersusHub({ ticket: () => api.versusHubTicket(), onNote: onVersusNote });
	versusHub.want(isSignedIn() && !bg);
}

function gameInFront() {
	return !!(game && !game.hidden && !game.closing && win && !win.isDestroyed() && win.isFocused());
}

function towerInFront() {
	return gameInFront() && game.name === 'tower';
}

const versusKey = (id) => 'versus-' + id;

function onVersusNote(note) {
	if (note.t === 'invite_cancel' || note.t === 'invite_expired') {
		closeNote(versusKey(note.id));
		return;
	}
	if (!wants('challenges') || towerInFront()) return;
	const notice = { kind: 'challenges', key: versusKey(note.id), group: 'versus', route: versusRoute(note.id) };
	if (note.t === 'invite') {
		const name = note.from.name || 'A friend';
		showNotice(Object.assign(notice, { title: 'Tower Challenge', body: name + ' challenged you to Tower Versus.',
			lasts: note.expires ? note.expires - Date.now() / 1000 : 0, about: { versus: { id: note.id, name } } }));
	} else if (note.t === 'invite_accepted') {
		showNotice(Object.assign(notice, { title: 'Challenge Accepted', body: 'Your Tower Versus match is ready.', about: { versus: { id: note.id, ready: true } } }));
	}
}

const versusRoute = (id) => ({ play: 'tower', query: 'vs=' + id });

function versusAnswers({ id, name, ready }) {
	const open = () => openRoute(versusRoute(id));
	if (ready) return [{ text: 'Play', run: open }];
	const decline = () => api.answerChallenge(id, false).catch((err) => {
		const title = "Couldn't decline " + name + "'s challenge";
		if (inFront()) toast(title + '. ' + errorOf(err).message, 'error');
		else notify({ title, body: errorOf(err).message + ' Click to see it in Tower.', route: versusRoute(id) });
	});
	return [{ text: 'Accept', run: () => api.answerChallenge(id, true).catch(() => {}).then(open) }, { text: 'Decline', run: decline }];
}

let dashboardTimer = null;
let messagesTimer = null;

async function refreshDashboard() {
	syncVersusHub();
	if (!isSignedIn() || bg || !net.isOnline()) return;
	const result = await loadScreen('dashboard');
	sendToShell('data', { key: 'dashboard', result });
	if (result.ok) await checkNews();
}

async function checkMessages() {
	if (!isSignedIn() || bg || !net.isOnline()) return;
	const result = await loadScreen('conversations');
	if (result.ok) sendToShell('data', { key: 'conversations', result });
}

function isHere() {
	return isSignedIn() && !bg && net.isOnline() && !!win && !win.isDestroyed() && win.isVisible() && !win.isMinimized()
		&& powerMonitor.getSystemIdleTime() < AWAY_AFTER;
}

const presence = createPresence({ isHere, markSeen: () => api.markSeen() });

function startDashboardPoll() {
	if (dashboardTimer) return;
	syncVersusHub();
	dashboardTimer = setInterval(refreshDashboard, DASHBOARD_POLL);
	if (dashboardTimer.unref) dashboardTimer.unref();

	messagesTimer = setInterval(checkMessages, MESSAGES_POLL);
	if (messagesTimer.unref) messagesTimer.unref();
	setTimeout(checkMessages, 8000).unref?.();

	const presenceTimer = setInterval(presence.check, PRESENCE_POLL);
	if (presenceTimer.unref) presenceTimer.unref();
	setTimeout(presence.check, 4000).unref?.();
}

function gamesStatus() {
	const status = bundle.status();
	return Object.assign(status, { history: playHistory ? playHistory.get() : {}, online: net.isOnline(), playing: game ? game.name : null });
}

let bundleTimer = null;

function scheduleBundleSync(delay) {
	if (bundleTimer) clearTimeout(bundleTimer);
	bundleTimer = setTimeout(() => {
		bundleTimer = null;
		if (net.isOnline() && !bg) bundle.sync();
	}, delay);
	if (bundleTimer.unref) bundleTimer.unref();
}

function startBundleSchedule() {
	const status = bundle.status();
	if (Date.now() - status.syncedAt > BUNDLE_RESYNC || !status.complete) scheduleBundleSync(3000);
	const timer = setInterval(() => {
		if (Date.now() - bundle.status().syncedAt > BUNDLE_RESYNC) scheduleBundleSync(0);
	}, 30 * 60 * 1000);
	if (timer.unref) timer.unref();
}

function withTimeout(promise, ms) {
	let timer;
	return Promise.race([
		promise,
		new Promise((resolve) => { timer = setTimeout(() => resolve(null), ms); })
	]).finally(() => clearTimeout(timer));
}

// 0 is Auto (the display's own rate).
const FRAME_RATES = [0, 30, 60, 120];

const LOW_POWER_FPS = 30;

function gameLowPower() {
	return !!prefs && prefs.get().lowPower === true;
}

// Low Power Mode caps games at 30 FPS, as on iOS.
function gameFrameRate() {
	const value = prefs ? prefs.get().frameRate : 0;
	const chosen = FRAME_RATES.includes(value) ? value : 0;
	if (!gameLowPower()) return chosen;
	return chosen === 0 ? LOW_POWER_FPS : Math.min(chosen, LOW_POWER_FPS);
}

function displayRefreshRate() {
	const display = win && !win.isDestroyed() ? screen.getDisplayMatching(win.getBounds()) : screen.getPrimaryDisplay();
	return Math.round(display.displayFrequency) || 60;
}

// View > Zoom applies to the screens and the views over a game (same origin), so the title bar is this tall.
function shellZoom() {
	return win && !win.isDestroyed() ? win.webContents.getZoomFactor() || 1 : 1;
}

function barHeight() {
	return Math.round(TITLEBAR_HEIGHT * shellZoom());
}

function layoutGame() {
	if (!game || !win || win.isDestroyed()) return;
	const [width, height] = win.getContentSize();
	const bar = barHeight();
	const full = gameFullscreen || win.isFullScreen();
	if (barView) barView.setBounds({ x: 0, y: 0, width, height: bar });
	if (toastView) {
		const top = full && !barRevealed ? 0 : bar;
		const toastsWidth = Math.min(width, Math.round(TOASTS_WIDTH * shellZoom()));
		const toastsTall = toastsHeight ? Math.min(Math.max(0, height - top), Math.round((toastsHeight + TOASTS_MARGIN) * shellZoom())) : 0;
		toastView.setBounds({ x: Math.round((width - toastsWidth) / 2), y: height - toastsTall, width: toastsWidth, height: toastsTall });
		toastView.setVisible(toastsTall > 0 && !game.hidden && !game.closing);
	}
	if (full) {
		// The bar slides in over the game (barView), so the game never moves or resizes for it.
		game.view.setBounds({ x: 0, y: 0, width, height });
		return;
	}
	game.view.setBounds({ x: 0, y: bar, width, height: Math.max(0, height - bar) });
}

function zoomShell(delta) {
	if (!win || win.isDestroyed()) return;
	const contents = win.webContents;
	contents.setZoomLevel(delta === 0 ? 0 : Math.max(-3, Math.min(3, contents.getZoomLevel() + delta)));
	if (isWindows) win.setTitleBarOverlay(titleBarOverlay());
	layoutGame();
}

function setBarRevealed(value) {
	if (barRevealed === value) return;
	barRevealed = value;
	sendToShell('window', { barRevealed: value });
	syncBarView();
	layoutGame();
}

function syncBarView() {
	if (barState().revealed) showBarView();
	else hideBarView();
}

// The shell's own bar is under the game's view, so over a game in full screen the bar is a view of its own (shell/bar.html) above it.
function barState() {
	return { revealed: barRevealed && !!game && !game.hidden && !game.closing, game: gameState() };
}

function showBarView() {
	if (!win || win.isDestroyed()) return;
	clearTimeout(barViewTimer);
	if (!barView) barView = overlayView(BAR_URL);
	win.contentView.addChildView(barView);
	layoutGame();
	barView.setVisible(true);
	sendBarState();
}

function hideBarView() {
	if (!barView) return;
	sendBarState();
	clearTimeout(barViewTimer);
	barViewTimer = setTimeout(() => {
		if (!barView || barState().revealed) return;
		barView.setVisible(false);
		if (game && !game.hidden && win && !win.isDestroyed() && win.isFocused() && barView.webContents.isFocused()) game.view.webContents.focus();
	}, BAR_SLIDE);
}

function overlayView(url) {
	const view = new WebContentsView({
		webPreferences: {
			preload: OVERLAY_PRELOAD,
			sandbox: true,
			contextIsolation: true,
			nodeIntegration: false,
			nodeIntegrationInSubFrames: false,
			webviewTag: false,
			webSecurity: true,
			allowRunningInsecureContent: false,
			experimentalFeatures: false,
			spellcheck: false,
			devTools: !app.isPackaged
		}
	});
	view.setBackgroundColor('#00000000');
	const contents = view.webContents;
	contents.on('will-navigate', (event) => event.preventDefault());
	contents.on('will-attach-webview', (event) => event.preventDefault());
	contents.setWindowOpenHandler(() => ({ action: 'deny' }));
	contents.loadURL(url).catch(() => {});
	return view;
}

function removeOverlay(view) {
	if (!view) return;
	if (win && !win.isDestroyed()) win.contentView.removeChildView(view);
	if (!view.webContents.isDestroyed()) view.webContents.close();
}

function destroyOverlays() {
	clearTimeout(barViewTimer);
	removeOverlay(barView);
	removeOverlay(toastView);
	barView = null;
	toastView = null;
	toastsHeight = 0;
}

// The screens' toasts are under a game's view, so while one is up they show in a view of their own over it (shell/toasts.html).
function toast(message, kind) {
	if (game && !game.hidden && !game.closing && toastView && !toastView.webContents.isDestroyed()) {
		toastView.webContents.send('overlay:toast', { message, kind });
	} else {
		sendToShell('toast', { message, kind });
	}
}

function sendBarState() {
	if (barView && !barView.webContents.isDestroyed()) barView.webContents.send('overlay:bar', barState());
}

function watchBar() {
	if (!barWatch) barWatch = setInterval(checkBar, BAR_REVEAL_POLL);
}

function unwatchBar() {
	clearInterval(barWatch);
	barWatch = null;
	barHideAt = 0;
	setBarRevealed(false);
}

function checkBar() {
	if (!win || win.isDestroyed() || !win.isFullScreen()) return unwatchBar();
	const b = win.getContentBounds();
	const p = screen.getCursorScreenPoint();
	const inside = p.x >= b.x && p.x < b.x + b.width && p.y >= b.y && p.y < b.y + b.height;
	const y = p.y - b.y;
	if (!barRevealed) {
		if (inside && y <= BAR_REVEAL_EDGE) setBarRevealed(true);
		return;
	}
	if (inside && y < barHeight() + BAR_REVEAL_KEEP) {
		barHideAt = 0;
	} else if (!barHideAt) {
		barHideAt = Date.now() + BAR_HIDE_DELAY;
	} else if (Date.now() >= barHideAt) {
		barHideAt = 0;
		setBarRevealed(false);
	}
}

function gameState() {
	return game ? { name: game.name, title: GAME_TITLES[game.name], hidden: !!game.hidden, fullscreen: gameFullscreen } : null;
}

function sendGameState() {
	sendToShell('game', gameState());
	syncBarView();
}

function gameUrl(name, query) {
	return SITE + gamebundle.GAMES[name] + (query ? '?' + query : '');
}

// query: what to open the game to (routes.gameQuery), as Tower Versus's match.
// The start under way, if any: the newest Play wins, and closing or signing out calls it off.
let startingGame = null;

function cancelStart() {
	if (!startingGame) return;
	startingGame = null;
	sendGameState();
}

// Play from outside the screens (menus, links, notifications): why it couldn't is said here.
function launchGame(name, query) {
	return playGame(name, query).then((result) => {
		if (result && !result.ok && result.error) toast(result.error.message, 'error');
		return result;
	});
}

async function playGame(name, query) {
	if (!Object.prototype.hasOwnProperty.call(gamebundle.GAMES, name)) return { ok: false };
	query = routes.gameQuery(name, query);
	showWindow();
	if (!isSignedIn()) return { ok: false, error: { code: 'signed_out', message: 'Sign in to play.' } };
	if (!win) return { ok: false };
	if (!shellReady) {
		pendingPlay = name;
		pendingPlayQuery = query;
		return { ok: true, pending: true };
	}
	if (game && game.name === name && !game.closing) {
		cancelStart();
		if (query && !game.view.webContents.getURL().endsWith(gamebundle.GAMES[name] + '?' + query)) {
			game.view.webContents.loadURL(gameUrl(name, query)).catch(() => {});
		}
		showGame();
		return { ok: true };
	}
	const start = { name };
	startingGame = start;
	try {
		const result = await startGame(name, query, () => startingGame === start);
		if (!result.ok && startingGame === start) sendGameState();
		return result;
	} finally {
		if (startingGame === start) startingGame = null;
	}
}

async function startGame(name, query, wanted) {
	const replaced = { ok: true, replaced: true };
	const online = net.isOnline();
	// Before the open game is closed for it.
	if (!online && !bundle.gameReady(name)) {
		return { ok: false, error: { code: 'offline', message: GAME_TITLES[name] + " hasn't been downloaded yet. Connect to the internet to play it the first time." } };
	}
	if (game) await endGame();
	if (!wanted()) return replaced;
	closeStatusPage();

	// A copy more than a while old is checked with the site first (almost always a page of "no").
	const kept = bundle.status();
	if (online && Date.now() - kept.syncedAt > BUNDLE_FRESH_FOR_PLAY && Date.now() - kept.triedAt > BUNDLE_RETRY) {
		sendToShell('game', { name, title: GAME_TITLES[name], loading: true });
		await withTimeout(bundle.sync(), 6000);
	}
	await withTimeout(bridge.syncAtoB().catch(() => {}), 3000);
	if (!wanted()) return replaced;
	if (!win || win.isDestroyed()) return { ok: false };

	const view = new WebContentsView({
		webPreferences: {
			partition: PLAY_PARTITION,
			preload: GAME_PRELOAD,
			additionalArguments: ['--empanadas-fps=' + gameFrameRate(), '--empanadas-lowpower=' + (gameLowPower() ? 1 : 0)],
			sandbox: true,
			contextIsolation: true,
			nodeIntegration: false,
			nodeIntegrationInSubFrames: false,
			webviewTag: false,
			webSecurity: true,
			allowRunningInsecureContent: false,
			experimentalFeatures: false,
			spellcheck: false,
			devTools: !app.isPackaged
		}
	});
	view.setBackgroundColor(GAME_BACKGROUND);
	game = { name, view, closing: false, hidden: false };
	guardGame(view.webContents);
	win.contentView.addChildView(view);
	toastView = overlayView(TOASTS_URL);
	toastView.webContents.once('did-finish-load', moveInApp);
	toastView.setVisible(false);
	win.contentView.addChildView(toastView);
	layoutGame();
	view.webContents.loadURL(gameUrl(name, query)).catch(() => {});
	view.webContents.focus();

	playHistory.set({ [name]: Date.now() });
	updateQuickPlay();
	sendGameState();
	sendToShell('games', gamesStatus());
	return { ok: true };
}

// A game's link to one of the app's own screens (Report a Problem, a profile) shows that screen with a way back to the game.
function hideGame() {
	if (!game || game.hidden) return;
	game.hidden = true;
	game.view.setVisible(false);
	layoutGame();
	if (win && !win.isDestroyed()) win.webContents.focus();
	sendGameState();
}

function showGame() {
	if (!game) return;
	game.hidden = false;
	game.view.setVisible(true);
	layoutGame();
	game.view.webContents.focus();
	sendGameState();
}

// Tower Versus found its page older than the match server: bring the local copy up to date and open it again on the match.
async function refreshGame(query) {
	if (!game || game.closing) return { ok: false };
	const g = game;
	if (!net.isOnline()) return { ok: false, reason: 'offline' };
	if (Date.now() - (g.refreshedAt || 0) < GAME_REFRESH_EVERY) return { ok: false, reason: 'too_soon' };
	g.refreshedAt = Date.now();
	query = routes.gameQuery(g.name, query);
	if (bundle.syncing) await withTimeout(bundle.syncing.catch(() => {}), GAME_REFRESH_TIMEOUT);
	const synced = (await withTimeout(bundle.sync(), GAME_REFRESH_TIMEOUT)) !== null;
	await play.clearStorageData({ origin: SITE, storages: ['serviceworkers'] }).catch(() => {});
	if (game !== g || g.closing || g.view.webContents.isDestroyed()) return { ok: false };
	g.view.webContents.loadURL(gameUrl(g.name, query)).catch(() => {});
	return { ok: true, synced };
}

function closeGame() {
	cancelStart();
	return endGame();
}

function endGame() {
	if (!game) return Promise.resolve();
	if (!game.closing) game.closing = finishGame(game);
	return game.closing;
}

async function finishGame(g) {
	g.closing = true;
	destroyOverlays();
	if (gameMadeFullscreen && win && !win.isDestroyed() && win.isFullScreen()) win.setFullScreen(false);
	gameMadeFullscreen = false;
	const contents = g.view.webContents;
	// Lets it save on the way out (pagehide and unload handlers run), as closing a tab would.
	if (!contents.isDestroyed()) {
		await withTimeout(contents.loadURL('about:blank').catch(() => {}), 2500);
	}
	if (win && !win.isDestroyed()) win.contentView.removeChildView(g.view);
	if (!contents.isDestroyed()) contents.close();
	if (game === g) game = null;
	gameFullscreen = false;
	sendGameState();
	moveInApp();
	sendToShell('games', gamesStatus());
	updater.resume();
	if (win && !win.isDestroyed()) win.webContents.focus();
	setTimeout(async () => {
		if (!isSignedIn() || !win || win.isDestroyed()) return;
		sendToShell('data', { key: 'dashboard', result: await loadScreen('dashboard') });
	}, 1500);
}

function guardGame(contents) {
	const guard = (event, url, isMainFrame) => {
		if (!isMainFrame) {
			if (!/^https:\/\//i.test(url)) event.preventDefault();
			return;
		}
		const other = routes.gameOfUrl(url);
		if (other) {
			if (game && game.view.webContents === contents && game.name !== other) {
				game.name = other;
				sendGameState();
			}
			return;
		}
		event.preventDefault();
		if (routes.isGameExitUrl(url)) {
			closeGame();
		} else if (isAppUrl(url)) {
			followSiteLink(url);
		} else if (/^https:\/\//i.test(url)) {
			openOutside(url);
		}
	};
	const mainFrame = (event, positional) =>
		typeof event.isMainFrame === 'boolean' ? event.isMainFrame : positional !== false;
	contents.on('will-navigate', (event, url, _inPlace, isMainFrame) => guard(event, url, mainFrame(event, isMainFrame)));
	contents.on('will-redirect', (event, url, _inPlace, isMainFrame) => guard(event, url, mainFrame(event, isMainFrame)));
	contents.setWindowOpenHandler(({ url }) => {
		if (isAppUrl(url)) followSiteLink(url);
		else if (/^https:\/\//i.test(url)) openOutside(url);
		return { action: 'deny' };
	});
	contents.on('did-fail-load', (_event, code, description, url, isMainFrame) => {
		if (!isMainFrame || code === -3 || !game || game.view.webContents !== contents) return;
		if (!routes.gameOfUrl(url)) return;
		const title = GAME_TITLES[game.name];
		console.warn('[game] ' + game.name + ' could not be loaded: ' + description);
		closeGame().then(() => toast(net.isOnline() ? title + " couldn't be loaded. Try again in a moment." : title + " isn't downloaded yet. Connect to the internet to play it.", 'error'));
	});
	let stuck = null;
	let stoppedByPlayer = false;
	contents.on('render-process-gone', (_event, details) => {
		if (stuck) stuck.abort();
		if (!details || details.reason === 'clean-exit') return;
		console.warn('[game] the game went away: ' + details.reason);
		closeGame().then(() => {
			if (!stoppedByPlayer) toast('The game stopped unexpectedly. Your progress up to the last save is safe.', 'error');
		});
	});
	contents.on('responsive', () => { if (stuck) stuck.abort(); });
	contents.on('unresponsive', async () => {
		if (stuck || !win || win.isDestroyed()) return;
		const asked = stuck = new AbortController();
		const { response } = await dialog.showMessageBox(win, {
			type: 'warning', title: 'Empanadas.io', message: 'The game is not responding.',
			detail: 'You can wait for it, or close it. Your progress up to the last save is safe.',
			buttons: ['Wait', 'Close Game'], defaultId: 0, cancelId: 0, signal: asked.signal
		});
		stuck = null;
		if (response === 1 && !asked.signal.aborted && game && game.view.webContents === contents) {
			stoppedByPlayer = true;
			contents.forcefullyCrashRenderer();
		}
	});
	contents.on('enter-html-full-screen', () => {
		gameFullscreen = true;
		if (win && !win.isDestroyed() && !win.isFullScreen()) {
			gameMadeFullscreen = true;
			win.setFullScreen(true);
		}
		layoutGame();
		sendGameState();
	});
	contents.on('leave-html-full-screen', () => {
		gameFullscreen = false;
		if (gameMadeFullscreen && win && !win.isDestroyed() && win.isFullScreen()) win.setFullScreen(false);
		gameMadeFullscreen = false;
		layoutGame();
		sendGameState();
	});
	contents.on('before-input-event', (event, input) => {
		if (input.type === 'keyDown' && (input.meta || input.control) && !input.alt && !input.shift &&
			String(input.key).toLowerCase() === 'w') {
			event.preventDefault();
			closeGame();
		}
	});
}

// The app's own screen when it has one, the site's account pages in a separate window, anything else in the browser.
function followSiteLink(url) {
	const route = routes.siteRoute(url);
	if (route) {
		goTo(route);
		return;
	}
	const pathname = new URL(url).pathname;
	// A link someone sent can't sign the player out.
	if (SIGN_OUT_PAGE.test(pathname)) return;
	if (pathname.startsWith('/v2/')) openSiteWindow(url);
	else openOutside(url);
}

function goTo(route) {
	if (!route) return;
	closeStatusPage();
	if (route.play) {
		launchGame(route.play, route.query);
		return;
	}
	showWindow();
	if (game && !game.hidden) hideGame();
	if (!shellReady || !sendToShell('route', route)) pendingRoute = route;
}

// --- The site's own pages ---------------------------------------------------

const SIGN_OUT_PAGE = /^\/v2\/auth\/logout(\.php)?$/;

const SITE_PAGES = {
	account: '/v2/account',
	picture: '/v2/update_pfp',
	twoFactor: '/v2/account_2fa',
	verifyEmail: '/v2/verify_email',
	// Lands on ?confirmed=app once done, which guardSite() takes as the cue to close the window.
	confirmIdentity: '/v2/auth/confirm?next=' + encodeURIComponent('/v2/account?confirmed=app')
};

// The computer's own settings for this app's notifications.
const NOTIFICATION_SETTINGS = { darwin: 'x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=io.empanadas.app', win32: 'ms-settings:notifications' }[process.platform];

const EXTERNAL = {
	website: SITE + '/',
	privacy: SITE + '/privacy.html',
	terms: SITE + '/terms.html',
	source: 'https://github.com/zachduda/Empanadas.io-App',
	updates: SITE + '/updates',
	status: STATUS_PAGE
};

function siteWindowOptions() {
	return {
		width: 1080,
		height: 780,
		minWidth: 600,
		minHeight: 480,
		title: 'Empanadas.io',
		backgroundColor: GAME_BACKGROUND,
		autoHideMenuBar: true,
		show: false,
		webPreferences: {
			preload: AUTH_PRELOAD,
			sandbox: true,
			contextIsolation: true,
			nodeIntegration: false,
			nodeIntegrationInSubFrames: false,
			webviewTag: false,
			webSecurity: true,
			allowRunningInsecureContent: false,
			experimentalFeatures: false,
			devTools: !app.isPackaged,
			zoomFactor: 1.0
		},
		icon: path.join(__dirname, 'icon.png')
	};
}

function closeSiteWindows() {
	for (const w of [...siteWindows]) if (!w.isDestroyed()) w.close();
}

function openSiteWindow(url) {
	if (!isAppUrl(url)) return;
	if (!net.isOnline()) {
		toast("You're offline. Connect to the internet to open this page.", 'error');
		return;
	}
	for (const w of siteWindows) {
		if (!w.isDestroyed()) {
			w.loadURL(url).catch(() => {});
			w.show();
			w.focus();
			return;
		}
	}
	const w = new BrowserWindow(siteWindowOptions());
	siteWindows.add(w);
	siteContents.add(w.webContents);
	w.once('ready-to-show', () => w.show());
	setTimeout(() => { if (!w.isDestroyed() && !w.isVisible()) w.show(); }, 2000);
	w.on('closed', () => {
		siteWindows.delete(w);
		sendToShell('refresh', { reason: 'site-window' });
	});
	w.webContents.on('context-menu', (_event, params) => popupTextMenu(w, params));
	let asking = false;
	w.webContents.on('did-fail-load', async (_event, code, description, failed, isMainFrame) => {
		if (!isMainFrame || code === -3 || asking || w.isDestroyed()) return;
		console.warn('[site] a page could not be loaded: ' + description);
		asking = true;
		w.show();
		const { response } = await dialog.showMessageBox(w, {
			type: 'warning', title: 'Empanadas.io', message: "This page couldn't be loaded.",
			detail: net.isOnline() ? 'Try again in a moment.' : "You're offline. Connect to the internet, then try again.",
			buttons: ['Try Again', 'Close'], defaultId: 0, cancelId: 1
		});
		asking = false;
		if (w.isDestroyed()) return;
		if (response === 0) w.loadURL(failed).catch(() => {});
		else w.close();
	});
	w.webContents.on('did-navigate', (_event, url) => {
		if (isAppUrl(url) && SIGN_OUT_PAGE.test(new URL(url).pathname)) {
			setImmediate(() => { if (!w.isDestroyed()) w.close(); });
			Promise.all([clearSiteCookies(session.defaultSession.cookies), clearSiteCookies(play.cookies)])
				.then(() => setAppCookie()).then(() => markSignedOut('signed_out'));
		}
	});
	w.loadURL(url).catch(() => {});
}

function openSitePage(name) {
	if (!Object.prototype.hasOwnProperty.call(SITE_PAGES, name)) return false;
	openSiteWindow(SITE + SITE_PAGES[name]);
	return true;
}

function siteWindowOf(contents) {
	const w = BrowserWindow.fromWebContents(contents);
	if (w && siteWindows.has(w)) return w;
	if (w && w.getParentWindow() && siteWindows.has(w.getParentWindow())) return w.getParentWindow();
	return null;
}

const BROWSER_CONNECT_TTL = 10 * 60 * 1000;
let browserConnectAt = 0;

function startBrowserConnect(url) {
	browserConnectAt = Date.now();
	openOutside(url);
}

function finishBrowserConnect(link) {
	const url = authRedeemUrl(link);
	if (!url) return;
	if (!browserConnectAt || Date.now() - browserConnectAt > BROWSER_CONNECT_TTL) {
		console.warn('[auth] ignored a sign-in link the app was not waiting for');
		return;
	}
	browserConnectAt = 0;
	closeAuthWindows();
	openSiteWindow(url);
}

// --- Server status ------------------------------------------------------------

const STATUS_PARTITION = 'statuspage';
// The status page and the site's two legal pages, public and needing nothing of the app, kept apart the same way.
const SHEET_PAGES = {
	status: { url: STATUS_PAGE, title: 'Server Status' },
	privacy: { url: EXTERNAL.privacy, title: 'Privacy Policy' },
	terms: { url: EXTERNAL.terms, title: 'Terms of Service' }
};
// Shown however far it got after this long: a slow picture shouldn't keep a spinner over the page.
const STATUS_REVEAL_AFTER = 1500;

const serverStatus = createServerStatus({ fetch: (url, options) => net.fetch(url, options) });

// What the sheet is painted while the page loads, so it opens in the page's colour.
const statusPageColors = {};
let statusPage = null;

// Injected into every page so it looks like an app screen. Class names are Statuspage's markup; a missing one changes nothing.
const STATUS_PAGE_CSS = [
	// Subscribe to Updates (some sign-ups go to other sites) and the Powered by line. The logo stays.
	'.updates-dropdown-container, .show-updates-dropdown, #show-updates-dropdown,',
	'.powered-by, a[href*="atlassian.com"] { display: none !important; }',
	'.masthead a, .logo-container a { pointer-events: none !important; cursor: default !important; }',
	'body { -webkit-user-select: none !important; user-select: none !important; }',
	'input, textarea { -webkit-user-select: auto !important; user-select: auto !important; }',
	'body, body *:not(i):not([class*="icon"]) {',
	'  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI Variable Text", "Segoe UI", system-ui, sans-serif !important;',
	'}'
].join('\n');

// No navbar or footer: the sheet has its own title bar.
const LEGAL_PAGE_CSS = '#nav, footer { display: none !important; }';
const LEGAL_PATHS = new Set(['/privacy', '/privacy.html', '/terms', '/terms.html']);

// The body's, or the document's if see-through, or white.
const STATUS_PAGE_BACKGROUND = `(function () {
	var parts = [document.body, document.documentElement].filter(Boolean)
		.map(function (el) { return getComputedStyle(el).backgroundColor; });
	for (var i = 0; i < parts.length; i++) {
		var m = /^rgba?\\(([^)]+)\\)$/.exec(parts[i] || '');
		if (!m) continue;
		var v = m[1].split(/[ ,\\/]+/).filter(Boolean).map(Number);
		if (v.length < 3 || (v.length > 3 && v[3] === 0)) continue;
		return 'rgb(' + Math.round(v[0]) + ', ' + Math.round(v[1]) + ', ' + Math.round(v[2]) + ')';
	}
	return 'rgb(255, 255, 255)';
})()`;

// By place in the history, not canGoBack(), which skips pages Chromium decides weren't asked for (a page that redirected itself).
function statusPageBackIndex() {
	if (!statusPage || statusPage.view.webContents.isDestroyed()) return -1;
	const history = statusPage.view.webContents.navigationHistory;
	return history.getActiveIndex() - 1;
}

function statusPageState() {
	if (!statusPage) return { open: false };
	return {
		open: true,
		hasContent: statusPage.hasContent,
		canGoBack: statusPageBackIndex() >= 0,
		error: statusPage.error,
		background: statusPageColors[statusPage.kind] || null,
		kind: statusPage.kind,
		title: SHEET_PAGES[statusPage.kind].title
	};
}

function sendStatusPage() {
	sendToShell('statuspage', statusPageState());
}

function openStatusPage(name) {
	const kind = Object.prototype.hasOwnProperty.call(SHEET_PAGES, name) ? name : 'status';
	if (!win || win.isDestroyed() || !showingShell()) return statusPageState();
	if (statusPage) return statusPageState();
	const view = new WebContentsView({
		webPreferences: {
			partition: STATUS_PARTITION,
			sandbox: true,
			contextIsolation: true,
			nodeIntegration: false,
			nodeIntegrationInSubFrames: false,
			webviewTag: false,
			webSecurity: true,
			allowRunningInsecureContent: false,
			experimentalFeatures: false,
			spellcheck: false,
			devTools: !app.isPackaged
		}
	});
	view.setVisible(false);
	const color = statusPageColors[kind];
	view.setBackgroundColor(color ? cssToHex(color) : '#ffffff');
	statusPage = { kind, url: SHEET_PAGES[kind].url, view, host: null, bounds: null, hasContent: false, error: null, revealTimer: null };
	guardStatusPage(view.webContents);
	win.contentView.addChildView(view);
	loadStatusPage();
	return statusPageState();
}

function loadStatusPage() {
	if (!statusPage) return;
	statusPage.error = null;
	statusPage.view.webContents.loadURL(statusPage.url).catch(() => {});
	sendStatusPage();
}

function reloadStatusPage() {
	if (!statusPage) return false;
	const contents = statusPage.view.webContents;
	if (!contents.getURL() || contents.getURL() === 'about:blank') loadStatusPage();
	else {
		statusPage.error = null;
		contents.reload();
		sendStatusPage();
	}
	return true;
}

function statusPageBack() {
	const index = statusPageBackIndex();
	if (index < 0) return false;
	statusPage.view.webContents.navigationHistory.goToIndex(index);
	return true;
}

function closeStatusPage() {
	if (!statusPage) return false;
	const s = statusPage;
	statusPage = null;
	clearTimeout(s.revealTimer);
	if (win && !win.isDestroyed()) {
		win.contentView.removeChildView(s.view);
		win.webContents.focus();
	}
	if (!s.view.webContents.isDestroyed()) s.view.webContents.close();
	sendStatusPage();
	return true;
}

// In the screens' CSS pixels (null while not on screen). The view stays inside the window whatever the screens say.
function layoutStatusPage(rect) {
	if (!statusPage || !win || win.isDestroyed()) return false;
	if (!rect || typeof rect !== 'object') {
		statusPage.bounds = null;
	} else {
		const zoom = win.webContents.getZoomFactor() || 1;
		const [width, height] = win.getContentSize();
		const num = (v) => (Number.isFinite(Number(v)) ? Number(v) * zoom : 0);
		const x = Math.max(0, Math.min(width, Math.round(num(rect.x))));
		const y = Math.max(0, Math.min(height, Math.round(num(rect.y))));
		statusPage.bounds = {
			x, y,
			width: Math.max(0, Math.min(width - x, Math.round(num(rect.width)))),
			height: Math.max(0, Math.min(height - y, Math.round(num(rect.height))))
		};
	}
	showStatusPageIfReady();
	return true;
}

// Shown once the sheet has a place and the page has drawn; hidden while an error shows instead.
function showStatusPageIfReady() {
	if (!statusPage) return;
	const { view, bounds, hasContent, error } = statusPage;
	const show = !!bounds && bounds.width > 0 && bounds.height > 0 && hasContent && !error;
	if (bounds) view.setBounds(bounds);
	view.setVisible(show);
}

async function revealStatusPage(contents) {
	if (!statusPage || statusPage.view.webContents !== contents || contents.isDestroyed()) return;
	try {
		const color = await contents.executeJavaScript(STATUS_PAGE_BACKGROUND, false);
		if (typeof color === 'string' && /^rgb\(\d{1,3}, \d{1,3}, \d{1,3}\)$/.test(color)) {
			statusPageColors[statusPage.kind] = color;
			if (statusPage && !contents.isDestroyed()) statusPage.view.setBackgroundColor(cssToHex(color));
		}
	} catch (err) {
		// Not drawn far enough to say: the last colour stands.
	}
	if (!statusPage || statusPage.view.webContents !== contents) return;
	statusPage.hasContent = true;
	showStatusPageIfReady();
	sendStatusPage();
}

function cssToHex(color) {
	const parts = String(color).match(/\d+/g) || [];
	if (parts.length < 3) return '#ffffff';
	return '#' + parts.slice(0, 3).map((n) => Math.max(0, Math.min(255, Number(n))).toString(16).padStart(2, '0')).join('');
}

function guardStatusPage(contents) {
	const pageHost = new URL(statusPage.url).hostname;
	// The status page's own pages, over https. Before it has drawn anything, wherever its first load redirects (nothing can have been clicked yet).
	const allows = (url) => {
		let target;
		try {
			target = new URL(url);
		} catch (err) {
			return false;
		}
		if (target.protocol !== 'https:') return false;
		if (!statusPage || !statusPage.host) return true;
		if (statusPage.kind !== 'status') {
			// The legal pages never leave each other; anything else goes to the browser.
			return target.hostname === pageHost && LEGAL_PATHS.has(target.pathname.replace(/\/+$/, '') || '/');
		}
		return target.hostname === statusPage.host || target.hostname === pageHost;
	};
	const elsewhere = (url) => {
		if (/^https:\/\//i.test(url)) openOutside(url);
	};
	const mainFrame = (event, positional) =>
		typeof event.isMainFrame === 'boolean' ? event.isMainFrame : positional !== false;
	const guard = (event, url, isMainFrame) => {
		if (!isMainFrame) {
			// Embedded chart or captcha: https and the like only.
			if (!/^(https|about|blob|data):/i.test(url)) event.preventDefault();
			return;
		}
		if (/^about:/i.test(url) || allows(url)) return;
		event.preventDefault();
		elsewhere(url);
	};
	contents.on('will-navigate', (event, url, _inPlace, isMainFrame) => guard(event, url, mainFrame(event, isMainFrame)));
	contents.on('will-redirect', (event, url, _inPlace, isMainFrame) => guard(event, url, mainFrame(event, isMainFrame)));
	// A target="_blank" link is followed here if it is the status page's, otherwise in the browser. Never a window of its own.
	contents.setWindowOpenHandler(({ url }) => {
		if (statusPage && statusPage.host && allows(url)) contents.loadURL(url).catch(() => {});
		else elsewhere(url);
		return { action: 'deny' };
	});
	contents.on('will-attach-webview', (event) => event.preventDefault());
	contents.session.setPermissionRequestHandler((_wc, _permission, callback) => callback(false));
	contents.setVisualZoomLevelLimits(1, 1).catch(() => {});

	contents.on('did-start-navigation', (details) => {
		if (!statusPage || (details && details.isMainFrame === false) || (details && details.isSameDocument)) return;
		statusPage.error = null;
	});
	contents.on('did-navigate', (_event, url) => {
		if (!statusPage) return;
		if (!statusPage.host) {
			try {
				statusPage.host = new URL(url).hostname;
			} catch (err) {
				// Not a page: nothing to settle on.
			}
		}
		clearTimeout(statusPage.revealTimer);
		statusPage.revealTimer = setTimeout(() => revealStatusPage(contents), STATUS_REVEAL_AFTER);
		sendStatusPage();
	});
	contents.on('did-navigate-in-page', () => sendStatusPage());
	contents.on('dom-ready', () => {
		if (!statusPage) return;
		contents.insertCSS(statusPage.kind === 'status' ? STATUS_PAGE_CSS : LEGAL_PAGE_CSS, { cssOrigin: 'user' }).catch(() => {});
	});
	contents.on('did-finish-load', () => {
		if (!statusPage) return;
		clearTimeout(statusPage.revealTimer);
		revealStatusPage(contents);
	});
	contents.on('did-fail-load', (_event, code, description, _url, isMainFrame) => {
		// -3: given up for another navigation (or one refused above).
		if (!isMainFrame || code === -3 || !statusPage || statusPage.view.webContents !== contents) return;
		statusPage.error = { offline: !net.isOnline(), message: String(description || '') };
		showStatusPageIfReady();
		sendStatusPage();
	});
	contents.on('render-process-gone', () => {
		if (statusPage && statusPage.view.webContents === contents) reloadStatusPage();
	});
	contents.on('before-input-event', (event, input) => {
		if (input.type !== 'keyDown') return;
		const key = String(input.key).toLowerCase();
		const command = (input.meta || input.control) && !input.alt;
		if ((key === 'escape' && !command && !input.alt) || (command && !input.shift && key === 'w')) {
			event.preventDefault();
			closeStatusPage();
		} else if ((command && key === '[') || (input.alt && !input.meta && !input.control && key === 'arrowleft')) {
			event.preventDefault();
			statusPageBack();
		} else if (command && key === 'r') {
			event.preventDefault();
			reloadStatusPage();
		}
	});
}

function authWindowOptions() {
	return {
		width: 520,
		height: 720,
		minWidth: 400,
		minHeight: 480,
		title: 'Sign in',
		backgroundColor: '#ffffff',
		show: false,
		autoHideMenuBar: true,
		minimizable: false,
		maximizable: false,
		fullscreenable: false,
		webPreferences: {
			preload: AUTH_PRELOAD,
			sandbox: true,
			contextIsolation: true,
			nodeIntegration: false,
			nodeIntegrationInSubFrames: false,
			webviewTag: false,
			webSecurity: true,
			allowRunningInsecureContent: false,
			experimentalFeatures: false,
			devTools: false
		}
	};
}

function decorateAuthWindow(child) {
	authContents.add(child.webContents);
	if (child.setMenu) child.setMenu(null);
	const reveal = () => {
		if (!child.isDestroyed() && !child.isVisible()) child.show();
	};
	child.once('ready-to-show', reveal);
	setTimeout(reveal, 1500);
	child.setTitle('Sign in');
	child.on('page-title-updated', (event) => event.preventDefault());
}

function isSignInPopupRequest(url, disposition) {
	return isAuthUrl(url) || (isAppUrl(url) && disposition === 'new-window');
}

function closePopup(popupContents) {
	const popup = BrowserWindow.fromWebContents(popupContents);
	setImmediate(() => { if (popup && !popup.isDestroyed()) popup.close(); });
}

function closeAuthWindows() {
	for (const w of BrowserWindow.getAllWindows()) {
		if (!w.isDestroyed() && authContents.has(w.webContents)) w.close();
	}
}

function hasPage(contents) {
	const url = contents.getURL();
	return url !== '' && url !== 'about:blank';
}

let authWindow = null;

function openAuthWindow(url, parent) {
	if (authWindow && !authWindow.isDestroyed()) {
		authWindow.loadURL(url).catch(() => {});
		authWindow.focus();
		return;
	}
	const options = authWindowOptions();
	if (parent && !parent.isDestroyed()) options.parent = parent;
	authWindow = new BrowserWindow(options);
	decorateAuthWindow(authWindow);
	authWindow.on('closed', () => { authWindow = null; });
	authWindow.loadURL(url).catch(() => {});
}

// A sign-in popup finished on a page that belongs in the site window (account page after linking GitHub) or one of the app's own screens.
function handOff(popupContents, url) {
	const parent = siteWindowOf(popupContents);
	const route = routes.siteRoute(url);
	if (route && route.screen === 'home') {
		if (parent && !parent.isDestroyed()) parent.close();
		goTo(route);
	} else if (parent && !parent.isDestroyed()) {
		parent.loadURL(url).catch(() => {});
		parent.focus();
	} else {
		openSiteWindow(url);
	}
	closePopup(popupContents);
}

function guardSite(contents) {
	const guard = (event, url, isRedirect, isMainFrame) => {
		if (isMainFrame && isBrowserSignInUrl(url)) {
			event.preventDefault();
			startBrowserConnect(url);
			if (authContents.has(contents)) closePopup(contents);
			return;
		}

		if (authContents.has(contents)) {
			if (!isPopupUrl(url)) {
				event.preventDefault();
				if (isMainFrame && /^https:\/\//i.test(url)) {
					openOutside(url);
					if (!hasPage(contents)) closePopup(contents);
				}
				return;
			}
			if (isMainFrame && isHandoffUrl(url)) {
				event.preventDefault();
				handOff(contents, url);
			}
			return;
		}

		if (isAppUrl(url)) {
			if (!isMainFrame) return;
			if (isConfirmedUrl(url)) {
				event.preventDefault();
				const w = siteWindowOf(contents);
				if (w && !w.isDestroyed()) setImmediate(() => w.close());
				toast("Thanks, that's you. Choose Delete Account again.", 'success');
				return;
			}
			// A site page with its own app screen (dashboard after verifying the address, a profile) closes the window and shows that screen.
			const route = routes.siteRoute(url);
			if (route && !/^\/v2\/account(\/|\/index\.php)?$/.test(new URL(url).pathname)) {
				event.preventDefault();
				const w = siteWindowOf(contents);
				if (w && !w.isDestroyed()) setImmediate(() => w.close());
				goTo(route);
				return;
			}
			if (/^\/v2\/login(\.php)?$/.test(new URL(url).pathname)) {
				event.preventDefault();
				const w = siteWindowOf(contents);
				if (w && !w.isDestroyed()) setImmediate(() => w.close());
				api.isSignedIn().then((still) => { if (still === false) markSignedOut('expired'); });
			}
			return;
		}
		event.preventDefault();
		if (!isMainFrame) return;

		if (isRedirect && isAuthUrl(url)) {
			openAuthWindow(url, siteWindowOf(contents));
		} else if (/^https:\/\//i.test(url) && !isSsoUrl(url)) {
			openOutside(url);
		}
	};

	const mainFrame = (event, positional) =>
		typeof event.isMainFrame === 'boolean' ? event.isMainFrame : positional !== false;
	contents.on('will-navigate', (event, url, _isInPlace, isMainFrame) =>
		guard(event, url, false, mainFrame(event, isMainFrame)));
	contents.on('will-redirect', (event, url, _isInPlace, isMainFrame) =>
		guard(event, url, true, mainFrame(event, isMainFrame)));

	contents.setWindowOpenHandler(({ url, disposition }) => {
		// Only the site itself raises a sign-in window; a popup can't raise another.
		const fromSite = isAppUrl(contents.getURL()) && !authContents.has(contents);

		if (fromSite && isBrowserSignInUrl(url)) {
			startBrowserConnect(url);
			return { action: 'deny' };
		}
		if (fromSite && isSignInPopupRequest(url, disposition)) {
			openingAuthWindow = true;
			setImmediate(() => { openingAuthWindow = false; });
			return {
				action: 'allow',
				outlivesOpener: false,
				overrideBrowserWindowOptions: authWindowOptions()
			};
		}
		if (fromSite && isAppUrl(url)) {
			followSiteLink(url);
		} else if (/^https:\/\//i.test(url) && !isAppUrl(url)) {
			openOutside(url);
		}
		return { action: 'deny' };
	});
	contents.on('did-create-window', (child) => decorateAuthWindow(child));
}

// Anything that is none of the app's (there should be nothing) can go nowhere.
app.on('web-contents-created', (_event, contents) => {
	if (openingAuthWindow) {
		openingAuthWindow = false;
		authContents.add(contents);
	}
	contents.on('will-attach-webview', (event) => event.preventDefault());

	// Decided after this event, once the creator has attached the contents (siteContents or guardGame()).
	setImmediate(() => {
		if (contents.isDestroyed()) return;
		if (siteContents.has(contents) || authContents.has(contents)) {
			guardSite(contents);
		} else if (win && !win.isDestroyed() && contents === win.webContents) {
			guardShell(contents);
		}
	});
});

// Links to the site go through followSiteLink(), anything else to the browser.
function guardShell(contents) {
	// A link in a message can be http as well as https, as on the website and iPhone; the browser opens it, never this window.
	const guard = (event, url) => {
		if (url.startsWith(SHELL_ORIGIN + '/')) return;
		event.preventDefault();
		if (isAppUrl(url)) followSiteLink(url);
		else if (/^https?:\/\//i.test(url)) openOutside(url);
	};
	contents.on('will-navigate', guard);
	contents.on('will-redirect', guard);
	contents.setWindowOpenHandler(({ url }) => {
		if (isAppUrl(url)) followSiteLink(url);
		else if (/^https?:\/\//i.test(url)) openOutside(url);
		return { action: 'deny' };
	});
}

const WINDOW_STATE_FILE = () => path.join(app.getPath('userData'), 'window-state.json');

function titleBarOverlay() {
	const dark = nativeTheme.shouldUseDarkColors;
	return { color: dark ? '#000000' : '#f2f2f7', symbolColor: dark ? '#ffffff' : '#1c1c1e', height: barHeight() };
}

function windowBackground() {
	return MICA ? CLEAR : nativeTheme.shouldUseDarkColors ? '#000000' : '#f2f2f7';
}

// Content/Loading/loading.css --bg, also under the Windows caption buttons.
const LOADING_BACKGROUND = '#1e1e91';

// Windows 11 from 22H2 on puts Mica behind the window, seen through the sidebar as vibrancy is on a Mac (shell/app.css .material).
const MICA = isWindows && Number(os.release().split('.')[2]) >= 22621;
const CLEAR = '#00000000';

function loadingTitleBarOverlay() {
	return { color: LOADING_BACKGROUND, symbolColor: '#ffffff', height: TITLEBAR_HEIGHT };
}

function showingShell() {
	return !!win && !win.isDestroyed() && !win.webContents.isLoading() && win.webContents.getURL().startsWith(SHELL_ORIGIN + '/');
}

function sendToShell(channel, payload) {
	if (!showingShell()) return false;
	win.webContents.send('native:' + channel, payload);
	return true;
}

// --- The loading screen -------------------------------------------------------
// What the window shows at launch while the screens' files are checked against the site's (lib/resources.js). Told how the check goes ('native:loading'); screens load once it is done or RESOURCES_WAIT passes.

function setLoading(state) {
	loadingState = Object.assign({}, state);
	if (win && !win.isDestroyed() && win.webContents.getURL().startsWith(LOADING_ORIGIN + '/')) {
		win.webContents.send('native:loading', loadingState);
	}
}

function startupCheck() {
	if (!startup) {
		startup = (async () => {
			const began = Date.now();
			let result = null;
			if (resources.status().enabled) {
				setLoading({ phase: 'checking' });
				const check = resources.check((p) => setLoading(p));
				result = await Promise.race([check, wait(RESOURCES_WAIT).then(() => null)]);
			}
			if (!result) {
				setLoading({ phase: resources.status().enabled ? 'slow' : 'done' });
			} else if (result.status === 'failed' && !net.isOnline()) {
				setLoading({ phase: 'offline' });
			} else {
				setLoading({ phase: 'done', status: result.status });
			}
			resources.begin();
			await wait(Math.max(0, LOADING_MIN - (Date.now() - began)));
		})().catch((err) => {
			console.warn('[resources] ' + err.message);
			resources.begin();
		});
	}
	return startup;
}

async function loadShell(target) {
	if (!target || target.isDestroyed()) return;
	if (target.webContents.getURL().startsWith(LOADING_ORIGIN + '/')) {
		setLoading({ phase: 'leaving' });
		await wait(280);
		if (target.isDestroyed()) return;
	}
	if (isWindows) target.setTitleBarOverlay(titleBarOverlay());
	if (!isMac) target.setBackgroundColor(windowBackground());
	shellReady = false;
	clearTimeout(readyTimer);
	const fromSite = resources.begin();
	if (fromSite) {
		// Site screens that never say they are up (bad deploy, missing file): the app's own, and that set is never tried again.
		readyTimer = setTimeout(() => {
			if (shellReady || target.isDestroyed() || target !== win) return;
			if (resources.markBad(fromSite)) target.loadURL(SHELL_URL).catch(() => {});
		}, SHELL_READY_WAIT);
	}
	target.loadURL(SHELL_URL).catch(() => {});
}

// What was asked for before the screens were up.
function openPending() {
	if (pendingRoute) {
		const route = pendingRoute;
		pendingRoute = null;
		goTo(route);
	}
	if (pendingPlay) {
		const name = pendingPlay;
		const query = pendingPlayQuery;
		pendingPlay = null;
		pendingPlayQuery = '';
		launchGame(name, query);
	}
}

function wait(ms) {
	return new Promise((resolve) => setTimeout(resolve, ms));
}

function showWindow() {
	if (bg) return;
	if (!win || win.isDestroyed()) {
		if (app.isReady()) createShellWindow();
		return;
	}
	if (win.isMinimized()) win.restore();
	win.show();
	win.focus();
}

// Right-click on text: spelling suggestions, then the usual.
function popupTextMenu(target, params) {
	const contents = target.webContents;
	const items = [];
	if (params.isEditable && params.misspelledWord) {
		for (const word of params.dictionarySuggestions.slice(0, 5)) items.push({ label: word, click: () => contents.replaceMisspelling(word) });
		if (!params.dictionarySuggestions.length) items.push({ label: 'No Suggestions', enabled: false });
		items.push({ label: 'Add to Dictionary', click: () => contents.session.addWordToSpellCheckerDictionary(params.misspelledWord) }, { type: 'separator' });
	}
	if (params.isEditable) {
		items.push({ role: 'cut', enabled: params.editFlags.canCut }, { role: 'copy', enabled: params.editFlags.canCopy },
			{ role: 'paste', enabled: params.editFlags.canPaste }, { role: 'selectAll' });
	} else if (params.selectionText.trim()) {
		items.push({ role: 'copy' });
	}
	if (items.length) Menu.buildFromTemplate(items).popup({ window: target });
}

function createShellWindow({ playOnLoad } = {}) {
	if (playOnLoad) pendingPlay = playOnLoad;
	const firstLoad = !startup;
	const placed = windowState.place(
		windowState.load(WINDOW_STATE_FILE()),
		screen.getAllDisplays().map((d) => d.workArea),
		screen.getPrimaryDisplay().workArea,
		{ width: 1180, height: 780, minWidth: 880, minHeight: 580 });

	const options = {
		width: placed.width,
		height: placed.height,
		x: placed.x,
		y: placed.y,
		minWidth: placed.minWidth,
		minHeight: placed.minHeight,
		title: 'Empanadas.io',
		show: false,
		backgroundColor: firstLoad && !MICA ? LOADING_BACKGROUND : windowBackground(),
		icon: path.join(__dirname, 'icon.png'),
		webPreferences: {
			preload: SHELL_PRELOAD,
			sandbox: true,
			contextIsolation: true,
			nodeIntegration: false,
			nodeIntegrationInSubFrames: false,
			webviewTag: false,
			webSecurity: true,
			allowRunningInsecureContent: false,
			experimentalFeatures: false,
			spellcheck: true,
			devTools: !app.isPackaged
		}
	};
	if (isMac) {
		// The system's title bar buttons inset into the app's title bar, and the translucent sidebar material Finder and Mail use.
		Object.assign(options, {
			titleBarStyle: 'hiddenInset',
			trafficLightPosition: { x: 16, y: 15 },
			vibrancy: 'sidebar',
			visualEffectState: 'followWindow',
			backgroundColor: '#00000000'
		});
	} else if (isWindows) {
		// System minimize, maximize and close (with Snap Layouts) drawn over the app's title bar.
		Object.assign(options, { titleBarStyle: 'hidden', titleBarOverlay: firstLoad ? loadingTitleBarOverlay() : titleBarOverlay() },
			MICA ? { backgroundMaterial: 'mica' } : {});
	} else {
		options.autoHideMenuBar = true;
	}

	win = new BrowserWindow(options);
	const self = win;
	if (placed.maximized) win.maximize();
	if (isWindows) updateBadge();

	win.once('ready-to-show', () => { if (!self.isDestroyed()) self.show(); });
	setTimeout(() => { if (!self.isDestroyed() && !self.isVisible() && !bg) self.show(); }, 3000);

	win.on('close', (event) => {
		if (self.isDestroyed()) return;
		if (handingOff) {
			event.preventDefault();
			return;
		}
		windowState.save(WINDOW_STATE_FILE(), Object.assign({}, self.getNormalBounds(), { maximized: self.isMaximized() }));
		if (game && !closingForReal) {
			event.preventDefault();
			if (shouldKeepSpinning()) {
				handOffToBackground();
				return;
			}
			closeGame().finally(() => {
				closingForReal = true;
				if (!self.isDestroyed()) self.close();
				if (quitting) app.quit();
			});
		}
	});
	win.on('closed', () => {
		if (win === self) {
			win = null;
			destroyOverlays();
			closeStatusPage();
			shellReady = false;
			cancelStart();
		}
		closingForReal = false;
	});

	const relayout = () => { layoutGame(); };
	win.on('resize', relayout);
	win.on('enter-full-screen', () => { watchBar(); relayout(); sendToShell('window', { fullscreen: true }); });
	win.on('leave-full-screen', () => {
		// Leaving with Escape or the window's button takes the game out of its own full screen too.
		if (gameFullscreen && game && !game.view.webContents.isDestroyed()) {
			game.view.webContents.executeJavaScript('document.fullscreenElement && document.exitFullscreen()', true).catch(() => {});
		}
		gameFullscreen = false;
		gameMadeFullscreen = false;
		unwatchBar();
		relayout();
		sendToShell('window', { fullscreen: false });
		sendGameState();
	});
	win.on('focus', () => {
		sendToShell('window', { focused: true });
		presence.check();
	});
	win.on('blur', () => sendToShell('window', { focused: false }));
	// The mouse's back button. Pages (the status sheet, a game) take it themselves.
	win.on('app-command', (_event, command) => {
		if (command === 'browser-backward' && !gameUp() && !statusPage) sendToShell('back', {});
	});

	win.webContents.on('context-menu', (_event, params) => popupTextMenu(self, params));
	// Or a mouse's back button returns to the loading page and stays there.
	win.webContents.on('did-navigate', () => self.webContents.navigationHistory.clear());
	win.webContents.on('did-finish-load', () => {
		// A status page from before has no sheet around it any more.
		closeStatusPage();
		// The screens' zoom is only known once they are up.
		if (isWindows && self.webContents.getURL().startsWith(SHELL_ORIGIN + '/')) self.setTitleBarOverlay(titleBarOverlay());
	});
	win.webContents.on('render-process-gone', (_event, details) => {
		if (!details || details.reason === 'clean-exit' || self.isDestroyed()) return;
		console.warn('[window] the app\'s page went away: ' + details.reason);
		// Site screens that crash before they are up are not tried again.
		if (!shellReady && resources.status().serving) resources.markBad();
		loadShell(self);
	});

	if (firstLoad) {
		win.loadURL(LOADING_URL).catch(() => {});
		startupCheck().then(() => loadShell(self));
	} else {
		startup.then(() => loadShell(self));
	}
	return win;
}

function applyTheme(value) {
	const source = ['system', 'light', 'dark'][value] || 'system';
	if (nativeTheme.themeSource !== source) nativeTheme.themeSource = source;
	if (prefs && prefs.get().theme !== value) prefs.set({ theme: value });
}

// --- Keep Spinning When Closed ---------------------------------------------
// lib/background.js has the rules; this is the Electron half: hand-over from the game, save requests, tray and process priority.

const OPEN_SPIN_ARG = '--open-spin-game';

function backgroundAvailable() {
	return background.supported(process.platform) && !!backgroundSettings;
}

function backgroundStatus() {
	const available = backgroundAvailable();
	return { available, enabled: available && backgroundSettings.enabled() };
}

function setBackgroundEnabled(value) {
	if (!backgroundAvailable()) return backgroundStatus();
	backgroundSettings.set(value === true);
	buildAppMenu();
	sendToShell('background', backgroundStatus());
	return backgroundStatus();
}

function shouldKeepSpinning() {
	return backgroundStatus().enabled && !quitting && !bg && !!game && game.name === 'spin' && !game.closing;
}

const HANDOFF_SCRIPT = "typeof window.spinBackgroundHandoff === 'function' ? window.spinBackgroundHandoff() : null";
const RESUME_SCRIPT = "typeof window.spinBackgroundResume === 'function' ? window.spinBackgroundResume() : null";

function postSave(fields, ua) {
	return new Promise((resolve) => {
		let done = false;
		let timer = null;
		const finish = (value) => {
			if (done) return;
			done = true;
			clearTimeout(timer);
			resolve(value);
		};
		let req;
		try {
			req = net.request({
				method: 'POST',
				url: SITE + '/v2/updatedata.php',
				session: session.defaultSession,
				useSessionCookies: true,
				origin: SITE,
				redirect: 'error',
				cache: 'no-store'
			});
			req.setHeader('Content-Type', 'application/x-www-form-urlencoded');
			if (ua) req.setHeader('User-Agent', ua);
		} catch (err) {
			finish(null);
			return;
		}
		timer = setTimeout(() => {
			try { req.abort(); } catch (err) { /* already over */ }
			finish(null);
		}, 20 * 1000);
		req.on('response', (res) => {
			const chunks = [];
			let size = 0;
			res.on('data', (chunk) => {
				size += chunk.length;
				if (size <= 256 * 1024) chunks.push(chunk);
			});
			res.on('end', () => finish({ status: res.statusCode, body: Buffer.concat(chunks).toString('utf8') }));
			res.on('error', () => finish(null));
		});
		req.on('error', () => finish(null));
		req.on('abort', () => finish(null));
		req.end(background.formBody(fields));
	});
}

// Closing the window during Spin with the setting on: the game hands over its state and stops, that save is posted, and only once it has landed do the window and game go and the tray take over. Anything else (older game, nothing to do, offline, refused save) closes as it would have.
async function handOffToBackground() {
	if (!game || !win) return;
	handingOff = true;
	let started = false;
	const contents = game.view.webContents;
	try {
		const handoff = background.cleanHandoff(
			await withTimeout(contents.executeJavaScript(HANDOFF_SCRIPT, true).catch(() => null), 3000));
		if (handoff && net.isOnline() && !contents.isDestroyed()) {
			const ua = contents.getUserAgent();
			const first = background.judgeReply(await postSave(background.saveFields(handoff.save), ua));
			if (first.action === 'ok' && !quitting) {
				// Otherwise this process goes to the tray as it is.
				if (await relaunchIntoTray(handoff, ua)) return;
				startBackground(handoff, ua);
				started = true;
			} else {
				console.warn('[background] the game was not handed over: ' + (first.why || first.action));
			}
		}
		if (!started && handoff && !contents.isDestroyed()) {
			await withTimeout(contents.executeJavaScript(RESUME_SCRIPT, true).catch(() => null), 1000);
		}
	} catch (err) {
		console.warn('[background] ' + err.message);
	} finally {
		handingOff = false;
	}
	if (started) {
		const g = game;
		game = null;
		if (win && !win.isDestroyed()) {
			win.contentView.removeChildView(g.view);
			win.destroy();
		}
		if (!g.view.webContents.isDestroyed()) g.view.webContents.close();
	} else if (win && !win.isDestroyed()) {
		await closeGame();
		closingForReal = true;
		if (win && !win.isDestroyed()) win.close();
		// A quit during the hand-over was held back with the window.
		if (quitting) app.quit();
	}
}

function handoffFile() {
	return path.join(app.getPath('userData'), 'background-handoff.json');
}

// Links and the background's own arguments are this launch's, not the next one's.
function relaunchApp(extra) {
	const args = process.argv.slice(1).filter((arg) => arg !== OPEN_SPIN_ARG && arg !== background.LEAN_ARG &&
		!(typeof arg === 'string' && arg.startsWith('empanadas-io:')));
	app.relaunch({ args: args.concat(extra) });
	app.exit(0);
}

// The window, game and GPU go with this process and a tray-only one takes the hand-over. app.exit() skips before-quit and Chromium's own writes, so cookies, the games' saves and the kept games' index are written first. False when the hand-over couldn't be.
async function relaunchIntoTray(handoff, ua) {
	try {
		background.writeHandoffFile(handoffFile(), handoff, ua, Date.now());
	} catch (err) {
		console.warn('[background] could not start the tray on its own: ' + err.message);
		return false;
	}
	const sessions = [session.defaultSession, play].filter(Boolean);
	await withTimeout(Promise.allSettled(sessions.map((ses) => ses.cookies.flushStore())), 3000);
	for (const ses of sessions) ses.flushStorageData();
	if (bundle) bundle.flush();
	if (searchIndex) searchIndex.flush();
	quitting = true;
	relaunchApp([background.LEAN_ARG]);
	return true;
}

// Without a hand-over to take, the app starts as usual with the game.
function startLeanBackground() {
	if (isMac && app.dock) app.dock.hide();
	backgroundSettings = background.createSettings(path.join(app.getPath('userData'), 'background.json'));
	const taken = background.takeHandoffFile(handoffFile(), Date.now());
	if (!taken || !backgroundStatus().enabled) {
		relaunchApp([OPEN_SPIN_ARG]);
		return;
	}
	background.advance(taken.handoff, taken.elapsed, Date.now());
	startBackground(taken.handoff, taken.ua);
	powerMonitor.on('suspend', () => { if (bg) bg.runner.pause(); });
	powerMonitor.on('resume', () => { if (bg) bg.runner.resume(); });
}

function trayIcon() {
	const source = nativeImage.createFromPath(path.join(__dirname, 'icon.png'));
	const icon = source.resize({ width: 16, height: 16, quality: 'best' });
	icon.addRepresentation({
		scaleFactor: 2,
		buffer: source.resize({ width: 32, height: 32, quality: 'best' }).toPNG()
	});
	return icon;
}

function drawTray(view) {
	if (!bg || !bg.tray || bg.tray.isDestroyed()) return;
	const spins = background.spinsLabel(view.spins);
	const status = background.statusLabel(view);
	bg.tray.setToolTip('Empanadas.io: ' + spins + '\n' + status);
	if (isMac) bg.tray.setTitle(background.addCommas(view.spins), { fontType: 'monospacedDigit' });
	bg.tray.setContextMenu(Menu.buildFromTemplate([
		{ label: spins, enabled: false },
		{ label: status, enabled: false },
		{ type: 'separator' },
		{ label: 'Open Spin Game', click: () => leaveBackground({ open: true }) },
		{ label: 'Quit Empanadas.io', click: () => leaveBackground({ quit: true }) }
	]));
}

// Lowest priority while in the tray, normal after. Returns false when one couldn't be put back: a Mac only lets a process become less important without admin rights.
function setAppPriority(priority) {
	let ok = true;
	const pids = new Set([process.pid]);
	try {
		for (const metric of app.getAppMetrics()) if (metric && metric.pid) pids.add(metric.pid);
	} catch (err) {
		// The main process alone, then.
	}
	for (const pid of pids) {
		try {
			os.setPriority(pid, priority);
		} catch (err) {
			if (err && err.code !== 'ESRCH') ok = false;
		}
	}
	return ok;
}

function startBackground(handoff, ua) {
	bg = { tray: new Tray(trayIcon()), runner: null, leaving: false };
	if (!isMac) bg.tray.on('click', () => leaveBackground({ open: true }));
	bg.runner = background.createRunner(handoff, {
		post: (fields) => postSave(fields, ua),
		wall: () => Date.now(),
		mono: () => performance.now(),
		load: background.createLoadMeter(process.platform),
		online: () => net.isOnline(),
		onChange: drawTray,
		onStop: (why) => {
			if (why === 'won') notify({ key: 'prestige', title: 'Ready to Prestige!', body: 'Your Auto Spinners reached 100,000 Spins. Open the Spin Game to Prestige.', route: { play: 'spin' } });
		},
		onOverload: () => {
			console.warn('[background] the computer has been busy too long: saving and quitting');
			leaveBackground({ quit: true });
		}
	});
	syncVersusHub();
	updater.stop();
	setAppPriority(os.constants.priority.PRIORITY_LOW);
	if (isMac && app.dock) app.dock.hide();
}

// link: opened instead of Spin. A link, not a route, as leaving can take a relaunch.
async function leaveBackground(opts) {
	if (!bg || bg.leaving) return;
	const b = bg;
	b.leaving = true;
	try {
		await withTimeout(b.runner.flush(), opts.quit ? 5000 : 10000);
	} catch (err) {
		// At most a minute of spins.
	}
	b.runner.stop();
	if (!b.tray.isDestroyed()) b.tray.destroy();
	bg = null;

	if (opts.quit) {
		quitting = true;
		app.quit();
		return;
	}
	if (!setAppPriority(os.constants.priority.PRIORITY_NORMAL) || LEAN_BACKGROUND) {
		relaunchApp([opts.link || OPEN_SPIN_ARG]);
		return;
	}
	if (isMac && app.dock) app.dock.show();
	updater.start();
	syncVersusHub();
	const route = opts.link ? routes.deepLinkRoute(opts.link) : null;
	if (route) pendingRoute = route;
	createShellWindow({ playOnLoad: route ? undefined : 'spin' });
}

// Both sessions' network and code caches and the kept pictures; never cookies, saves (localStorage) or the kept games.
async function clearAppCache() {
	const results = await Promise.allSettled([
		...[session.defaultSession, play].flatMap((ses) => [
			ses.clearCache(),
			ses.clearCodeCaches({}),
			ses.clearStorageData({ storages: ['shadercache'] }),
			ses.clearHostResolverCache()
		]),
		images.clear()
	]);
	const failed = results.filter((r) => r.status === 'rejected');
	for (const r of failed) console.warn('[cache] could not clear part of the cache: ' + (r.reason && r.reason.message));
	return { ok: failed.length === 0 };
}

async function dirSize(dir) {
	let entries;
	try {
		entries = await fs.promises.readdir(dir, { withFileTypes: true });
	} catch {
		return 0;
	}
	const sizes = await Promise.all(entries.map(async (entry) => {
		const full = path.join(dir, entry.name);
		if (entry.isDirectory()) return dirSize(full);
		if (!entry.isFile()) return 0;
		try {
			return (await fs.promises.stat(full)).size;
		} catch {
			return 0;
		}
	}));
	return sizes.reduce((a, b) => a + b, 0);
}

async function appCacheSize() {
	const sizes = await Promise.all([session.defaultSession, play].map(async (ses) => {
		const base = ses.getStoragePath() || app.getPath('userData');
		const parts = await Promise.all([
			ses.getCacheSize().catch(() => 0),
			dirSize(path.join(base, 'Code Cache')),
			dirSize(path.join(base, 'GPUCache')),
			dirSize(path.join(base, 'DawnGraphiteCache')),
			dirSize(path.join(base, 'DawnWebGPUCache'))
		]);
		return parts.reduce((a, b) => a + b, 0);
	}));
	return { bytes: sizes.reduce((a, b) => a + b, 0) + await images.size() };
}

function osDescription() {
	try {
		if (isMac) return 'macOS ' + process.getSystemVersion();
		if (isWindows) return 'Windows ' + (process.getSystemVersion ? process.getSystemVersion() : os.release());
		return os.type() + ' ' + os.release();
	} catch (err) {
		return os.type() + ' ' + os.release();
	}
}

function isShellSender(event) {
	try {
		const url = (event.senderFrame && event.senderFrame.url) || '';
		return !!win && !win.isDestroyed() && event.sender === win.webContents && url.startsWith(SHELL_ORIGIN + '/');
	} catch (err) {
		return false;
	}
}

function isGameSender(event) {
	try {
		const url = (event.senderFrame && event.senderFrame.url) || '';
		return !!game && event.sender === game.view.webContents && isAppUrl(url);
	} catch (err) {
		return false;
	}
}

function registerIpcHandlers() {
	const handle = (channel, fn, trusted = isShellSender) => {
		ipcMain.handle(channel, (event, ...args) => {
			if (!trusted(event)) {
				console.warn('[ipc] refused ' + channel + ' from ' + (event.senderFrame ? event.senderFrame.url : 'unknown'));
				return null;
			}
			return fn(...args);
		});
	};
	const either = (event) => isShellSender(event) || isGameSender(event);

	const isLoadingSender = (event) => {
		try {
			const url = (event.senderFrame && event.senderFrame.url) || '';
			return !!win && !win.isDestroyed() && event.sender === win.webContents && url.startsWith(LOADING_ORIGIN + '/');
		} catch (err) {
			return false;
		}
	};
	handle('loading:state', () => Object.assign({ version: app.getVersion() }, loadingState), isLoadingSender);
	handle('shell:ready', () => {
		shellReady = true;
		clearTimeout(readyTimer);
		readyTimer = null;
		openPending();
		return true;
	});
	handle('resources:status', () => resources.status());
	handle('resources:check', async () => {
		const [result] = await Promise.all([resources.check(), bundle.sync().catch(() => null)]);
		return { result, resources: resources.status(), games: gamesStatus() };
	});

	handle('app:info', () => ({
		version: app.getVersion(), platform: process.platform, isMac, isWindows,
		packaged: app.isPackaged, titlebar: TITLEBAR_HEIGHT, menuChecks: true, material: isMac || MICA,
		versions: {
			electron: process.versions.electron, chrome: process.versions.chrome,
			node: process.versions.node, v8: process.versions.v8
		},
		os: osDescription(), arch: process.arch, userAgent
	}));

	handle('session:get', () => sessionInfo());
	handle('session:signIn', (mode) => startSignIn(mode));
	handle('session:cancelSignIn', () => cancelSignIn());
	handle('session:signOut', () => signOut());
	handle('session:copyLink', () => {
		const request = pendingSignIn.get();
		if (request) clipboard.writeText(request.url);
		return !!request;
	});

	handle('data:cached', (key, params) => {
		const p = params && typeof params === 'object' ? params : {};
		return String(key) === 'messages' ? cachedThread(p) : cachedScreen(String(key), p);
	});
	handle('data:load', (key, params) => loadScreen(String(key), params && typeof params === 'object' ? params : {}));
	handle('data:act', (action, params) => act(String(action), params));

	handle('game:play', (name, query) => playGame(String(name), typeof query === 'string' ? query : ''));
	handle('game:close', () => closeGame());
	handle('game:show', () => showGame());
	handle('game:state', () => gameState());
	handle('game:refresh', (query) => refreshGame(typeof query === 'string' ? query : ''), isGameSender);
	handle('games:status', () => gamesStatus());
	handle('games:update', () => bundle.sync().then(() => gamesStatus()));
	handle('games:clear', async () => {
		await closeGame();
		await bundle.clear();
		if (net.isOnline()) bundle.sync();
		return gamesStatus();
	});

	handle('site:open', (name) => openSitePage(String(name)));
	handle('external:open', (name) => {
		if (name === 'notifications') {
			if (NOTIFICATION_SETTINGS) shell.openExternal(NOTIFICATION_SETTINGS).catch(() => {});
			return !!NOTIFICATION_SETTINGS;
		}
		const url = Object.hasOwn(EXTERNAL, String(name)) ? EXTERNAL[String(name)] : null;
		if (url) openOutside(url);
		return !!url;
	});

	handle('status:get', (force) => serverStatus.get(force === true));
	handle('status:open', (name) => openStatusPage(name));
	handle('status:layout', (rect) => layoutStatusPage(rect));
	handle('status:back', () => statusPageBack());
	handle('status:reload', () => reloadStatusPage());
	handle('status:close', () => closeStatusPage());
	handle('status:browser', (name) => {
		const page = SHEET_PAGES[Object.prototype.hasOwnProperty.call(SHEET_PAGES, name) ? name : 'status'];
		openOutside(page.url);
		return true;
	});

	handle('background-status', () => backgroundStatus(), either);
	handle('background-set', (value) => setBackgroundEnabled(value === true), either);

	handle('update-check', () => updater.checkFromRenderer());
	handle('update-state', () => updater.getState());

	handle('cache:size', () => appCacheSize());
	handle('cache:clear', () => clearAppCache());

	const prefsForShell = () => Object.assign(prefs.get(), { refreshRate: displayRefreshRate(), notificationSettings: !!NOTIFICATION_SETTINGS });
	handle('prefs:get', () => prefsForShell());
	handle('prefs:set', (patch) => {
		const clean = {};
		if (patch && FRAME_RATES.includes(patch.frameRate)) clean.frameRate = patch.frameRate;
		if (patch && typeof patch.notifications === 'boolean') clean.notifications = patch.notifications;
		if (patch && typeof patch.messagePreviews === 'boolean') clean.messagePreviews = patch.messagePreviews;
		if (patch && typeof patch.lowPower === 'boolean') clean.lowPower = patch.lowPower;
		const before = Object.keys(NOTICE_SWITCHES).filter(wants);
		for (const name of Object.values(NOTICE_SWITCHES)) if (patch && typeof patch[name] === 'boolean') clean[name] = patch[name];
		prefs.set(clean);
		for (const kind of Object.keys(NOTICE_SWITCHES)) if (wants(kind) && !before.includes(kind)) notices.restart(kind);
		return prefsForShell();
	});
	handle('theme:set', (value) => {
		const v = Math.floor(Number(value));
		if (v >= 0 && v <= 2) applyTheme(v);
		return { theme: prefs.get().theme, dark: nativeTheme.shouldUseDarkColors };
	});
	handle('theme:get', () => ({ theme: prefs.get().theme, dark: nativeTheme.shouldUseDarkColors }));

	handle('menu:popup', (items, at) => new Promise((resolve) => {
		if (!Array.isArray(items) || !win) {
			resolve(null);
			return;
		}
		let chosen = null;
		const template = items.slice(0, 20).map((item) => item && item.type === 'separator'
			? { type: 'separator' }
			: Object.assign({ label: String((item && item.label) || '').slice(0, 80), enabled: !(item && item.enabled === false), click: () => { chosen = item.id; } },
				item && typeof item.checked === 'boolean' ? { type: 'checkbox', checked: item.checked } : {}));
		const spot = at && Number.isFinite(at.x) && Number.isFinite(at.y) ? { x: Math.round(at.x * shellZoom()), y: Math.round(at.y * shellZoom()) } : {};
		Menu.buildFromTemplate(template).popup(Object.assign({ window: win, callback: () => setImmediate(() => resolve(chosen)) }, spot));
	}));

	handle('window:toggleFullscreen', () => {
		if (win) win.setFullScreen(!win.isFullScreen());
		return win ? win.isFullScreen() : false;
	});
	const isBarSender = (event) => {
		try {
			const url = (event.senderFrame && event.senderFrame.url) || '';
			return !!barView && event.sender === barView.webContents && url.startsWith(BAR_URL);
		} catch (err) {
			return false;
		}
	};
	handle('bar:state', () => barState(), isBarSender);
	handle('bar:close', () => closeGame(), isBarSender);
	handle('bar:fullscreen', () => { if (win) win.setFullScreen(false); }, isBarSender);
	const isToastsSender = (event) => {
		try {
			const url = (event.senderFrame && event.senderFrame.url) || '';
			return !!toastView && event.sender === toastView.webContents && url.startsWith(TOASTS_URL);
		} catch (err) {
			return false;
		}
	};
	handle('toasts:size', (height) => {
		toastsHeight = Number.isFinite(height) ? Math.max(0, Math.min(2000, height)) : 0;
		// A click on one took the keyboard from the game.
		if (!toastsHeight && gameInFront() && toastView.webContents.isFocused()) game.view.webContents.focus();
		layoutGame();
	}, isToastsSender);
	handle('toasts:answer', (key, index) => answerInApp(key, index), isToastsSender);

	handle('window:state', () => ({ fullscreen: !!(win && win.isFullScreen()), focused: !!(win && win.isFocused()), barRevealed }));
	handle('window:zoom', () => {
		if (!win) return;
		if (isMac) {
			const action = systemPreferences.getUserDefault('AppleActionOnDoubleClick', 'string');
			if (action === 'Minimize') { win.minimize(); return; }
			if (action === 'None') return;
		}
		if (win.isMaximized()) win.unmaximize();
		else win.maximize();
	});
	handle('net:online', () => {
		if (isSignedIn() && Date.now() - bundle.status().syncedAt > 60 * 60 * 1000) scheduleBundleSync(1000);
		sendToShell('games', gamesStatus());
		return true;
	});
}

// In early access: the site's dashboard has it only for players let in.
function goopOpen() {
	const kept = answers && answers.load('dashboard');
	return !!(kept && kept.body.goop);
}

function quickPlayOrder() {
	const history = playHistory ? playHistory.get() : {};
	return Object.keys(gamebundle.GAMES).filter((name) => name !== 'goop' || goopOpen()).sort((a, b) => (history[b] || 0) - (history[a] || 0));
}

function linkArguments(link) {
	return process.defaultApp ? '"' + path.resolve(process.argv[1]) + '" ' + link : link;
}

function updateQuickPlay() {
	const signedIn = isSignedIn();
	const order = quickPlayOrder();
	try {
		if (isMac && app.dock) {
			app.dock.setMenu(Menu.buildFromTemplate(signedIn ? order.map((name) => ({
				label: 'Play ' + GAME_TITLES[name], click: () => launchGame(name)
			})) : []));
		}
		if (isWindows) {
			app.setUserTasks(signedIn ? order.map((name) => ({
				program: process.execPath,
				arguments: linkArguments('empanadas-io://play/' + name),
				iconPath: process.execPath,
				iconIndex: 0,
				title: 'Play ' + GAME_TITLES[name],
				description: 'Open ' + GAME_TITLES[name] + ' in Empanadas.io'
			})) : []);
		}
	} catch (err) {
		// Not worth failing anything over.
	}
}

// The account window or a popup when one of those is in front; null for the app's own window.
function otherWindow() {
	const w = BrowserWindow.getFocusedWindow();
	return w && w !== win ? w : null;
}

function gameUp() {
	return !!startingGame || !!(game && !game.hidden);
}

function closeFront() {
	const other = otherWindow();
	if (other) other.close();
	else if (gameUp()) closeGame();
	else if (!closeStatusPage() && win) win.close();
}

function backFront() {
	const other = otherWindow();
	if (other) other.webContents.navigationHistory.goBack();
	else if (gameUp()) closeGame();
	else if (statusPage) statusPageBack();
	else sendToShell('back', {});
}

// Alt+Left: never out of a game.
function backScreens() {
	if (otherWindow() || !gameUp()) backFront();
}

function refreshFront() {
	const other = otherWindow();
	if (other) other.webContents.reload();
	else if (statusPage) reloadStatusPage();
	else sendToShell('refresh', { reason: 'menu' });
}

function fullScreenFront() {
	const w = otherWindow() || win;
	if (w) w.setFullScreen(!w.isFullScreen());
}

function zoomFront(delta) {
	const other = otherWindow();
	if (!other) {
		zoomShell(delta);
		return;
	}
	const contents = other.webContents;
	contents.setZoomLevel(delta === 0 ? 0 : Math.max(-3, Math.min(3, contents.getZoomLevel() + delta)));
}

async function checkForUpdatesNow() {
	const state = await updater.checkFromRenderer();
	if (!state || state.status === 'idle') toast('Updates are turned off in this copy of the app.', 'info');
}

function buildAppMenu() {
	const signedIn = isSignedIn();
	const go = (screen) => () => goTo({ screen });
	const sep = { type: 'separator' };
	const mod = isMac ? 'Cmd' : 'Ctrl';

	const appItems = [
		{ label: 'Settings…', accelerator: mod + '+,', enabled: signedIn, click: go('settings') },
		{ label: 'Check for Updates…', click: checkForUpdatesNow },
		sep,
		{
			label: 'Keep Spinning When Closed',
			type: 'checkbox',
			checked: backgroundStatus().enabled,
			enabled: backgroundAvailable(),
			click: (item) => setBackgroundEnabled(item.checked)
		}
	];

	const template = [];
	if (isMac) {
		template.push({
			label: app.getName(),
			submenu: [
				{ role: 'about' }, sep, ...appItems, sep,
				{ role: 'services' }, sep,
				{ role: 'hide' }, { role: 'hideOthers' }, { role: 'unhide' }, sep,
				{ role: 'quit' }
			]
		});
	} else {
		template.push({ label: 'File', submenu: [...appItems, sep, { role: 'quit' }] });
	}
	template.push({
		label: 'Edit',
		submenu: [{ role: 'undo' }, { role: 'redo' }, sep, { role: 'cut' }, { role: 'copy' }, { role: 'paste' }, { role: 'selectAll' }]
	});
	template.push({
		label: 'View',
		// No togglefullscreen role: macOS adds its own Enter Full Screen and the role item showed twice.
		submenu: [
			{ label: 'Refresh', accelerator: mod + '+R', click: refreshFront },
			...(isMac ? [] : [
				{ label: 'Refresh', accelerator: 'F5', visible: false, acceleratorWorksWhenHidden: true, click: refreshFront },
				{ label: 'Full Screen', accelerator: 'F11', click: fullScreenFront }
			]),
			sep,
			// The screens only: a game's page keeps its own size, and the title bar over it follows the screens.
			{ label: 'Actual Size', accelerator: 'CommandOrControl+0', click: () => zoomFront(0) },
			{ label: 'Zoom In', accelerator: 'CommandOrControl+Plus', click: () => zoomFront(0.5) },
			{ label: 'Zoom In', accelerator: 'CommandOrControl+=', visible: false, acceleratorWorksWhenHidden: true, click: () => zoomFront(0.5) },
			{ label: 'Zoom Out', accelerator: 'CommandOrControl+-', click: () => zoomFront(-0.5) },
			...(app.isPackaged ? [] : [sep, { role: 'toggleDevTools' }])
		]
	});
	template.push({
		label: 'Go',
		submenu: [
			{ label: 'Back', accelerator: mod + '+[', click: backFront },
			...(isMac ? [] : [{ label: 'Back', accelerator: 'Alt+Left', visible: false, acceleratorWorksWhenHidden: true, click: backScreens }]),
			sep,
			{ label: 'Home', accelerator: mod + '+1', enabled: signedIn, click: go('home') },
			{ label: 'Games', accelerator: mod + '+2', enabled: signedIn, click: go('games') },
			{ label: 'Leaderboards', accelerator: mod + '+3', enabled: signedIn, click: go('leaderboard') },
			{ label: 'Friends', accelerator: mod + '+4', enabled: signedIn, click: go('friends') },
			{ label: 'Messages', accelerator: mod + '+5', enabled: signedIn, click: go('messages') },
			{ label: 'My Profile', accelerator: mod + '+6', enabled: signedIn, click: go('profile') },
			{ label: 'Updates', enabled: signedIn, click: go('updates') },
			sep,
			// The screens search Messages instead while it's open.
			{ label: 'Find…', accelerator: mod + '+F', enabled: signedIn, click: () => goTo({ screen: 'friends', search: true, find: true }) },
			sep,
			...quickPlayOrder().map((name) => ({
				label: 'Play ' + GAME_TITLES[name],
				// Cmd+Shift+3 to 5 are the Mac's own screenshots.
				accelerator: (isMac ? 'Cmd+Alt+' : 'Ctrl+Shift+') + (Object.keys(gamebundle.GAMES).indexOf(name) + 1),
				enabled: signedIn,
				click: () => launchGame(name)
			}))
		]
	});
	template.push({
		label: 'Window',
		submenu: [
			{ role: 'minimize' },
			...(isMac ? [{ role: 'zoom' }] : []),
			{ label: 'Close', accelerator: mod + '+W', click: closeFront },
			...(isMac ? [sep, { role: 'front' }] : [])
		]
	});
	template.push({
		role: 'help',
		submenu: [
			{ label: 'Send Feedback…', enabled: signedIn, click: go('feedback') },
			sep,
			{ label: 'Server Status', click: () => openOutside(EXTERNAL.status) },
			{ label: 'Empanadas.io Website', click: () => openOutside(EXTERNAL.website) },
			{ label: 'Privacy Policy', click: () => openOutside(EXTERNAL.privacy) },
			{ label: 'Terms of Service', click: () => openOutside(EXTERNAL.terms) }
		]
	});
	Menu.setApplicationMenu(Menu.buildFromTemplate(template));
}

let migration = null;
if (gotTheLock && !LEAN_BACKGROUND) migration = migrateFromWebShell();

app.on('ready', () => {
	if (!gotTheLock) return;
	keptNotes = createKept({ store: jsonfile.createStore(path.join(app.getPath('userData'), 'notes.json')) });
	if (LEAN_BACKGROUND) {
		startLeanBackground();
		answerOldNotes();
		return;
	}
	const userData = app.getPath('userData');
	accountState = jsonfile.createStore(path.join(userData, 'account.json'), { signedIn: false, username: '' });
	prefs = jsonfile.createStore(path.join(userData, 'prefs.json'), Object.assign({ theme: 0, notifications: true, messagePreviews: true, frameRate: 0, lowPower: false }, NOTICE_DEFAULTS));
	notices = createNotices({ store: jsonfile.createStore(path.join(userData, 'notices.json')), wants });
	playHistory = jsonfile.createStore(path.join(userData, 'play-history.json'), {});
	pendingSignIn = signin.createPendingStore(path.join(userData, 'signin.json'));
	backgroundSettings = background.createSettings(path.join(userData, 'background.json'));

	// The web-wrapper app's player was signed in: carry on as them and let the site say otherwise.
	if (migration && migration.firstRun && migration.hadSignIn) accountState.set({ signedIn: true });
	applyTheme(Number(prefs.get().theme) || 0);

	setUpSessions();
	if (migration && migration.firstRun) {
		// The web-wrapper app's offline worker: the app keeps the games itself now.
		session.defaultSession.clearStorageData({ origin: SITE, storages: ['serviceworkers', 'cachestorage'] })
			.catch((err) => console.warn('[migrate] could not remove the old offline games: ' + err.message));
	}

	registerIpcHandlers();
	buildAppMenu();
	updateQuickPlay();

	nativeTheme.on('updated', () => {
		if (win && !win.isDestroyed() && !win.webContents.getURL().startsWith(LOADING_ORIGIN + '/')) {
			if (isWindows) win.setTitleBarOverlay(titleBarOverlay());
			if (!isMac) win.setBackgroundColor(windowBackground());
		}
		sendToShell('theme', { dark: nativeTheme.shouldUseDarkColors, theme: prefs.get().theme });
	});

	createShellWindow({ playOnLoad: process.argv.includes(OPEN_SPIN_ARG) ? 'spin' : undefined });
	updater.setWindowProvider(() => win);
	updater.setHoldProvider(() => !!startingGame || gameInFront());
	updater.start();
	startBundleSchedule();
	startDashboardPoll();

	if (isSignedIn()) {
		api.isSignedIn().then((still) => { if (still === false) markSignedOut('expired'); });
	}

	answerOldNotes();

	powerMonitor.on('suspend', () => { if (bg) bg.runner.pause(); });
	powerMonitor.on('resume', () => {
		if (bg) {
			bg.runner.resume();
			return;
		}
		if (!isSignedIn()) return;
		scheduleBundleSync(5000);
		// The hub's socket rarely outlives a sleep, and the network takes a moment to return.
		if (versusHub) versusHub.want(false);
		setTimeout(() => { refreshDashboard(); checkMessages(); }, 5000);
	});
});

app.on('activate', () => {
	if (!gotTheLock || !app.isReady()) return;
	if (bg) {
		leaveBackground({ open: true });
		return;
	}
	showWindow();
});

app.on('before-quit', (event) => {
	if (bg && !bg.leaving) {
		event.preventDefault();
		leaveBackground({ quit: true });
		return;
	}
	quitting = true;
	if (bundle) bundle.flush();
	if (searchIndex) searchIndex.flush();
});

app.on('window-all-closed', () => {
	if (!isMac && !bg && !handingOff) app.quit();
});
