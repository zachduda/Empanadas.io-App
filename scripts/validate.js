'use strict';

// What `npm test` runs: syntax checks of everything Electron loads, hardening settings that silently weaken the app if they regress, the packaging config, and the suites that need no Electron. The whole app against a fake site is `npm run e2e` (test/e2e/run.js).

const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..');
const failures = [];

function check(what, fn) {
	try {
		fn();
		console.log('  ok    ' + what);
	} catch (err) {
		failures.push(what + ': ' + err.message);
		console.log('  FAIL  ' + what + ' - ' + err.message);
	}
}

function assert(condition, message) {
	if (!condition) throw new Error(message);
}

console.log('syntax');

const scriptsIn = (dir) => fs.readdirSync(path.join(root, dir)).filter((name) => name.endsWith('.js')).map((name) => dir + '/' + name);
const sources = ['main.js', 'updater.js', ...['lib', 'Content/JS', 'Content/Loading', 'scripts'].flatMap(scriptsIn)];
const screens = [...scriptsIn('shell/js'), ...scriptsIn('shell/js/screens')];

for (const file of sources) {
	check(file, () => {
		execFileSync(process.execPath, ['--check', path.join(root, file)], { stdio: 'pipe' });
	});
}

// Through stdin: given a file name, --check lets a broken ES module through.
for (const file of screens) {
	check(file, () => {
		execFileSync(process.execPath, ['--check', '--input-type=module', '-'], { input: fs.readFileSync(path.join(root, file)), stdio: 'pipe' });
	});
}

console.log('hardening');

const mainSrc = fs.readFileSync(path.join(root, 'main.js'), 'utf8');
const htmlSrc = fs.readFileSync(path.join(root, 'shell', 'index.html'), 'utf8');

check('no invisible characters in main.js', () => {
	// A zero-width space once hid inside an appendSwitch() name and silently disabled it. Ranges are escapes so this file doesn't contain what it looks for.
	const bad = new RegExp("[\\u200b-\\u200f\\u2028-\\u202e\\u2060-\\u2064\\u2066-\\u206f\\ufeff]").exec(mainSrc);
	assert(!bad, 'found U+' + (bad && bad[0].codePointAt(0).toString(16).toUpperCase()) +
		' at offset ' + (bad && bad.index));
});

for (const [what, needle] of [
	['context isolation is on', /contextIsolation:\s*true/],
	['node integration is off', /nodeIntegration:\s*false/],
	['the renderer is sandboxed', /sandbox:\s*true/],
	['the webview tag is disabled', /webviewTag:\s*false/],
	['navigation is filtered by host, not by string prefix', /require\('\.\/lib\/urls'\)/],
	['redirects are filtered too', /'will-redirect'/],
	['new windows go through setWindowOpenHandler', /setWindowOpenHandler/],
	['permissions are denied by default', /setPermissionRequestHandler/],
	['a game is only opened to a query routes.gameQuery() allows', /async function playGame\(name, query\) \{\s*if \(!Object\.prototype\.hasOwnProperty\.call\(gamebundle\.GAMES, name\)\) return \{ ok: false \};\s*query = routes\.gameQuery\(name, query\);/]
]) {
	check(what, () => assert(needle.test(mainSrc), 'main.js no longer matches ' + needle));
}

check('WebGL is switched off', () => {
	for (const name of ['disable-webgl', 'disable-webgl2']) {
		assert(mainSrc.includes("appendSwitch('" + name + "')"), 'main.js no longer appends ' + name);
	}
});

check('pages can copy to the clipboard but never read it', () => {
	const allowed = /const ALLOWED = new Set\(\[([^\]]*)\]\)/.exec(mainSrc);
	assert(allowed && /'clipboard-sanitized-write'/.test(allowed[1]), 'Copy no longer works in the screens');
	assert(!/clipboard-read/.test(mainSrc), 'main.js lets a page read the clipboard');
});

