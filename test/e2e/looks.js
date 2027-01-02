'use strict';

// Every screen in light and dark, wide and narrow, against the fake site: a screenshot of each, the contrast of every piece of text
// against the pixels behind it (WCAG AA), and controls without a name. Needs what run.js does.
//
//   xvfb-run -a -s "-screen 0 1440x960x24" node test/e2e/looks.js

const fs = require('fs');
const os = require('os');
const path = require('path');
const { createFakeSite } = require('./fakesite');
const { wait, until, certificate } = require('./helpers');

const root = path.join(__dirname, '..', '..');
const siteDir = path.resolve(process.env.EMPANADAS_SITE_DIR || path.join(root, '..', 'Empanadas-io', 'html'));
const out = path.resolve(process.env.E2E_OUT || path.join(__dirname, 'out', 'looks'));
const port = Number(process.env.E2E_PORT || 8443);
const only = process.env.LOOKS ? process.env.LOOKS.split(',') : null;

const GROUP = '9f00aa00-0001-4000-8000-000000000000';
const SPIN_QUEEN = 'empanadas-io://profile/ab12cd34-1111-4111-8111-111111111111';

// In the page. Text first, with its colour as drawn; the pixels behind come from a second picture without any.
function collect() {
	const seen = (el) => {
		const r = el.getBoundingClientRect();
		return r.width > 0 && r.height > 0 && r.bottom > 0 && r.right > 0 && r.top < innerHeight && r.left < innerWidth && getComputedStyle(el).visibility === 'visible';
	};
	const opacity = (el) => { let o = 1; for (let e = el; e; e = e.parentElement) o *= Number(getComputedStyle(e).opacity); return o; };
	const nameOf = (el) => el.localName + [...el.classList].map((c) => '.' + c).join('');
	const where = (el) => [el.parentElement && el.parentElement.parentElement, el.parentElement, el].filter(Boolean).map(nameOf).join(' > ');
	const off = (el) => !!el.closest(':disabled, [aria-disabled="true"], [inert]') || !!(el.closest('label') && el.closest('label').querySelector(':disabled'));
	const onTop = (el, x, y) => { const at = document.elementFromPoint(x, y); return !!at && (at === el || el.contains(at)); };
	const text = [];
	const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
	while (walker.nextNode()) {
		const node = walker.currentNode;
		const el = node.parentElement;
		if (!node.textContent.trim() || !/[\p{L}\p{N}]/u.test(node.textContent) || el.closest('.sr-only, svg, script, style') || off(el) || !seen(el) || opacity(el) < .05) continue;
		const range = document.createRange();
		range.selectNodeContents(node);
		const style = getComputedStyle(el);
		const boxes = [...range.getClientRects()].filter((r) => r.width > 2 && r.height > 2 && [.02, .5, .98].every((x) => [.1, .9].every((y) => onTop(el, r.left + r.width * x, r.top + r.height * y)))).map((r) => [r.left, r.top, r.width, r.height]);
		if (!boxes.length) continue;
		const px = parseFloat(style.fontSize);
		text.push({ says: node.textContent.trim().slice(0, 40), where: where(el), color: style.color, opacity: opacity(el), large: px >= 24 || (px >= 18.66 && Number(style.fontWeight) >= 700), boxes });
	}
	const nameless = [...document.querySelectorAll('button, a[href], input, select, textarea, [role="button"]')].filter((el) => seen(el) && !(el.getAttribute('aria-label') || el.labels?.length || el.title || el.textContent.trim() || el.getAttribute('aria-labelledby'))).map(where);
	const small = [...document.querySelectorAll('button, a[href], input:not([type=checkbox])')].filter((el) => { const r = el.getBoundingClientRect(); return seen(el) && Math.min(r.width, r.height) < 24 && !el.closest('p, .post-body, .row-open'); }).map((el) => where(el) + ' ' + Math.round(el.getBoundingClientRect().width) + 'x' + Math.round(el.getBoundingClientRect().height));
	const spills = document.getElementById('content').scrollWidth > document.getElementById('content').clientWidth + 1;
	return { text, nameless, small, spills };
}

async function measure([items, picture]) {
	const image = new Image();
	image.src = 'data:image/png;base64,' + picture;
	await image.decode();
	const canvas = new OffscreenCanvas(image.naturalWidth, image.naturalHeight);
	const g = canvas.getContext('2d', { willReadFrequently: true });
	g.drawImage(image, 0, 0);
	const scale = image.naturalWidth / innerWidth;
	const pixels = g.getImageData(0, 0, canvas.width, canvas.height);
	const probe = new OffscreenCanvas(1, 1).getContext('2d', { willReadFrequently: true });
	const rgba = (color) => { probe.clearRect(0, 0, 1, 1); probe.fillStyle = color; probe.fillRect(0, 0, 1, 1); const [r, gr, b, a] = probe.getImageData(0, 0, 1, 1).data; return [r, gr, b, a / 255]; };
	const channel = (v) => (v / 255 <= .04045 ? v / 255 / 12.92 : ((v / 255 + .055) / 1.055) ** 2.4);
	const light = ([r, gr, b]) => .2126 * channel(r) + .7152 * channel(gr) + .0722 * channel(b);
	const low = [];
	for (const item of items) {
		const [r, gr, b, a] = rgba(item.color);
		const alpha = a * item.opacity;
		const found = [];
		for (const [x, y, w, h] of item.boxes) {
			for (let i = 0; i < 12; i++) {
				for (const j of [.25, .5, .75]) {
					const at = (Math.min(pixels.height - 1, Math.max(0, Math.round((y + h * j) * scale))) * pixels.width + Math.min(pixels.width - 1, Math.max(0, Math.round((x + w * (i + .5) / 12) * scale)))) * 4;
					const back = [pixels.data[at], pixels.data[at + 1], pixels.data[at + 2]];
					const front = [r, gr, b].map((v, k) => v * alpha + back[k] * (1 - alpha));
					const [hi, lo] = [light(front), light(back)].sort((m, n) => n - m);
					found.push([(hi + .05) / (lo + .05), back]);
				}
			}
		}
		found.sort((m, n) => m[0] - n[0]);
		const [ratio, back] = found[Math.floor(found.length * .1)];
		if (ratio < (item.large ? 3 : 4.5)) low.push({ ratio: Math.round(ratio * 100) / 100, says: item.says, where: item.where, color: item.color, back: 'rgb(' + back.join(', ') + ')' });
	}
	return low;
}

const BARE = '*, *::before, *::after { color: transparent !important; -webkit-text-fill-color: transparent !important; text-shadow: none !important; caret-color: transparent !important; animation: none !important; transition: none !important; } svg:not(.chart svg), .emoji { visibility: hidden !important; }';