// The loading screen's address stayed in the history, so a mouse's back button left the app on it.
check('nothing is behind the screens to go back to', () => {
	assert(/'did-navigate', \(\) => self\.webContents\.navigationHistory\.clear\(\)/.test(mainSrc), 'the window\'s history is no longer cleared');
});

// `npm start` once ran with the GPU process unsandboxed and in the browser process.
check('nothing turns the sandbox off', () => {
	const pkgScripts = JSON.stringify(require(path.join(root, 'package.json')).scripts);
	for (const flag of ['no-sandbox', 'disable-gpu-sandbox', 'in-process-gpu', 'single-process']) {
		assert(!mainSrc.includes("'" + flag + "'"), 'main.js appends ' + flag);
		assert(!pkgScripts.includes('--' + flag), 'a package.json script passes --' + flag);
	}
});

const urlsSrc = fs.readFileSync(path.join(root, 'lib', 'urls.js'), 'utf8');

check('the app host is matched by parsed hostname', () => {
	assert(/function isAppUrl/.test(urlsSrc), 'lib/urls.js no longer defines isAppUrl');
	assert(/new URL\(url\)/.test(urlsSrc), 'lib/urls.js no longer parses the URL');
});

// The sign-in popup is the one window the site may raise, so its terms are pinned.
check('the sign-in popup is the only window the page can open', () => {
	assert(/const fromSite = isAppUrl\(contents\.getURL\(\)\) && !authContents\.has\(contents\)/.test(mainSrc),
		'main.js no longer restricts window.open to popups raised by the site');
	assert(/fromSite && isSignInPopupRequest\(url, disposition\)/.test(mainSrc),
		'main.js no longer gates the popup on isSignInPopupRequest()');
	assert(/isAuthUrl\(url\) \|\| \(isAppUrl\(url\) && disposition === 'new-window'\)/.test(mainSrc),
		'a sign-in popup is no longer limited to a provider or a sized window.open() of the site');
	assert(/action:\s*'deny'/.test(mainSrc), 'main.js no longer denies other windows');
});

check('the sign-in popup cannot leave the sign-in hosts', () => {
	assert(/if \(!isPopupUrl\(url\)\)/.test(mainSrc),
		'the popup navigation guard no longer checks isPopupUrl()');
});

check('the sign-in popup does not inherit the preload', () => {
	assert(/preload:\s*AUTH_PRELOAD/.test(mainSrc),
		'the auth window does not name its own preload, so it inherits the app bridge');
	const authPreload = fs.readFileSync(
		path.join(root, 'Content', 'JS', 'auth-preload.js'), 'utf8');
	assert(!/contextBridge|ipcRenderer/.test(authPreload),
		'Content/JS/auth-preload.js must expose nothing');
});