async function main() {
	const { _electron } = require('playwright');
	fs.mkdirSync(out, { recursive: true });
	const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'empanadas-looks-'));
	certificate(tmp);
	const site = createFakeSite({ siteDir, certDir: tmp });
	await site.listen(port);
	const asRoot = typeof process.getuid === 'function' && process.getuid() === 0;
	const electronApp = await _electron.launch({
		executablePath: require(path.join(root, 'node_modules', 'electron')),
		args: [...(asRoot ? ['--no-sandbox'] : []), path.join(__dirname, 'app'), '--no-update'],
		env: Object.assign({}, process.env, { E2E_PORT: String(port), E2E_USER_DATA: path.join(tmp, 'userData') })
	});
	const problems = new Map();
	const note = (what, screen) => problems.set(what, (problems.get(what) || new Set()).add(screen));
	try {
		const win = await electronApp.firstWindow();
		win.on('pageerror', (err) => note('error: ' + err, 'page'));
		const openLink = (link) => electronApp.evaluate(({ app }, url) => app.emit('second-instance', {}, ['electron', url], '/'), link);
		const nav = (label) => win.click('.sidebar .nav-item[data-screen="' + label + '"]');
		const theme = (name) => win.emulateMedia({ colorScheme: name });
		const resize = (width) => electronApp.evaluate(({ BrowserWindow }, w) => {
			const shell = BrowserWindow.getAllWindows().find((x) => x.webContents.getURL().startsWith('app://shell'));
			shell.setMinimumSize(400, 400);
			shell.setContentSize(w, 780);
		}, width);
		const banner = (notice) => electronApp.evaluate(({ BrowserWindow }, n) => BrowserWindow.getAllWindows().find((w) => w.webContents.getURL().startsWith('app://shell')).webContents.send('native:banner', n), notice);
		const axe = process.env.AXE ? fs.readFileSync(process.env.AXE, 'utf8') : null;

		// Both themes, from where the screen is.
		const look = async (name, themes = ['light', 'dark']) => {
			for (const t of themes) {
				await theme(t);
				await win.mouse.move(5, 5);
				await wait(450);
				const screen = name + '-' + t;
				const shot = await win.screenshot({ path: path.join(out, screen + '.png'), animations: 'disabled' });
				const { text, nameless, small, spills } = await win.evaluate(collect);
				const style = await win.evaluate((css) => { const s = new CSSStyleSheet(); s.replaceSync(css); document.adoptedStyleSheets = [s]; return 1; }, BARE);
				const bare = style && await win.screenshot({ animations: 'disabled' });
				await win.evaluate(() => { document.adoptedStyleSheets = []; });
				for (const low of await win.evaluate(measure, [text, bare.toString('base64')])) note('contrast ' + low.ratio + ' ' + low.color + ' on ' + low.back + ' "' + low.says + '" ' + low.where, screen);
				for (const el of nameless) note('no name: ' + el, screen);
				for (const el of small) note('small: ' + el, screen);
				if (spills) note('wider than the window', screen);
				if (axe) {
					await win.evaluate((src) => { if (!window.axe) (0, eval)(src); }, axe).catch((err) => note('axe: ' + String(err).slice(0, 120), screen));
					const found = await win.evaluate(() => window.axe && window.axe.run(document, { rules: { 'color-contrast': { enabled: false } } }).then((r) => r.violations.flatMap((v) => v.nodes.map((n) => v.id + ': ' + n.target.join(' ') + ' - ' + v.help)))).catch(() => []);
					for (const f of found || []) note('axe ' + f, screen);
				}
			}
		};
		const scrollTo = async (selector) => {
			await win.evaluate((s) => { const el = [...document.querySelectorAll(s)].pop(); if (el) el.scrollIntoView({ block: 'start' }); }, selector);
			await wait(150);
		};

		const screens = {
			welcome: async () => { await win.waitForSelector('.welcome', { timeout: 20000 }); await look('welcome'); },
			about: async () => { await look('about-messages'); },
			home: async () => {
				await nav('home');
				await win.waitForSelector('.chart');
				await wait(1500);
				await look('home');
				await scrollTo('.home .chart');
				await look('home-lower');
			},
			games: async () => { await nav('games'); await win.waitForSelector('.game-card'); await look('games'); },
			leaderboard: async () => {
				await nav('leaderboard');
				await win.waitForSelector('.list-row.me');
				await look('leaderboard');
				await win.click('.board-place:has-text("Goop")');
				await win.click('.board-scope button:has-text("This Week")');
				await look('leaderboard-weekly');
			},
			friends: async () => {
				await nav('friends');
				await win.waitForSelector('text=Your Friends');
				await win.fill('input[type=search]', 'spin');
				await win.waitForSelector('text=Results for');
				await look('friends');
				await win.fill('input[type=search]', '');
			},
			profile: async () => {
				await nav('profile');
				await win.waitForSelector('.profile-head');
				await wait(600);
				await look('profile');
				await openLink(SPIN_QUEEN);
				await win.waitForSelector('text=Challenge');
				await look('profile-friend');
			},
			messages: async () => {
				await nav('messages');
				await win.waitForSelector('.dm-sheet .dm-conv');
				await wait(900);
				await look('messages');
				await win.click('.dm-conv');
				await win.waitForSelector('.dm-bubble');
				await wait(900);
				await look('messages-open');
				const state = site.state, others = state.FRIENDS.map((f) => f[0]);
				state.groups.set(GROUP, { name: 'Flappy Fridays', owner: others[0], state: 'member', members: others.slice() });
				if (!state.messages.has(GROUP)) for (const who of [others[0], others[0], others[1]]) await state.inGroup(GROUP, who, 'same time as last week?');
				await win.keyboard.press('Escape');
				await win.waitForSelector('.dm-layer', { state: 'detached' });
				await nav('messages');
				await win.click('.dm-conv:has-text("Flappy Fridays")');
				await win.waitForSelector('.dm-sender');
				await wait(900);
				await look('messages-group');
				await win.keyboard.press('Escape');
				await win.waitForSelector('.dm-layer', { state: 'detached' });
			},
			settings: async () => {
				await win.click('.nav-account');
				await win.waitForSelector('.setting:has-text("Game Recaps")');
				await look('settings');
				for (const [name, title] of [['privacy', 'Privacy'], ['updates', 'Updates'], ['notifications', 'Notifications'], ['storage', 'Storage'], ['about', 'About This App'], ['end', 'Empanadas.io']]) {
					await win.evaluate((t) => [...document.querySelectorAll('.settings-group > h2')].find((el) => el.textContent === t).scrollIntoView({ block: 'start' }), title);
					await look('settings-' + name);
				}
			},
			dialog: async () => {
				await win.click('.nav-account');
				await win.click('.setting:has-text("Sign Out") button');
				await win.waitForSelector('.modal');
				await look('dialog-sign-out');
				await win.keyboard.press('Escape');
				await win.click('.setting:has-text("Delete Account") button');
				await win.waitForSelector('.modal');
				await look('dialog-delete');
				await win.keyboard.press('Escape');
			},
			gift: async () => {
				site.state.rewards = [{ id: 7, title: '', message: 'Thanks for playing! Have a snack on me.', items: [
					{ kind: 'peppers', amount: 500, label: 'Peppers', game: null }, { kind: 'spins', amount: 2500, label: 'Spins', game: 'spin' },
					{ kind: 'auto_spinners', amount: 3, label: 'Auto Spinners', game: 'spin' }, { kind: 'pumpkins', amount: 20, label: 'Pumpkins', game: null }] }];
				await nav('games');
				await nav('home');
				await win.waitForSelector('.gift');
				await look('gift');
				await win.click('.gift .btn.primary');
				await win.waitForSelector('.gift.is-claimed');
				await look('gift-claimed');
				await win.keyboard.press('Escape');
			},
			savepoints: async () => {
				await win.click('.nav-account');
				await win.click('.setting:has-text("Manage Game Data") button');
				await wait(900);
				await look('savepoints');
			},
			updates: async () => { await openLink('empanadas-io://updates'); await wait(1200); await look('updates'); },
			feedback: async () => { await openLink('empanadas-io://feedback'); await wait(900); await look('feedback'); },
			banners: async () => {
				await nav('games');
				await banner({ key: 'a', title: 'Friend Request', body: 'NewChallenger wants to be your friend.', route: { screen: 'friends' }, picture: '/pfp/lg/new.png', friend: 'ab12cd34-4444-4444-8444-444444444444' });
				await banner({ key: 'b', title: 'SpinQueen beat your Flappy best', body: '1,251 to your 87. Time to take it back?', route: { screen: 'leaderboard' }, picture: '/pfp/lg/SpinQueen.png' });
				await banner({ key: 'c', title: 'Tower Challenge', body: 'SpinQueen challenged you to Tower Versus.', answers: ['Accept', 'Decline'], lasts: 30000 });
				await win.waitForSelector('.heads-up');
				await win.evaluate(() => document.querySelector('.heads-up-open').focus());
				await look('banners');
				await win.evaluate(() => document.querySelectorAll('.heads-up').forEach((el) => el.remove()));
			},
			narrow: async () => {
				await resize(680);
				await wait(400);
				try {
					for (const screen of ['home', 'games', 'leaderboard', 'friends', 'profile']) { await nav(screen); await wait(900); await look('narrow-' + screen); }
				} finally {
					await resize(1180);
				}
			}
		};

		if (!only || only.includes('welcome')) await screens.welcome();
		await win.waitForSelector('.welcome', { timeout: 20000 });
		await win.click('text=Yup! Sign In');
		const opened = await until('the browser to open', async () => (await electronApp.evaluate(() => global.__e2eOpened))[0]);
		await openLink('empanadas-io://signin?code=' + site.mint(new URL(opened).searchParams.get('challenge')));
		await win.waitForSelector('.greeting', { timeout: 20000 });
		if (await win.locator('.about-messages').count()) {
			if (!only || only.includes('about')) await screens.about();
			await win.click('.about-messages .about-done');
		}
		for (const [name, run] of Object.entries(screens)) {
			if (['welcome', 'about'].includes(name) || (only && !only.includes(name))) continue;
			await run().catch((err) => note('could not open ' + name + ': ' + String(err.message).split('\n')[0], name));
		}
	} finally {
		await electronApp.close().catch(() => {});
		await site.close?.();
		fs.rmSync(tmp, { recursive: true, force: true });
	}
	for (const [what, where] of [...problems].sort()) console.log(what + '  [' + [...where].join(', ') + ']');
	console.log('\n' + problems.size + ' problem(s); screenshots in ' + out);
	process.exitCode = problems.size ? 1 : 0;
}

main().catch((err) => {
	console.error(err);
	process.exit(1);
});