// Answering every https request is only safe in the games' own session; in the default one it would also answer for the API, screens and account pages.
check('only the games\' session answers https requests itself', () => {
	assert(/play\.protocol\.handle\('https'/.test(mainSrc), 'the games\' session no longer serves them from disk');
	const handlers = mainSrc.match(/\.protocol\.handle\('https'/g) || [];
	assert(handlers.length === 1, 'https is handled in ' + handlers.length + ' places');
	assert(/const PLAY_PARTITION = 'persist:play'/.test(mainSrc), 'the games no longer have a session of their own');
	assert(/bypassCustomProtocolHandlers: true/.test(mainSrc), 'what the games send on to the site would come back to the handler');
});

// Never replaceable from the site: the code that can talk to the main process, and the page's policy.
check('screens from the site cannot replace the preloads, the loading screen or the policy', () => {
	assert(/const SHELL_PRELOAD = path\.join\(__dirname, 'Content\/JS\/shell-preload\.js'\)/.test(mainSrc),
		'the screens\' preload is no longer the bundled file');
	assert(/headers\['content-security-policy'\] = SHELL_CSP/.test(mainSrc),
		'the screens\' content security policy is no longer set by main.js');
	assert(/function loadingFile\(pathname\) \{[^}]*bundledFile\(decoded, LOADING_ROOT\)/.test(mainSrc),
		'the loading screen can be served from somewhere other than the app');
	const resourcesSrc = fs.readFileSync(path.join(root, 'lib', 'resources.js'), 'utf8');
	assert(/const SITE = 'https:\/\/empanadas\.io'/.test(resourcesSrc), 'the screens can come from another host');
	assert(/sha256\(body\) !== entry\.sha256/.test(resourcesSrc), 'a fetched file is no longer checked against its hash');
	assert(!/['"]js['"],\s*['"]node['"]|\.node['"]/.test(resourcesSrc), 'native modules in the list of types');
});

check('the loading screen is packaged and has no inline script', () => {
	const html = fs.readFileSync(path.join(root, 'Content', 'Loading', 'index.html'), 'utf8');
	assert(!/<script(?![^>]*\ssrc=)[^>]*>/.test(html), 'inline script (the policy refuses it)');
	for (const file of ['index.html', 'loading.css', 'loading.js']) {
		assert(fs.existsSync(path.join(root, 'Content', 'Loading', file)), 'Content/Loading/' + file + ' is missing');
	}
});

check('the games only keep static files, never the saves', () => {
	const bundleSrc = fs.readFileSync(path.join(root, 'lib', 'gamebundle.js'), 'utf8');
	assert(/function isEligible\(/.test(bundleSrc), 'lib/gamebundle.js no longer decides what is kept');
	assert(/p\.startsWith\('\/Content\/'\)/.test(bundleSrc), 'kept files are no longer limited to /Content/');
});

check('csrf tokens stay in the main process', () => {
	assert(/function forShell\(body\)[\s\S]{0,200}delete out\.csrf/.test(mainSrc), 'forShell() no longer drops the csrf token');
	const answersSrc = fs.readFileSync(path.join(root, 'lib', 'answers.js'), 'utf8');
	assert(/csrf: ''/.test(answersSrc), 'lib/answers.js writes csrf tokens to disk');
});

check('every IPC call checks who is asking', () => {
	assert(/if \(!trusted\(event\)\)/.test(mainSrc), 'handle() no longer checks the sender');
	assert(/event\.sender === win\.webContents && url\.startsWith\(SHELL_ORIGIN \+ '\/'\)/.test(mainSrc),
		'isShellSender() no longer requires the app\'s own window and page');
	assert((mainSrc.match(/ipcMain\.handle\(/g) || []).length === 1, 'an IPC handler bypasses handle()');
});

check('the games\' preload offers nothing of the account', () => {
	const gamePreload = fs.readFileSync(path.join(root, 'Content', 'JS', 'game-preload.js'), 'utf8');
	for (const channel of ["'data:", "'session:", "'site:", "'external:", "'cache:"]) {
		assert(!gamePreload.includes(channel), 'Content/JS/game-preload.js exposes ' + channel);
	}
});

check('signing in to the app happens in the browser, with PKCE', () => {
	const signinSrc = fs.readFileSync(path.join(root, 'lib', 'signin.js'), 'utf8');
	assert(/createHash\('sha256'\)/.test(signinSrc), 'lib/signin.js no longer makes an S256 challenge');
	assert(/api\.redeemSignIn\(code, request\.verifier\)/.test(mainSrc), 'a sign-in code is redeemed without the verifier');
	assert(/shell\.openExternal\(request\.url\)/.test(mainSrc), 'the sign-in no longer opens in the browser');
});

check('signing out forgets the account in both sessions', () => {
	const start = mainSrc.indexOf('async function signOut()');
	assert(start >= 0, 'signOut() is gone from main.js');
	const body = mainSrc.slice(start, mainSrc.indexOf('\n}\n', start));
	assert(/clearSiteCookies\(session\.defaultSession\.cookies\)/.test(body) && /clearSiteCookies\(play\.cookies\)/.test(body),
		'signOut() no longer clears the account\'s cookies in both sessions');
	assert(/api\.signOut\(\)/.test(body), 'signOut() no longer tells the site');
});

check('the site\'s pages get the zoom where Electron reads it', () => {
	// zoomFactor is a webPreferences option; on the window options it is silently ignored.
	const start = mainSrc.indexOf('function siteWindowOptions()');
	assert(start >= 0, 'siteWindowOptions() is gone from main.js');
	const body = mainSrc.slice(start, mainSrc.indexOf('\n}\n', start));
	const prefs = body.slice(body.indexOf('webPreferences: {'), body.indexOf('\n\t\t},', body.indexOf('webPreferences: {')));
	assert(/zoomFactor:/.test(prefs), 'zoomFactor is not inside the site window\'s webPreferences');
});

// Toggle Full Screen showed twice in the View menu; NSFullScreenMenuItemEverywhere did not fix it (see buildAppMenu()).
check('the macOS View menu leaves Full Screen to macOS', () => {
	assert(!/role:\s*'togglefullscreen'/.test(mainSrc),
		'main.js has a togglefullscreen item again, which shows twice on macOS');
	assert(!/setUserDefault\('NSFullScreenMenuItemEverywhere'/.test(mainSrc),
		'main.js sets NSFullScreenMenuItemEverywhere, which stops macOS adding Enter Full Screen');
	assert(/removeUserDefault\('NSFullScreenMenuItemEverywhere'\)/.test(mainSrc),
		'main.js no longer clears the NSFullScreenMenuItemEverywhere left by older builds');
});

check('clearing the cache keeps cookies and saves', () => {
	assert(/handle\('cache:clear'/.test(mainSrc), "main.js no longer answers 'cache:clear'");
	const start = mainSrc.indexOf('async function clearAppCache()');
	assert(start >= 0, 'clearAppCache() is gone from main.js');
	const body = mainSrc.slice(start, mainSrc.indexOf('\n}\n', start));
	for (const kept of ['cookies', 'localstorage', 'indexdb', 'serviceworkers', 'cachestorage']) {
		assert(!body.includes("'" + kept + "'"), 'clearAppCache() now clears ' + kept);
	}
	assert(/clearStorageData\(\{ storages: \[/.test(body),
		'clearAppCache() calls clearStorageData() without naming storages, which clears everything');
});

check('the app\'s screens set a strict Content-Security-Policy', () => {
	assert(/http-equiv=["']Content-Security-Policy["']/i.test(htmlSrc), 'shell/index.html has no CSP meta tag');
	assert(/default-src\s+'none'/.test(htmlSrc), "the CSP does not start from default-src 'none'");
	assert(/script-src 'self'/.test(htmlSrc) && !/unsafe-inline|unsafe-eval/.test(htmlSrc), 'the CSP allows inline or eval\'d script');
	assert(/\['content-security-policy'\] = SHELL_CSP/.test(mainSrc), 'main.js no longer sends the CSP header with the app\'s page');
});

check('the app\'s screens put the site\'s words on the page as text', () => {
	for (const file of screens) {
		const src = fs.readFileSync(path.join(root, file), 'utf8');
		assert(!/\.innerHTML\s*=|insertAdjacentHTML|outerHTML\s*=|document\.write/.test(src), file + ' writes markup');
	}
});

const updaterSrc = fs.readFileSync(path.join(root, 'updater.js'), 'utf8');

check('the updater only follows checked URLs', () => {
	assert(/redirect:\s*'manual'/.test(updaterSrc), "net.request no longer uses redirect: 'manual'");
	assert(/requireAllowedUrl/.test(updaterSrc), 'no URL allowlist check before requesting');
});

check('the updater still requires a hash and a signature', () => {
	assert(/requireHash:\s*true/.test(updaterSrc), 'requireHash is not true');
	assert(/requireSignature:\s*true/.test(updaterSrc), 'requireSignature is not true');
});

check('the updater verifies a release signature before installing', () => {
	assert(/verifyReleaseSignature\(/.test(updaterSrc), 'no OpenPGP verification call');
	// Install happens only in offerInstall(): after the signature check for a fresh download, or after a recheck for a kept one (readyUpdateStillGood).
	const order = updaterSrc.indexOf('await verifyReleaseSignature');
	const install = updaterSrc.lastIndexOf('await offerInstall(ready)');
	assert(order > 0 && install > order,
		'the signature check does not run before the install step');
	assert(updaterSrc.split('await offerInstall(').length === 3,
		'offerInstall() is called from somewhere this check does not know');
	const kept = updaterSrc.indexOf('await readyUpdateStillGood(ready)');
	assert(kept > 0 && updaterSrc.indexOf('await offerInstall(ready)') > kept,
		'a kept download is offered without being checked again');
	const body = updaterSrc.slice(updaterSrc.indexOf('async function offerInstall('));
	const installing = updaterSrc.split("status: 'installing'").length - 1;
	assert(installing === 1 && body.indexOf("status: 'installing'") > 0,
		'something other than offerInstall() starts an install');
});

// Not failures: the app works without these, with a weaker trust story. Printed so the gap stays visible.
const keysFile = path.join(root, 'release-keys.json');
const notes = [];

if (!fs.existsSync(keysFile)) {
	notes.push('release-keys.json is missing, so the OpenPGP check is skipped at ' +
		'runtime. Add it with: node scripts/import-release-key.js <key.asc>');
} else {
	check('release-keys.json is well formed', () => {
		const keys = JSON.parse(fs.readFileSync(keysFile, 'utf8'));
		assert(Array.isArray(keys) && keys.length, 'no keys in the file');
		for (const key of keys) {
			assert(/^[0-9A-F]{40}$/.test(key.fingerprint || ''),
				'bad fingerprint: ' + key.fingerprint);
			assert(/^-----BEGIN PUBLIC KEY-----/.test(key.pem || ''), 'bad PEM');
			assert(!/PRIVATE/.test(key.pem), 'that is a PRIVATE key - do not commit it');
		}
	});
}

if (!/pinnedThumbprints:\s*\[\s*'/.test(updaterSrc)) {
	notes.push('no Authenticode thumbprint is pinned, so any certificate naming ' +
		'"Empanadas.io" is accepted. Pin one with: node scripts/thumbprint.js <installer.exe>');
}
if (/macTeamId:\s*null/.test(updaterSrc)) {
	notes.push('no macOS Team ID is pinned, so macOS updates will refuse to ' +
		'install. Pin one with: node scripts/thumbprint.js <Empanadas.io.app>');
}

console.log('packaging config');

const pkg = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8'));
const build = pkg.build || {};

check('appId is a structurally valid CFBundleIdentifier', () => {
	assert(typeof build.appId === 'string', 'build.appId is not set');
	assert(/^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$/.test(build.appId),
		'"' + build.appId + '" is not a usable CFBundleIdentifier');
});

check('appId is the reverse-DNS form of the homepage domain', () => {
	// Changing an appId after release breaks macOS update continuity and orphans stored data.
	const host = new URL(pkg.homepage).hostname.replace(/^www\./, '');
	const expectedPrefix = host.split('.').reverse().join('.');
	assert(build.appId === expectedPrefix || build.appId.startsWith(expectedPrefix + '.'),
		'"' + build.appId + '" does not start with "' + expectedPrefix +
		'" (reverse-DNS of ' + host + ')');
});

check('the macOS bundle id the updater pins matches the one being built', () => {
	// The updater refuses an update whose bundle identifier differs.
	const pinned = /macBundleId:\s*'([^']+)'/.exec(updaterSrc);
	assert(pinned, 'updater.js no longer sets macBundleId');
	assert(pinned[1] === build.appId,
		'updater pins ' + pinned[1] + ' but the build produces ' + build.appId);
});

check('uninstall behaviour is stated explicitly', () => {
	// Either value is defensible, but it must be a recorded decision: the default leaves a per-install identifier after uninstall.
	assert(build.nsis && typeof build.nsis.deleteAppDataOnUninstall === 'boolean',
		'build.nsis.deleteAppDataOnUninstall must be set explicitly, see SECURITY.md');
});

check('artifact names have no spaces', () => {
	// GitHub rewrites spaces in asset names to dots.
	const names = [build.artifactName, build.mac && build.mac.artifactName, build.dmg && build.dmg.artifactName];
	for (const name of names.filter(Boolean)) {
		assert(!/\s/.test(name), '"' + name + '" contains a space');
	}
});

check('mac category is a valid LSApplicationCategoryType', () => {
	const category = build.mac && build.mac.category;
	assert(category, 'build.mac.category is not set');
	assert(/^public\.app-category\.[a-z-]+$/.test(category),
		'"' + category + '" is not a public.app-category.* value');
});

check('mac entitlements file exists', () => {
	const entitlements = build.mac && build.mac.entitlements;
	assert(entitlements, 'build.mac.entitlements is not set');
	assert(fs.existsSync(path.join(root, entitlements)), entitlements + ' is missing');
});

check('mac hardened runtime is on', () => {
	assert(build.mac && build.mac.hardenedRuntime === true,
		'build.mac.hardenedRuntime must be true for notarization');
});

check('mac ships a zip target', () => {
	// What the updater installs from (a dmg can't install itself).
	const targets = (build.mac && build.mac.target) || [];
	const names = targets.map((t) => typeof t === 'string' ? t : t.target);
	assert(names.includes('zip'), 'no zip target: found ' + (names.join(', ') || 'none'));
});

check('version matches the updater asset pattern', () => {
	assert(/^\d+\.\d+\.\d+/.test(pkg.version), '"' + pkg.version + '" is not a semver core version');
});

check('main entry point exists', () => {
	assert(fs.existsSync(path.join(root, pkg.main)), pkg.main + ' is missing');
});

check('the packaged app includes what it needs at runtime and nothing else', () => {
	const files = build.files || ['**/*'];
	const excluded = files.filter((f) => f.startsWith('!')).map((f) => f.slice(1));
	// lib/ holds the signature verifier; test/ ships a public key that is not the release key.
	for (const needed of ['lib', 'release-keys.json', 'Content', 'shell']) {
		assert(!excluded.some((e) => needed === e || needed.startsWith(e + '/')),
			needed + ' is excluded from the package but is needed at runtime');
	}
	for (const unwanted of ['test', 'scripts', 'ios', 'docs', 'Poppins.ttf', 'Empanadas.io-iOS.xcworkspace']) {
		assert(excluded.includes(unwanted), unwanted + ' should not ship inside the app');
	}
});

check('icon exists and is large enough for icns', () => {
	const icon = path.join(root, (build.mac && build.mac.icon) || 'icon.png');
	assert(fs.existsSync(icon), icon + ' is missing');
	// Width and height are big-endian u32 at byte 16.
	const header = Buffer.alloc(24);
	const fd = fs.openSync(icon, 'r');
	fs.readSync(fd, header, 0, 24, 0);
	fs.closeSync(fd);
	const width = header.readUInt32BE(16);
	const height = header.readUInt32BE(20);
	assert(width >= 512 && height >= 512,
		'icon is ' + width + 'x' + height + ', electron-builder needs at least 512x512');
});

console.log('signature verification');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'pgp.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('lib/pgp.js test suite failed');
}

console.log('url policy');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'urls.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('lib/urls.js test suite failed');
}

console.log('window placement');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'windowstate.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('lib/windowstate.js test suite failed');
}

console.log('api and sign-in');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'api.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('lib/api.js, lib/signin.js and lib/answers.js test suite failed');
}

console.log('message notifications');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'messagenotes.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('lib/messagenotes.js test suite failed');
}

console.log('messages kept on this computer');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'sealedfile.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('lib/sealedfile.js and lib/dmcache.js test suite failed');
}

console.log('message search on this computer');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'dmsearch.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('lib/dmsearch.js test suite failed');
}

console.log('message history on a new device');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'dme2ee.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('lib/dme2ee.js history-transfer test suite failed');
}

console.log('games kept on this computer');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'games.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('lib/gamebundle.js, lib/gameprotocol.js and lib/cookiebridge.js test suite failed');
}

console.log('screens over the air');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'resources.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('lib/resources.js test suite failed');
}

console.log('screens on the site');

try {
	execFileSync(process.execPath, [path.join(root, 'scripts', 'check-site-screens.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push("the site's copy of the screens is not shell/: publish them or bump the version");
}

console.log('server status');

check('the status page is kept apart from the app', () => {
	const start = mainSrc.indexOf('function openStatusPage(');
	assert(start > 0, 'main.js no longer has openStatusPage()');
	const body = mainSrc.slice(start, mainSrc.indexOf('\nfunction ', start + 1));
	assert(/partition: STATUS_PARTITION/.test(body), 'the status page shares a session');
	assert(!/preload:/.test(body), 'the status page has a preload');
	assert(/sandbox: true/.test(body) && /contextIsolation: true/.test(body) && /nodeIntegration: false/.test(body),
		'the status page is not sandboxed');
	assert(/const STATUS_PARTITION = '(?!persist:)[^']+'/.test(mainSrc), 'the status page\'s session is kept on disk');
	assert(/function guardStatusPage\(contents\)[\s\S]{0,4000}setWindowOpenHandler[\s\S]{0,300}action: 'deny'/.test(mainSrc),
		'the status page may open windows');
});

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'serverstatus.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('lib/serverstatus.js test suite failed');
}

console.log('format');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'format.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('shell/js/format.js and shell/js/chart.js test suite failed');
}

console.log('unsent messages');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'outbox.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('shell/js/outbox.js and shell/js/messagechecks.js test suite failed');
}

console.log('links');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'routes.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('lib/routes.js test suite failed');
}

console.log('tower versus hub');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'versushub.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('lib/versushub.js test suite failed');
}

console.log('online status');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'presence.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('lib/presence.js test suite failed');
}

console.log('background spins');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'background.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('lib/background.js test suite failed');
}

// bridge.js runs in every iOS page; navigator.vibrate() and the page colour it reports are tested in a VM.
console.log('ios bridge');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'iosbridge.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('ios bridge.js test suite failed');
}

console.log('updater logic');

try {
	execFileSync(process.execPath, [path.join(root, 'test', 'updater.test.js')], { stdio: 'inherit' });
} catch (err) {
	failures.push('updater.js test suite failed');
}

for (const name of ['updateprompts', 'cookiebridge', 'badge', 'notices', 'toasts', 'files', 'strings']) {
	try {
		execFileSync(process.execPath, [path.join(root, 'test', name + '.test.js')], { stdio: 'inherit' });
	} catch (err) {
		failures.push(name + ' test suite failed');
	}
}

console.log('line endings');

check('shell/ uses LF (its hash must match the published set)', () => require('./check-eol').assertLf(path.join(root, 'shell')));

for (const file of require('./strings').outdated()) {
	notes.push(path.relative(root, file) + ' and the app\'s strings differ. The iOS workflow syncs them on a pull request, or run: ' +
		'npm run strings:sync');
}

console.log('');

for (const note of notes) {
	console.log('note: ' + note + '\n');
}

if (failures.length) {
	console.error(failures.length + ' check(s) failed:');
	for (const f of failures) console.error('  - ' + f);
	process.exit(1);
}

console.log('All checks passed.');
