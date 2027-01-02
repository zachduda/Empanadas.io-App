'use strict';

// Drives the whole app end to end against a fake empanadas.io: sign in
// through the browser hand-off, every screen, a game played from the copy
// kept on disk (online, and again with the site unreachable), and sign out.
// Screenshots of each step go to E2E_OUT (default: test/e2e/out).
//
//   xvfb-run -a -s "-screen 0 1440x960x24" node test/e2e/run.js
//
// Playwright (npm install --no-save playwright), for its Electron driver,
// xdotool to move the pointer, ImageMagick for the screenshots, and gpg to
// sign the screens the fake site publishes.

const assert = require('assert');
const { execFileSync } = require('child_process');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { createFakeSite, SHELL_API } = require('./fakesite');
const { wait, until, certificate, createSteps } = require('./helpers');
const pgp = require('../../lib/pgp');

const root = path.join(__dirname, '..', '..');
const siteDir = path.resolve(process.env.EMPANADAS_SITE_DIR || path.join(root, '..', 'Empanadas-io', 'html'));
const out = path.resolve(process.env.E2E_OUT || path.join(__dirname, 'out'));
const port = Number(process.env.E2E_PORT || 8443);
const { step, results } = createSteps();

// The app only takes screens signed by a release key: this run's own, which app/entry.js trusts.
function releaseKey(dir) {
	const home = path.join(dir, 'gpg');
	const file = path.join(dir, 'release-keys.json');
	fs.mkdirSync(home, { mode: 0o700 });
	const gpg = (args, input) => execFileSync('gpg', ['--homedir', home, '--batch', '--yes', ...args], { input, stdio: ['pipe', 'pipe', 'ignore'] });
	gpg(['--pinentry-mode', 'loopback', '--passphrase', '', '--quick-generate-key', 'e2e', 'rsa2048', 'sign', '1d']);
	fs.writeFileSync(file, JSON.stringify(pgp.parsePublicKeys(gpg(['--export']))));
	return {
		file,
		sign: (statement) => gpg(['--detach-sign', '--digest-algo', 'SHA256'], statement),
		close: () => execFileSync('gpgconf', ['--homedir', home, '--kill', 'gpg-agent'], { stdio: 'ignore' })
	};
}

async function main() {
	const { _electron } = require('playwright');
	if (!fs.existsSync(path.join(siteDir, 'spin.html'))) throw new Error('no site checkout at ' + siteDir + ' (set EMPANADAS_SITE_DIR)');
	fs.mkdirSync(out, { recursive: true });
	const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'empanadas-e2e-'));
	certificate(tmp);
	const key = releaseKey(tmp);
	const site = createFakeSite({ siteDir, certDir: tmp, sign: key.sign });
	await site.listen(port);

	// A deploy since the app shipped: the app should fetch it behind the loading screen and show it.
	const css = fs.readFileSync(path.join(root, 'shell', 'app.css'), 'utf8');
	site.state.resourceOverrides.set('app.css', css + '\n:root { --e2e-over-the-air: deployed; }\n');
	site.state.resourcesDelay = 2000;

	const userData = path.join(tmp, 'userData');
	const asRoot = typeof process.getuid === 'function' && process.getuid() === 0;
	const electronApp = await _electron.launch({
		executablePath: require(path.join(root, 'node_modules', 'electron')),
		// Electron won't start as root with its sandbox on, as in a container. Never in the app itself.
		args: [...(asRoot ? ['--no-sandbox'] : []), path.join(__dirname, 'app'), '--no-update'],
		env: Object.assign({}, process.env, { E2E_PORT: String(port), E2E_USER_DATA: userData, E2E_RELEASE_KEYS: key.file, ELECTRON_ENABLE_LOGGING: '1', EMPANADAS_RESOURCES: 'on' })
	});

	const consoleErrors = [];
	const win = await electronApp.firstWindow();
	// The photo step asks for one with a made-up key, to be refused.
	win.on('console', (msg) => { if (msg.type() === 'error' && !msg.location().url.endsWith('/__photo?m=1&k=x')) consoleErrors.push(msg.text()); });
	win.on('pageerror', (err) => consoleErrors.push(String(err)));

	const shot = async (name) => {
		await wait(350);
		const b = await electronApp.evaluate(({ BrowserWindow }) => {
			const w = BrowserWindow.getAllWindows().find((x) => x.webContents.getURL().startsWith('app://shell'));
			return w ? w.getContentBounds() : null;
		});
		const file = path.join(out, name + '.png');
		if (b && process.env.DISPLAY) {
			execFileSync('import', ['-window', 'root', '-crop', b.width + 'x' + b.height + '+' + b.x + '+' + b.y, '+repage', file]);
		} else {
			await win.screenshot({ path: file });
		}
	};

	const requests = (p) => site.state.requests.filter((r) => r.path === p);
	const nav = (label) => win.click('.sidebar .nav-item:has-text("' + label + '")');
	const openLink = (link) => electronApp.evaluate(({ app }, url) => app.emit('second-instance', {}, ['electron', url], '/'), link);
	const signInFrom = (address) => openLink('empanadas-io://signin?code=' + site.mint(new URL(address).searchParams.get('challenge')));
	const mouseBack = async () => {
		const b = await electronApp.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find((x) => x.webContents.getURL().startsWith('app://shell')).getContentBounds());
		execFileSync('xdotool', ['mousemove', String(b.x + 700), String(b.y + 400), 'click', '8']);
		await wait(700);
	};
	// Native menus can't be clicked from here: the next one to pop up picks the item starting with label.
	const pickFromMenu = (label) => electronApp.evaluate(({ Menu }, wanted) => {
		const build = Menu.buildFromTemplate;
		Menu.buildFromTemplate = (template) => {
			const menu = build.call(Menu, template);
			menu.popup = ({ callback } = {}) => {
				Menu.buildFromTemplate = build;
				template.find((item) => item.label && item.label.startsWith(wanted)).click();
				if (callback) callback();
			};
			return menu;
		};
	}, label);

	await step('the loading screen shows while the screens are checked against the site', async () => {
		assert.match(win.url(), /^app:\/\/loading\//, 'the window did not open on the loading screen');
		await win.waitForSelector('#logo');
		await win.waitForSelector('#status:has-text("Checking for updates")');
		await wait(900);
		await win.screenshot({ path: path.join(out, '00-loading.png') });
		site.state.resourcesDelay = 0;
		await win.waitForURL(/^app:\/\/shell\//, { timeout: 20000 });
		const listed = requests('/v2/app/resources.php');
		assert.strictEqual(listed.length, 1, 'the site was asked ' + listed.length + ' times for the list');
		assert.strictEqual(listed[0].query, '?shell=' + SHELL_API);
		const fetched = site.state.requests.filter((r) => r.path.startsWith('/Content/Desktop/v' + SHELL_API + '/'));
		assert.ok(fetched.length >= 15, 'only ' + fetched.length + ' files fetched');
		assert.ok(fetched.every((r) => /^\?v=[0-9a-f]{64}$/.test(r.query)), 'a file was fetched without its hash');
	});

	await step('the screens are the site\'s copy, with its change', async () => {
		await win.waitForSelector('.welcome', { timeout: 20000 });
		const marker = await win.evaluate(() => getComputedStyle(document.documentElement).getPropertyValue('--e2e-over-the-air').trim());
		assert.strictEqual(marker, 'deployed', 'the stylesheet deployed on the site is not the one showing');
		const status = await win.evaluate(() => window.native.resources.status());
		assert.ok(status.serving && status.serving === status.kept, 'not serving the kept set: ' + JSON.stringify(status));
		assert.strictEqual(await win.evaluate(() => typeof window.native.ready), 'function');
	});

	await step('opens on the welcome screen when signed out', async () => {
		await win.waitForSelector('.welcome', { timeout: 20000 });
		await win.waitForSelector('text=Got an account?');
		await shot('01-welcome');
	});

	let opened = null;
	await step('Log In opens the sign-in in the browser with a PKCE challenge', async () => {
		await win.click('text=Yup! Sign In');
		opened = await until('the browser to open', async () => (await electronApp.evaluate(() => global.__e2eOpened))[0]);
		const url = new URL(opened);
		assert.strictEqual(url.origin + url.pathname, 'https://empanadas.io/v2/auth/app.php');
		assert.match(url.searchParams.get('challenge'), /^[A-Za-z0-9_-]{43}$/);
		assert.strictEqual(url.searchParams.get('mode'), 'login');
		await win.waitForSelector('text=Finish in your browser');
		await shot('02-waiting-for-browser');
	});

	await step('a sign-in link for someone else\'s challenge signs nobody in', async () => {
		const wrong = site.mint(crypto.randomBytes(32).toString('base64url'));
		await openLink('empanadas-io://signin?code=' + wrong);
		await win.waitForSelector('.welcome .error', { timeout: 15000 });
		assert.ok(!site.state.sessions.size, 'a session was made');
	});

	const openedBeyond = (count) => until('the browser to open again', async () => {
		const list = await electronApp.evaluate(() => global.__e2eOpened);
		return list.length > count ? list : null;
	});

	await step('a sign-in that can\'t reach the site says so, and the browser can be opened again', async () => {
		await win.click('text=Yup! Sign In');
		const first = await openedBeyond(1);
		site.state.down = true;
		await signInFrom(first[first.length - 1]);
		await win.waitForSelector('.welcome .error', { timeout: 15000 });
		site.state.down = false;
		await win.click('text=Open the Browser Again');
		await openedBeyond(first.length);
		await win.waitForSelector('text=Finish in your browser');
		assert.strictEqual(await win.locator('.welcome .error').count(), 0, 'the old error still shows');
		await win.click('.welcome >> text=Cancel');
		await win.waitForSelector('text=Yup! Sign In');
	});

	await step('the browser\'s empanadas-io://signin link signs the app in', async () => {
		const before = (await electronApp.evaluate(() => global.__e2eOpened)).length;
		await win.click('text=Yup! Sign In');
		const all = await openedBeyond(before);
		await signInFrom(all[all.length - 1]);
		await win.waitForSelector('.greeting', { timeout: 20000 });
		if (await win.locator('.about-messages').count()) {
			await wait(400);
			await shot('02-about-messages');
			await win.keyboard.press('Escape');
			assert.strictEqual(await win.locator('.about-messages').count(), 1, 'Escape closed About Messages on a new install');
			await win.click('.about-messages .about-done');
			assert.strictEqual(await win.locator('.about-messages').count(), 0, 'Got It did not close About Messages');
		}
		assert.strictEqual(site.state.sessions.size, 1);
		const dash = requests('/v2/app/dashboard.php').pop();
		assert.ok(dash, 'the dashboard was not asked for at /v2/app/');
		assert.strictEqual(site.state.requests.filter((r) => r.path.startsWith('/v2/ios/')).length, 0, 'the app used the old /v2/ios/ address');
		assert.match(dash.cookie, /UAK=sess/, 'the dashboard was asked for without the session');
		assert.match(dash.ua, /empanadas\.io\/2\.0\.0/i, 'the app does not name itself in its user agent');
		await win.waitForSelector('.chart');
		await wait(1800);
		await shot('03-home');
		assert.strictEqual(await win.locator('.home .app-alert.warning:has-text("Maintenance Tonight")').count(), 1, 'the alert for Home is not on Home');
		assert.strictEqual(await win.locator('.home .app-alert.info').count(), 0, 'the alert for Settings is on Home');

		await win.waitForSelector('.home .xp-parts .breakdown .item');
		assert.deepStrictEqual(
			await win.locator('.home .xp-parts .item > span:first-child').allTextContents(),
			['Lifetime Spins', 'Flappy Highscore', 'Tower Highscore', 'Account Longevity'], 'the breakdown on Home is not the dashboard\'s');
		assert.strictEqual(await win.locator('.home :text("See What Earned It")').count(), 0, 'the See What Earned It button is back');
		assert.strictEqual(requests('/v2/app/profile.php').length, 0, 'Home asked for the profile as well as the dashboard');
		assert.strictEqual(await win.locator('.home .mini-game .game-art svg.game-glyph').count(), 4, 'a game has no symbol');
		assert.strictEqual(await win.locator('.home .game-art img').count(), 0, 'a game still shows a picture');
		await win.waitForSelector('.home .daily-card .daily-claim');
		assert.strictEqual(await win.locator('.home .daily-day').count(), 7, 'the week is not seven days');
		assert.strictEqual(await win.locator('.home .daily-day.is-done').count(), 3, 'the days claimed are not lit');
		await shot('03-home-daily');
		assert.strictEqual(await win.locator('.nav-daily').count(), 1, 'the sidebar does not offer it');
		await win.click('.home .daily-claim');
		await win.waitForSelector('.home .daily-wait', { timeout: 10000 });
		assert.strictEqual(await win.locator('.nav-daily').count(), 0, 'the sidebar still offers it');
		assert.strictEqual(await win.locator('.home .daily-day.is-done').count(), 4, 'today was not lit');
		assert.match(await win.locator('.home .daily-streak').textContent(), /4-Day Streak/);
		assert.match(await win.locator('.home .daily-wait').textContent(), /Next reward in 5h 1[12]m/);
		const claimed = requests('/v2/app/daily.php');
		assert.strictEqual(claimed.length, 1, 'the claim was not asked for once');
		assert.match(claimed[0].cookie, /UAK=sess/, 'the claim went without the session');
		await win.waitForSelector('.toast.success');
		await wait(900);
		await shot('03-home-daily-claimed');
		await win.evaluate(() => { document.getElementById('content').scrollTop = 1e6; });
		await shot('03-home-experience');
		await win.evaluate(() => { document.getElementById('content').scrollTop = 0; });
		if (process.env.E2E_DARK) {
			await win.emulateMedia({ colorScheme: 'dark' });
			await nav('Games');
			await nav('Home');
			await wait(1800);
			await shot('03-home-dark');
			await win.emulateMedia({ colorScheme: 'light' });
		}
	});

	await step('a refresh changes only what is new: the rest, and the focus, stays', async () => {
		const parts = '.home-hero, .tile, .mini-game, .friend-chip, .chart, .daily-card, .sidebar .nav-item, .sidebar .nav-friend';
		await win.evaluate((selector) => { for (const el of document.querySelectorAll(selector)) el.e2eKept = true; }, parts);
		await win.focus('.friend-chip:nth-child(2)');
		const asked = requests('/v2/app/dashboard.php').length;
		await electronApp.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find((x) => x.webContents.getURL().startsWith('app://shell')).webContents.send('native:refresh'));
		await until('the dashboard to be asked for again', () => requests('/v2/app/dashboard.php').length > asked);
		await wait(1000);
		const redrawn = await win.evaluate((selector) => [...document.querySelectorAll(selector)].filter((el) => !el.e2eKept).map((el) => el.className), parts);
		assert.deepStrictEqual(redrawn, [], 'drawn again though nothing changed');
		assert.ok(await win.evaluate(() => document.activeElement === document.querySelectorAll('.friend-chip')[1]), 'the focus was lost');
	});

	await step('a reward from Jeff pops up with a new dashboard, and is claimed once', async () => {
		const ask = () => electronApp.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find((x) => x.webContents.getURL().startsWith('app://shell')).webContents.send('native:refresh'));
		const gift = (id, title, items) => ({ id, title, message: 'Thanks for playing! Have a snack on me.', items });
		const peppers = { kind: 'peppers', amount: 500, label: 'Peppers', game: null };
		site.state.rewards = [
			gift(7, '', [peppers, { kind: 'spins', amount: 2500, label: 'Spins', game: 'spin' }, { kind: 'auto_spinners', amount: 3, label: 'Auto Spinners', game: 'spin' }]),
			gift(8, 'Sorry about the outage', [peppers])
		];
		await ask();
		await win.waitForSelector('.gift h2:has-text("Jeff sent you a gift!")', { timeout: 10000 });
		assert.deepStrictEqual(await win.locator('.gift-items b').allTextContents(), ['+500', '+2,500', '+3']);
		assert.ok(await win.evaluate(() => document.querySelector('.gift-jeff').naturalWidth > 0), 'Jeff did not load');
		assert.ok(await win.evaluate(() => document.activeElement.textContent === 'Claim'), 'Claim has no focus');
		await shot('03-gift');
		await win.keyboard.press('Enter');
		await win.waitForSelector('.gift.is-claimed');
		await wait(700);
		await shot('03-gift-claimed');
		assert.deepStrictEqual(site.state.claimedRewards, [7]);
		assert.match(requests('/v2/app/rewards.php')[0].cookie, /UAK=sess/, 'the claim went without the session');
		await win.click('.gift .btn:has-text("Thanks, Jeff!")');
		await win.waitForSelector('.gift h2:has-text("Sorry about the outage")');
		if (process.env.E2E_DARK) {
			await win.emulateMedia({ colorScheme: 'dark' });
			await shot('03-gift-dark');
			await win.emulateMedia({ colorScheme: 'light' });
		}
		await win.keyboard.press('Escape');
		await until('the dialog to go', async () => await win.locator('.gift').count() === 0);
		const asked = requests('/v2/app/dashboard.php').length;
		await ask();
		await until('the dashboard to be asked for again', () => requests('/v2/app/dashboard.php').length > asked);
		await wait(1500);
		assert.strictEqual(await win.locator('.gift').count(), 0, 'one put off came back');
		assert.ok(await win.evaluate(() => !document.getElementById('app').inert), 'the app is still held behind it');
		site.state.rewards = [];
	});

	await step('the mouse\'s back button goes back, and stops at the first screen', async () => {
		await mouseBack();
		assert.match(win.url(), /^app:\/\/shell\//, 'it left the screens');
		await win.click('.sidebar .nav-friend:not(.empty)');
		await win.waitForSelector('.profile-head');
		await wait(400);
		await mouseBack();
		await win.waitForSelector('.greeting');
		assert.match(win.url(), /^app:\/\/shell\//, 'it left the screens');
	});

	await step('the games are downloaded to this computer', async () => {
		const status = await until('the games to download', async () => {
			const s = await win.evaluate(() => window.native.games.status());
			return s && !s.syncing && s.games.spin.ready && s.games.flappy.ready && s.games.tower.ready && s.games.goop.ready ? s : null;
		}, 60000);
		assert.ok(status.files > 30, 'only ' + status.files + ' files');
		console.log('        ' + status.files + ' files, ' + Math.round(status.bytes / 1024) + ' KB' + (status.lastError ? ' (' + status.lastError + ')' : ''));
	});

	await step('Games', async () => {
		await nav('Games');
		await win.waitForSelector('.game-card');
		await win.waitForSelector('.game-card .offline-mark.ready');
		assert.strictEqual(await win.locator('.game-card .game-art svg.game-glyph').count() >= 4, true, 'the games have no symbols');
		assert.strictEqual(await win.locator('.game-art img').count(), 0, 'a game still shows a picture');
		await shot('04-games');
		await win.click('.app-alert.warning .app-alert-close');
		await until('the alert to go', async () => (await win.locator('.app-alert').count()) === 0);
		await nav('Home');
		await win.waitForSelector('.home .hero-text');
		assert.strictEqual(await win.locator('.app-alert').count(), 0, 'a dismissed alert came back on Home');
		await nav('Games');
	});

	await step('Leaderboards', async () => {
		await nav('Leaderboards');
		await win.waitForSelector('.list-row.me');
		await win.click('.board-place:has-text("Flappy")');
		await win.waitForSelector('text=points');
		await shot('05-leaderboards');
		await win.click('.board-place:has-text("Tower")');
		await win.click('.board-scope button:has-text("Today")');
		await win.waitForSelector('text=Best runs on today\'s Daily Tower');
		assert.strictEqual(await win.locator('.list-row.me').count(), 1, 'the daily board marks the player\'s row');
		await shot('05b-leaderboards-daily');
		await win.click('.board-place:has-text("Goop")');
		await win.waitForSelector('text=Reached level 24');
		await shot('05c-leaderboards-goop');
		await win.click('.board-scope button:has-text("This Week")');
		await win.waitForSelector('.board-own:has-text("8,200")');
		assert.strictEqual(await win.locator('.list-row.me').count(), 1, 'the player\'s own place is not under a board they are not on');
		await win.click('.board-scope button:has-text("All Time")');
		await win.click('.board-scope button:has-text("Friends")');
		await until('the friends\' board', async () => (await win.locator('.list-row').count()) === 3);
		assert.ok(requests('/v2/app/leaderboard.php').some((r) => r.query === '?friends=1'), 'the site was not asked for friends only');
		await shot('05d-leaderboards-friends');
		await win.click('.board-scope button:has-text("Everyone")');
	});

	await step("Goop's Galaxy is hidden from players without early access", async () => {
		const names = () => electronApp.evaluate(({ Menu }) => Menu.getApplicationMenu().items.flatMap((i) => (i.submenu ? i.submenu.items : [])).map((i) => i.label).filter((l) => /^Play /.test(l)));
		const reload = () => win.evaluate(() => window.native.data.load('dashboard'));
		assert.ok((await names()).includes("Play Goop's Galaxy"), 'missing from the menu with access');
		site.state.early = false;
		try {
			await reload();
			assert.strictEqual((await names()).some((l) => /Goop/.test(l)), false, 'still in the menu');
			for (const screen of ['Home', 'Games', 'Leaderboards']) {
				await nav(screen);
				await until(screen + ' without it', async () => !/Goop/.test(await win.evaluate(() => document.body.innerText)));
			}
		} finally {
			site.state.early = true;
		}
		await reload();
		await nav('Home');
		await win.waitForSelector('.mini-game.t-goop');
	});

	await step('the site is told once that the player is here', async () => {
		await until('the player seen', () => site.state.pings > 0);
		assert.strictEqual(site.state.pings, 1);
	});

	await step('Friends: answer a request, then find someone and add them', async () => {
		await nav('Friends');
		await win.waitForSelector('text=Friend Requests');
		await win.click('.list-row:has-text("NewChallenger") button:has-text("Accept")');
		await win.waitForSelector('text=You\'re now friends!');
		await win.fill('input[type=search]', 'spin');
		await win.waitForSelector('text=Results for');
		await win.click('.list-row:has-text("Spinster") button:has-text("Add Friend")');
		await win.waitForSelector('text=Friend request sent.');
		const edits = requests('/v2/account_edit.php');
		assert.ok(edits.length - site.state.pings >= 2, 'no changes reached the site');
		await shot('06-friends');
	});

	await step('Messages: a conversation read, a message sent, and the answer coming in', async () => {
		await until('the unread count in the sidebar', () => win.$('.nav-item:has-text("Messages") .count'));
		await nav('Messages');
		await win.click('.dm-conv:has-text("SpinQueen")');
		await win.waitForSelector('.dm-bubble:has-text("want to race to 25?")');
		await until('the message to be marked read', () => [...site.state.messages.values()].flat().every((m) => m.from_me || m.read));
		await win.fill('.dm-field', 'you\'re on <b>!</b>');
		await win.keyboard.press('Enter');
		await until('the message to reach the site', () => [...site.state.messages.values()].flat().some((m) => m.text === 'you\'re on <b>!</b>'));
		await win.waitForSelector('.dm-row.me:not(.pending) .dm-bubble:has-text("you\'re on <b>!</b>")');
		site.state.reply('ab12cd34-1111-4111-8111-111111111111', 'race starts now 🏁');
		await win.waitForSelector('.dm-bubble:has-text("race starts now")', { timeout: 15000 });
		const html = await win.$$eval('.dm-bubble', (els) => els.map((e) => e.innerHTML).join(''));
		assert.ok(!html.includes('<b>'), 'a message was drawn as HTML');
		// Kept without Settings ever having been opened.
		await until('the conversation to be kept on this computer', () => (fs.existsSync(path.join(userData, 'Messages', '7')) ? fs.readdirSync(path.join(userData, 'Messages', '7')) : [])
			.some((f) => /^[0-9a-f]{32}\.json$/.test(f)));
		await shot('06-messages');
	});

	await step('Messages: a conversation marked unread closes, counts, and is read again once opened', async () => {
		const row = '.dm-conv-wrap:has-text("SpinQueen")';
		await until('nothing to be waiting', () => win.$('.nav-item:has-text("Messages") .count').then((n) => !n));
		await pickFromMenu('Mark as Unread');
		await win.hover(row);
		await win.click(row + ' .dm-conv-more');
		await win.waitForSelector(row + ' .dm-conv.unread .count.dot');
		await win.waitForSelector('.dm-empty h2:has-text("Your Messages")');
		await until('the sidebar to count it', () => win.$eval('.nav-item:has-text("Messages") .count', (e) => e.textContent === '1'));
		assert.strictEqual(site.state.marked.size, 1);
		await shot('06-messages-unread');
		await win.click(row + ' .dm-conv');
		await win.waitForSelector('.dm-bubble:has-text("race starts now")');
		await until('it to be read again', async () => !(await win.$(row + ' .count')) && !(await win.$('.nav-item:has-text("Messages") .count')));
		assert.strictEqual(site.state.marked.size, 0);
	});

	await step('Messages: a notification reply that could not be sent waits in the box', async () => {
		await electronApp.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find((x) => x.webContents.getURL().startsWith('app://shell')).webContents
			.send('native:data', { key: 'replyUnsent', result: { id: 'ab12cd34-1111-4111-8111-111111111111', text: 'not sent yet' } }));
		await until('the reply to be in the box', () => win.$eval('.dm-field', (e) => e.value === 'not sent yet'));
		await win.fill('.dm-field', '');
	});

	await step('Messages: the arrows move between messages, which are one stop for Tab', async () => {
		// Which row has the focus, and what in it.
		const at = () => win.evaluate(() => {
			const rows = [...document.querySelectorAll('.dm-row[data-fk]')];
			const el = document.activeElement;
			return { row: rows.indexOf(el.closest('.dm-row')), self: el.matches('.dm-row'), last: rows.length - 1, box: el.matches('.dm-field') };
		});
		await win.focus('.dm-field');
		assert.strictEqual(await win.$$eval('.dm-row :is(a, button)', (els) => els.filter((e) => e.tabIndex >= 0).length), 0, 'a message\'s buttons are stops of their own');
		for (let i = 0; i < 4 && (await at()).row < 0; i++) await win.keyboard.press('Shift+Tab');
		const start = await at();
		assert.ok(start.self && start.last >= 2 && start.row === start.last, 'Tab went to ' + JSON.stringify(start));
		await win.keyboard.press('ArrowUp');
		assert.deepStrictEqual(await at(), Object.assign({}, start, { row: start.last - 1 }));
		await win.keyboard.press('ArrowRight');
		const inside = await at();
		assert.ok(!inside.self && inside.row === start.last - 1, 'Right went to ' + JSON.stringify(inside));
		await win.keyboard.press('ArrowLeft');
		assert.ok((await at()).self, 'Left did not come back');
		await win.keyboard.press('Home');
		assert.strictEqual((await at()).row, 0);
		assert.strictEqual(await win.$$eval('.dm-row[tabindex="0"]', (els) => els.length), 1);
		await win.keyboard.press('End');
		await shot('06-messages-arrows');
		await win.keyboard.press('ArrowDown');
		assert.ok((await at()).box, 'Down from the newest did not go to the box');
		await win.focus('.dm-row[tabindex="0"]');
		await pickFromMenu('Reply');
		await win.keyboard.press('Enter');
		await win.waitForSelector('.dm-replying:not([hidden])');
		assert.ok((await at()).box, 'Reply did not go to the box');
		await win.keyboard.press('Escape');
		await win.waitForSelector('.dm-replying', { state: 'hidden' });
	});

	await step('Messages: a search finds a message and opens it', async () => {
		await win.fill('.dm-search .field', 'RACE');
		await win.waitForSelector('.dm-hit:has-text("want to race to 25?") mark');
		assert.ok(site.state.searches.includes('RACE'), 'the search never reached the site');
		await shot('06-messages-search');
		await win.click('.dm-hit:has-text("want to race to 25?")');
		await win.waitForSelector('.dm-row.flash .dm-bubble:has-text("want to race to 25?")');
		await win.fill('.dm-search .field', '');
		await win.waitForSelector('.dm-conv:has-text("SpinQueen"):not(.dm-hit)');
	});

	await step('Messages: Copy copies, and Escape on a dialog closes only the dialog', async () => {
		await pickFromMenu('Copy');
		await win.click('.dm-bubble:has-text("want to race to 25?")', { button: 'right' });
		await win.waitForSelector('.toast.success:has-text("Copied.")');
		const clear = await win.evaluate(() => document.querySelector('.dm-dock').getBoundingClientRect().top - document.querySelector('.toast').getBoundingClientRect().bottom);
		assert.ok(clear >= 0 && clear < 40, 'the toast is ' + clear + ' above the box');
		assert.match(await electronApp.evaluate(({ clipboard }) => clipboard.readText()), /want to race to 25\?$/);
		await pickFromMenu('Report as Spam');
		await win.click('.dm-bubble:has-text("want to race to 25?")', { button: 'right' });
		await win.waitForSelector('.modal:has-text("Report this message?")');
		await win.keyboard.press('Escape');
		await win.waitForSelector('.modal', { state: 'detached' });
		assert.strictEqual(await win.locator('.dm-sheet').count(), 1, 'Messages closed with the dialog');
		assert.strictEqual(site.state.reports.length, 0, 'a report was sent');
	});

	await step('Messages: a photo shows, opens full size, copies, saves, and goes with a report', async () => {
		const jpeg = (size, ...look) => execFileSync('convert', ['-size', size, ...look, '-quality', '85', 'jpg:-'], { maxBuffer: 8 << 20 });
		const wide = jpeg('1200x900', 'gradient:#f5b301-#361cc1', '-swirl', '120');
		const tall = jpeg('700x1100', 'radial-gradient:#2dd67f-#0a0c12');
		await until('the key to reach the site', () => site.state.deviceKey);
		const friend = 'ab12cd34-1111-4111-8111-111111111111';
		await site.state.sendPhoto(friend, tall, '');
		const id = await site.state.sendPhoto(friend, wide, 'Fresh out of the oven https://empanadas.io');
		const picture = '[data-id="' + id + '"] .dm-photo img';
		await win.waitForSelector(picture, { timeout: 15000 });
		await until('both pictures to draw', () => win.$$eval('.dm-photo img', (els) => els.length === 2 && els.every((e) => e.complete && e.naturalWidth)));
		assert.deepStrictEqual(await win.$eval(picture, (e) => [e.naturalWidth, e.naturalHeight, e.offsetWidth]), [1200, 900, 320]);
		assert.ok(await win.$eval('.dm-row[data-id="' + id + '"] .dm-caption a', (e) => e.textContent.startsWith('https://')));
		await shot('06-messages-photos');

		await win.click(picture);
		await win.waitForSelector('.dm-viewer img');
		await shot('06-messages-photo-open');
		await win.click('.dm-viewer button:has-text("Copy")');
		const copied = () => electronApp.evaluate(async ({ clipboard, nativeImage }) => {
			const item = (await clipboard.read()).find((i) => i.types.includes('image/png'));
			return item ? nativeImage.createFromBuffer(Buffer.from(await (await item.getType('image/png')).arrayBuffer())).getSize() : null;
		});
		assert.deepStrictEqual(await until('the picture on the clipboard', copied), { width: 1200, height: 900 });
		await win.waitForSelector('.toast.success:has-text("Copied.")');
		const saved = path.join(tmp, 'saved.jpg');
		await electronApp.evaluate(({ dialog }, filePath) => { dialog.showSaveDialog = async () => ({ canceled: false, filePath }); }, saved);
		await win.click('.dm-viewer button:has-text("Save")');
		await win.waitForSelector('.toast.success:has-text("Photo saved.")');
		assert.ok(fs.readFileSync(saved).equals(wide), 'not the photo that was sent');
		await win.keyboard.press('Escape');
		await win.waitForSelector('.dm-viewer', { state: 'detached' });
		assert.strictEqual(await win.locator('.dm-sheet').count(), 1, 'Messages closed with the photo');

		await pickFromMenu('Report as Spam');
		await win.click(picture, { button: 'right' });
		await win.click('.modal:has-text("at the photo too") button:has-text("Report")');
		await until('the report', () => site.state.reports.length);
		assert.deepStrictEqual([site.state.reports[0].message, JSON.parse(site.state.reports[0].photo).width], [id, 1200]);
		await win.click('.modal button:has-text("Not Now")');
		site.state.reports.length = 0;
		assert.ok(!(await win.evaluate(() => fetch('/__photo?m=1&k=x').then((r) => r.ok))), 'an address of its own making opened a photo');
	});

	await step('Messages: a photo is blurred only when the check finds something, until it is clicked', async () => {
		const jpeg = (look) => execFileSync('convert', ['-size', '900x700', look, '-quality', '85', 'jpg:-'], { maxBuffer: 8 << 20 });
		const friend = 'ab12cd34-1111-4111-8111-111111111111';
		// The real check, in its worker under the app's own rules.
		const answer = await win.evaluate(async () => {
			const canvas = new OffscreenCanvas(300, 300);
			canvas.getContext('2d').fillRect(0, 0, 300, 300);
			const bytes = await (await canvas.convertToBlob({ type: 'image/jpeg' })).arrayBuffer();
			const worker = new Worker('/safety/check_worker.js');
			return new Promise((done) => { worker.onmessage = (e) => done(e.data); worker.onerror = () => done('error'); worker.postMessage({ id: 1, bytes, type: 'image/jpeg' }); });
		});
		assert.deepStrictEqual(answer, { id: 1, found: false });
		assert.strictEqual(await win.locator('.dm-photo-box.veiled').count(), 0, 'a harmless photo was blurred');

		await win.evaluate(() => {
			const post = Worker.prototype.postMessage;
			window.unveil = () => { Worker.prototype.postMessage = post; };
			Worker.prototype.postMessage = function (m) { this.dispatchEvent(new MessageEvent('message', { data: { id: m.id, found: true } })); };
		});
		const id = await site.state.sendPhoto(friend, jpeg('plasma:red-blue'), '');
		const box = '.dm-row[data-id="' + id + '"] .dm-photo-box';
		await win.waitForSelector(box + '.veiled img', { timeout: 15000 });
		await shot('06-messages-photo-veiled');
		await pickFromMenu('Report as Harmful or Abusive Content');
		await win.click(box + ' .dm-photo-report');
		await win.click('.modal button:has-text("Report")');
		await until('the report', () => site.state.reports.length);
		assert.deepStrictEqual([site.state.reports[0].message, site.state.reports[0].reason], [id, 'harmful']);
		await win.click('.modal button:has-text("Not Now")');
		site.state.reports.length = 0;
		await win.click(box + ' .dm-photo');
		assert.deepStrictEqual([await win.locator('.dm-photo-box.veiled').count(), await win.locator('.dm-viewer').count()], [0, 0]);
		await win.click(box + ' .dm-photo');
		await win.waitForSelector('.dm-viewer img');
		await win.keyboard.press('Escape');
		await win.evaluate(() => window.unveil());
	});

	await step('Messages: photos are compressed here to a 1080p WebP, shown while they go, and arrive as they left', async () => {
		const friend = 'ab12cd34-1111-4111-8111-111111111111';
		const picture = (name, ...args) => {
			const file = path.join(tmp, name);
			execFileSync('convert', [...args, file]);
			return file;
		};
		const big = picture('big.png', '-size', '4032x3024', 'gradient:#f5b301-#361cc1', '-swirl', '120');
		const tall = picture('tall.jpg', '-size', '3000x4000', 'gradient:#2dd67f-#361cc1', '-quality', '95');
		const small = picture('small.gif', '-delay', '20', '-size', '300x200', 'xc:#f5b301', 'xc:#361cc1');
		const heic = path.join(root, 'test', 'fixtures', 'photo.heic');
		const sent = () => site.state.messages.get(friend).filter((m) => m.from_me && m.cipher);
		const picker = win.locator('.dm-compose input[type=file]');
		const ready = (n) => until(n + ' photos to be ready', () => win.$$eval('.dm-attached-one img', (els, count) => els.length === count && els.every((e) => e.complete && e.naturalWidth), n));

		const atEnd = () => win.$eval('.dm-scroll', (e) => e.scrollHeight - e.scrollTop - e.clientHeight < 2);
		await win.waitForSelector('.dm-add-photo');
		await win.$eval('.dm-scroll', (e) => { e.scrollTop = e.scrollHeight; });
		await win.evaluate(() => {
			window.e2eRing = [];
			new MutationObserver((all) => { for (const m of all) window.e2eRing.push(Number(m.target.getAttribute('aria-valuenow'))); })
				.observe(document.querySelector('.dm-attached'), { subtree: true, attributes: true, attributeFilter: ['aria-valuenow'] });
		});
		await picker.setInputFiles([big, tall, small, heic]);
		await win.waitForSelector('.dm-attached-wait[role=progressbar]');
		assert.ok(await win.$eval('.dm-send', (e) => e.disabled), 'could be sent half ready');
		await shot('06-messages-photos-compressing');
		assert.ok(await atEnd(), 'the newest message went under the photos');
		await ready(4);
		assert.ok(await win.evaluate(() => window.e2eRing.some((n) => n > 0 && n < 100)), 'the ring never moved');
		await win.fill('.dm-field', 'four of them');
		await shot('06-messages-photos-ready');
		await win.click('.dm-attached-one:nth-child(2) button');
		await ready(3);
		await win.keyboard.press('Enter');
		await until('all three to arrive', () => sent().length === 3);
		await until('all three to show', () => win.$$eval('.dm-row.me .dm-photo img', (els) => els.length === 3 && els.every((e) => e.complete && e.naturalWidth)));
		await until('none still going', async () => !(await win.$('.dm-row.pending')));
		const size = (bytes) => execFileSync('identify', ['-format', '%m %w %h ', '-'], { input: bytes }).toString().trim();
		const got = [];
		for (const m of sent()) {
			const { text, picture: bytes } = await site.state.openSent(friend, m);
			got.push([text, size(bytes)]);
			assert.ok(bytes.length < 400000, bytes.length + ' bytes');
		}
		assert.deepStrictEqual(got.sort(), [['📷 four of them', 'WEBP 1440 1080'], ['📷 Photo', 'WEBP 300 200 WEBP 300 200'], ['📷 Photo', 'WEBP 320 240']].sort());
		assert.ok(!(await win.$('.dm-attached-one')), 'still by the box');
		await until('the sent photos to be in view', atEnd);
		await shot('06-messages-photos-sent');
		const gif = win.locator('.dm-row[data-id="' + sent()[1].id + '"] .dm-photo img');
		const seen = new Set();
		await until('the GIF to move', async () => seen.add((await gif.screenshot()).toString('base64')).size > 1);
		await gif.click();
		const chunk = (more) => win.locator('.dm-viewer img').evaluate(async (e, q) => String.fromCharCode(...new Uint8Array(await (await fetch(e.src + q)).arrayBuffer()).subarray(12, 16)), more);
		assert.deepStrictEqual([await chunk(''), await chunk('&still=1')], ['VP8X', 'VP8 '], 'no still one for Reduce Motion');
		await win.keyboard.press('Escape');
		await win.waitForSelector('.dm-viewer', { state: 'detached' });

		const wide = '.dm-row[data-id="' + sent()[0].id + '"] .dm-photo';
		await win.click(wide);
		await win.waitForSelector('.dm-viewer img');
		await electronApp.evaluate(({ clipboard }) => clipboard.clear());
		await win.click('.dm-viewer button:has-text("Copy")');
		assert.ok(await until('the WebP on the clipboard as a picture', () => electronApp.evaluate(async ({ clipboard }) => (await clipboard.read()).some((i) => i.types.includes('image/png')))));
		const saved = path.join(tmp, 'saved.webp');
		await electronApp.evaluate(({ dialog }, filePath) => { dialog.showSaveDialog = async (w, options) => { global.e2eSave = options.defaultPath; return { canceled: false, filePath }; }; }, saved);
		await win.click('.dm-viewer button:has-text("Save")');
		await until('the WebP to be saved', () => fs.existsSync(saved) && /^WEBP /.test(size(fs.readFileSync(saved))));
		assert.match(await electronApp.evaluate(() => global.e2eSave), /\.webp$/);
		await win.keyboard.press('Escape');
		await win.waitForSelector('.dm-viewer', { state: 'detached' });
	});

	await step('Messages: a photo pasted or dropped, one that is no picture, and one that waits for a connection', async () => {
		const friend = 'ab12cd34-1111-4111-8111-111111111111';
		const sent = () => site.state.messages.get(friend).filter((m) => m.from_me && m.cipher);
		const give = (kind, name, type, text) => win.evaluate(async ([how, file, mime, words]) => {
			const canvas = new OffscreenCanvas(800, 600);
			canvas.getContext('2d').fillRect(0, 0, 400, 600);
			const bytes = words ? new Blob([words]) : await canvas.convertToBlob({ type: 'image/png' });
			const data = new DataTransfer();
			data.items.add(new File([bytes], file, { type: mime }));
			const on = document.querySelector(how === 'paste' ? '.dm-field' : '.dm-main');
			for (const event of how === 'paste' ? ['paste'] : ['dragenter', 'dragover', 'drop']) {
				on.dispatchEvent(how === 'paste' ? new ClipboardEvent(event, { clipboardData: data, bubbles: true, cancelable: true }) : new DragEvent(event, { dataTransfer: data, bubbles: true, cancelable: true }));
			}
		}, [kind, name, type, text || '']);
		await give('paste', 'shot.png', 'image/png');
		await win.waitForSelector('.dm-attached-one:nth-child(1) img');
		await give('drop', 'drawn.svg', 'image/svg+xml', '<svg xmlns="http://www.w3.org/2000/svg" width="400" height="300"><circle cx="200" cy="150" r="120" fill="#f5b301"/></svg>');
		await win.waitForSelector('.dm-attached-one:nth-child(2) img');
		await give('drop', 'broken.jpg', 'image/jpeg', 'not a picture');
		await win.waitForSelector('.toast.error:has-text("couldn\'t be opened")');
		await give('drop', 'notes.txt', 'text/plain', 'words');
		await win.waitForSelector('.toast:has-text("Only pictures can be sent.")');
		assert.strictEqual(await win.locator('.dm-attached-one').count(), 2);
		await win.focus('.dm-field');
		await win.keyboard.press('Escape');
		await win.waitForSelector('.dm-attached-one', { state: 'detached' });
		assert.strictEqual(await win.locator('.dm-sheet').count(), 1, 'Messages closed with the photos');

		const before = sent().length;
		site.state.down = true;
		await give('paste', 'later.png', 'image/png');
		await win.waitForSelector('.dm-attached-one img');
		await win.fill('.dm-field', 'sent later');
		await win.keyboard.press('Enter');
		await until('it to be kept', () => { const dir = path.join(userData, 'Messages', 'unsent-photos'); return fs.existsSync(dir) && fs.readdirSync(dir).length === 1; });
		// The screens start over, and the site is back but takes no photos: it is there from this computer, saying why.
		await win.reload();
		site.state.photoLimit = true;
		site.state.down = false;
		await nav('Messages');
		await win.click('.dm-conv:has-text("SpinQueen")');
		const row = '.dm-row.me:has-text("sent later")';
		await win.waitForSelector('text=You\'ve sent a lot of photos today');
		await until('it to draw', () => win.$eval(row + ' .dm-photo img', (e) => e.complete && e.naturalWidth === 800));
		await shot('06-messages-photo-waiting');
		site.state.photoLimit = false;
		await win.click('.dm-status .link:has-text("Try Again")');
		await until('it to go', () => sent().length > before);
		assert.strictEqual((await site.state.openSent(friend, sent().pop())).text, '📷 sent later');
		await until('its file to go', () => fs.readdirSync(path.join(userData, 'Messages', 'unsent-photos')).length === 0);
		await wait(1000);
		assert.strictEqual(sent().length, before + 1, 'sent more than once');
	});

	await step('Messages: several sent in a row end at the newest', async () => {
		const box = '.dm-scroll';
		for (const gap of [20, 20, 45, 145]) {
			for (let i = 0; i < 4; i++) {
				await win.fill('.dm-field', 'one of several ' + 'words '.repeat(60));
				await win.keyboard.press('Enter');
				await wait(gap);
			}
			await wait(1500);
			assert.ok(await win.$eval(box, (b) => b.scrollHeight - b.scrollTop - b.clientHeight < 2), 'stopped short of the end');
		}
	});

	const FRIEND = 'ab12cd34-1111-4111-8111-111111111111';
	const withFriend = () => site.state.messages.get(FRIEND);
	const write = async (words) => {
		await win.fill('.dm-field', words);
		await win.keyboard.press('Enter');
	};

	await step('Messages: after one sent too quickly the next wait, and all go by themselves in order', async () => {
		const before = withFriend().length;
		site.state.refuse = [{ reason: 'rate_limited', retry_after: 5 }];
		for (const words of ['first of three', 'second of three', 'third of three']) await write(words);
		await win.waitForSelector('.dm-status.waiting:has-text("You\'re sending messages too quickly. It sends by itself in a moment.")');
		assert.strictEqual(await win.locator('.dm-status.waiting:has-text("Waiting to send.")').count(), 2);
		assert.strictEqual(await win.locator('.dm-row.held').count(), 3);
		await shot('06-messages-held');
		await until('all three to go', () => withFriend().length === before + 3);
		assert.deepStrictEqual(withFriend().slice(before).map((m) => m.text), ['first of three', 'second of three', 'third of three']);
		await until('none to be left waiting', async () => !(await win.$('.dm-row.pending')));
	});

	await step('Messages: one written without a connection goes with Messages closed, and only once', async () => {
		const before = withFriend().length;
		site.state.down = true;
		await write('from the tunnel');
		await win.waitForSelector('.dm-status.waiting:has-text("Waiting for a connection. It sends once you\'re back online.")');
		await win.click('.dm-close');
		await win.waitForSelector('.dm-sheet', { state: 'detached' });
		site.state.down = false;
		// As the app's own check for new messages says.
		await until('it to go', async () => {
			await electronApp.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find((x) => x.webContents.getURL().startsWith('app://shell')).webContents
				.send('native:data', { key: 'conversations', result: { ok: true, data: { conversations: [], unread: 0 } } }));
			return withFriend().length > before;
		});
		await nav('Messages');
		await win.click('.dm-conv:has-text("SpinQueen")');
		await win.waitForSelector('.dm-row.me:not(.pending) .dm-bubble:has-text("from the tunnel")');
		await wait(1000);
		assert.deepStrictEqual([withFriend().length, await win.locator('.dm-bubble:has-text("from the tunnel")').count()], [before + 1, 1]);
	});

	await step('Messages: encrypted, what came as plain text or says another time or order is marked', async () => {
		const note = (words, says) => win.waitForSelector('.dm-row:has-text("' + words + '") + .dm-note:has-text("' + says + '")', { timeout: 15000 });
		const now = Math.floor(Date.now() / 1000);
		await site.state.encrypt(FRIEND);
		await site.state.sendSealed(FRIEND, 'all as it should be', { stamp: { time: now, own: 0, other: 0 } });
		await win.waitForSelector('.dm-bubble:has-text("all as it should be")', { timeout: 15000 });
		await win.waitForSelector('.dm-head-lock[title="End-to-end encrypted"]');
		site.state.reply(FRIEND, 'this one came as plain text');
		await note('this one came as plain text', 'Not encrypted');
		await site.state.sendSealed(FRIEND, 'from an hour ago', { stamp: { time: now - 3600, own: 0, other: 0 } });
		await note('from an hour ago', "SpinQueen's device says this was sent");
		const later = 'e2e-nonce-of-the-later-one';
		await site.state.sendSealed(FRIEND, 'this answers what is below', { stamp: { time: now, own: await site.state.reference(FRIEND, later), other: 0 } });
		await site.state.sendSealed(FRIEND, 'and this was first', { nonce: later, stamp: { time: now, own: 0, other: 0 } });
		await note('this answers what is below', 'Sent after a message that shows below it.');
		assert.strictEqual(await win.locator('.dm-row:has-text("all as it should be") + .dm-note').count(), 0);
		await shot('06-messages-notes');

		await write('sealed, with its time');
		await until('it to go', () => withFriend().at(-1).cipher && withFriend().at(-1).from_me);
		const got = await site.state.openWords(FRIEND, withFriend().at(-1));
		assert.deepStrictEqual([got.text, got.stamp.other], ['sealed, with its time', await site.state.reference(FRIEND, later)]);
		assert.ok(Math.abs(got.stamp.time - Date.now() / 1000) < 20);
	});

	await step('Messages: friends compare a code, and nothing goes to a device added since until the player says so', async () => {
		const menu = async (label) => {
			await pickFromMenu(label);
			await win.click('.dm-head button[aria-label="More"]');
		};
		await menu('Verify SpinQueen');
		await win.waitForSelector('.modal:has-text("Verify SpinQueen") .dm-pair-qr canvas');
		const code = await win.$eval('.modal .dm-pair-code', (e) => e.innerText.replace(/[^0-9A-Z]/g, ''));
		assert.strictEqual(code, await site.state.friendCode(FRIEND), 'not the code the friend sees');
		await shot('06-messages-verify');
		await win.click('.modal button:has-text("The Codes Match")');
		await win.waitForSelector('.toast.success:has-text("You verified SpinQueen.")');
		await win.waitForSelector('.dm-head-lock[title="End-to-end encrypted and verified"]');
		const before = withFriend().length + 1;
		await write('to the devices we compared');
		await until('it to go', () => withFriend().length === before);
		assert.strictEqual(Object.keys(JSON.parse(withFriend().at(-1).cipher).k).length, 2);

		const added = await require('../../lib/dme2ee').newDeviceKey(true);
		site.state.theirMore = [added];
		await win.waitForSelector('.dm-devices:has-text("SpinQueen has a new device or backup since you verified them.")', { timeout: 15000 });
		await write('is this still you?');
		await win.waitForSelector('.modal:has-text("Send to a new device?")');
		await shot('06-messages-new-device');
		await win.keyboard.press('Escape');
		await win.waitForSelector('.dm-status.error:has-text("Not sent: a device was added since you verified SpinQueen.")');
		await shot('06-messages-new-device-refused');
		assert.strictEqual(withFriend().length, before, 'sent before it was agreed to');
		await win.click('.dm-status.error .link:has-text("Try Again")');
		await win.click('.modal button:has-text("Send Anyway")');
		await until('it to go', () => withFriend().length === before + 1);
		assert.strictEqual((await site.state.openWords(FRIEND, withFriend().at(-1), added)).text, 'is this still you?');
		await win.waitForSelector('.dm-head-lock[title="End-to-end encrypted"]');
		assert.strictEqual(await win.locator('.dm-devices:has-text("since you verified")').count(), 0);

		await menu('Verify SpinQueen');
		await win.click('.modal button:has-text("The Codes Match")');
		await win.waitForSelector('.dm-head-lock[title="End-to-end encrypted and verified"]');
		await menu('SpinQueen Is Verified');
		await win.waitForSelector('.modal:has-text("SpinQueen is verified")');
		await shot('06-messages-verified');
		await win.click('.modal button:has-text("Remove Verification")');
		await win.waitForSelector('.dm-head-lock[title="End-to-end encrypted"]');
	});

	await step('Messages: a photo open full size closes when its sender deletes it', async () => {
		const id = await site.state.sendPhoto(FRIEND, execFileSync('convert', ['-size', '900x700', 'gradient:#f5b301-#361cc1', '-quality', '85', 'jpg:-'], { maxBuffer: 8 << 20 }), 'look');
		const row = '.dm-row[data-id="' + id + '"]';
		await win.waitForSelector(row + ' .dm-photo img', { timeout: 15000 });
		await win.click(row + ' .dm-photo');
		await win.waitForSelector('.dm-viewer img');
		site.state.unsend(FRIEND, id);
		await win.waitForSelector('.dm-viewer', { state: 'detached', timeout: 15000 });
		await win.waitForSelector(row + '.deleted');
		assert.strictEqual(await win.evaluate(() => document.getElementById('app').inert), false);
	});

	await step('Messages: encryption turned off elsewhere, plain text goes only as agreed to', async () => {
		const before = withFriend().length;
		await site.state.encrypt(FRIEND, false);
		await win.waitForSelector('.dm-head-lock', { state: 'detached', timeout: 15000 });
		await write('plain one');
		await win.waitForSelector('.modal:has-text("Send without encryption?")');
		await win.keyboard.press('Escape');
		await win.waitForSelector('.dm-status.error:has-text("Not sent: encryption was turned off.")');
		assert.strictEqual(withFriend().length, before);
		await win.click('.dm-status.error .link:has-text("Try Again")');
		await win.click('.modal button:has-text("Send as Plain Text")');
		await until('it to go', () => withFriend().length === before + 1);
		await write('plain two');
		await until('the next to go without asking', () => withFriend().length === before + 2);
		assert.deepStrictEqual(withFriend().slice(before).map((m) => [m.text, !!m.cipher]), [['plain one', false], ['plain two', false]]);
		await until('none to be left', async () => !(await win.$('.dm-row.pending, .dm-row.failed')));
	});

	const inGroup = () => [...site.state.groups.keys()][0];
	await step('Messages: a group is made, sealed for everyone in it, renamed and has someone removed', async () => {
		const [SPIN, FLAPPY] = site.state.FRIENDS.map((f) => f[0]);
		for (const f of [SPIN, FLAPPY]) await site.state.groupDevice(f);
		await win.click('.dm-side .dm-new:not(.dm-settings)');
		await win.click('.dm-new-group');
		for (const name of ['SpinQueen', 'FlappyFan', 'TowerTom']) await win.click('.dm-pick:has-text("' + name + '")');
		await win.click('.modal .btn:has-text("Create Group")');
		await win.waitForSelector('.dm-head .name:has-text("SpinQueen, FlappyFan, TowerTom")');
		const all = () => site.state.messages.get(inGroup());
		await site.state.inGroup(inGroup(), SPIN, 'who wants to race?');
		await site.state.inGroup(inGroup(), FLAPPY, 'me!');
		await win.waitForSelector('.dm-sender:has-text("FlappyFan")', { timeout: 15000 });
		await write('on my way');
		await until('it to go', () => all().some((m) => m.from_me && m.cipher));
		for (const f of [SPIN, FLAPPY]) assert.strictEqual((await site.state.openInGroup(inGroup(), all().find((m) => m.from_me && m.cipher), f)).text, 'on my way');
		await shot('06y-messages-group');

		await pickFromMenu('Group Info');
		await win.click('.dm-head .icon-btn');
		await win.click('.dm-group-info .btn:has-text("Name It")');
		await win.fill('.modal .field', 'Lunch Crew');
		await win.keyboard.press('Enter');
		await win.waitForSelector('.dm-group-info:has-text("Lunch Crew")');
		await win.click('.dm-group-info .dm-enc-row:has-text("TowerTom") .btn:has-text("Remove")');
		await win.click('.modal .actions .btn.danger');
		await win.waitForSelector('.dm-group-info:has-text("3 of up to 20 people")');
		await shot('06y-messages-group-info');
		await win.keyboard.press('Escape');
		await win.waitForSelector('.modal', { state: 'detached' });
		await win.waitForSelector('.dm-event:has-text("You removed TowerTom.")');
	});

	await step('Messages: Advanced shows the photo storage, and clears photos or everything sent', async () => {
		const kept = [new Map([...site.state.messages].map(([id, list]) => [id, list.slice()])), new Map(site.state.photos)];
		const mine = () => [...site.state.messages.values()].flat().filter((m) => m.from_me);
		const button = (label) => win.click('.modal .btn:text-is("' + label + '")');
		const photos = mine().filter((m) => site.state.photos.has(m.id)).length;
		assert.ok(photos > 0, 'no photos sent to clear');
		await pickFromMenu('Encrypted Messages');
		await win.click('.dm-settings');
		await win.click('.modal .dm-enc-more');
		await win.waitForSelector('.modal :text("460 MB of 500 MB used, ' + photos + ' photo")');
		await win.locator('.modal .meter').scrollIntoViewIfNeeded();
		await shot('06z-messages-storage');

		const after = '.modal select[aria-label="Delete Photos After"]';
		await win.selectOption(after, '90');
		await win.waitForSelector('text=Delete photos after 90 days?');
		await button('Turn On');
		await win.waitForSelector(after);
		assert.strictEqual(site.state.photoDays, 90);
		assert.strictEqual(await win.$eval(after, (s) => s.value), '90');

		await button('Delete');
		await win.waitForSelector('text=Delete all photos?');
		await button('Delete All Photos');
		await win.waitForSelector('.modal :text("frees up within 30 days")');
		assert.ok(!mine().some((m) => site.state.photos.has(m.id)), 'a photo was left');
		assert.ok(mine().length > 0, 'messages went with the photos');

		await button('Erase');
		await win.waitForSelector('text=Erase all messages?');
		await button('Erase All Messages');
		await win.waitForSelector('text=All your messages are erased.');
		await until('the inbox to empty', async () => !(await win.$('.dm-scroll')) && !(await win.$('.dm-conv')), 5000);
		assert.strictEqual(mine().length, 0);
		await shot('06z-messages-erased');
		[site.state.messages, site.state.photos] = kept;
	});

	// What the app would have the computer show, and whether its window is in front, are this run's to say.
	const load = (key) => win.evaluate((k) => window.native.data.load(k), key);
	const inFront = (yes) => electronApp.evaluate(({ BrowserWindow, Notification }, focused) => {
		BrowserWindow.getAllWindows().find((x) => x.webContents.getURL().startsWith('app://shell')).isFocused = () => focused;
		if (global.__e2eNotes) return;
		global.__e2eNotes = [];
		Notification.isSupported = () => true;
		Notification.prototype.show = function () { global.__e2eNotes.push(this); };
	}, yes);
	const notes = () => electronApp.evaluate(() => global.__e2eNotes.map((n) => ({ title: n.title, body: n.body })));
	const CHALLENGER = 'ab12cd34-4444-4444-8444-444444444444';

	await step('a friend request while the app is in front is a banner that answers it', async () => {
		await inFront(true);
		await nav('Games');
		site.state.incoming.add(CHALLENGER);
		await load('dashboard');
		await win.waitForSelector('.heads-up:has-text("NewChallenger wants to be your friend.")');
		assert.strictEqual((await notes()).length, 0, 'the computer was asked to show it too');
		await shot('06-notification-banner');
		await win.click('.heads-up button:has-text("Accept")');
		await win.waitForSelector('.toast:has-text("now friends")');
		await win.waitForSelector('.heads-up', { state: 'detached' });
		assert.ok(site.state.friends.has(CHALLENGER), 'the site was not told');
		site.state.friends.delete(CHALLENGER);
	});

	await step('while it is not, a request and a message are notifications, which open what they are about', async () => {
		await inFront(false);
		site.state.incoming.add(CHALLENGER);
		await load('dashboard');
		await until('the request', async () => (await notes()).some((n) => n.title === 'Friend Request' && n.body === 'NewChallenger wants to be your friend.'));
		await load('conversations');
		site.state.reply('ab12cd34-1111-4111-8111-111111111111', 'you there?');
		await load('conversations');
		await until('the message', async () => (await notes()).some((n) => n.title === 'SpinQueen' && n.body === 'you there?'));
		assert.strictEqual(await win.locator('.heads-up').count(), 0, 'a banner nobody is looking at');
		await electronApp.evaluate(() => global.__e2eNotes.find((n) => n.title === 'SpinQueen').emit('click'));
		await win.waitForSelector('.dm-bubble:has-text("you there?")');
		await site.state.inGroup(inGroup(), site.state.FRIENDS[1][0], 'lunch?');
		await load('conversations');
		await until('the group\'s', async () => (await notes()).some((n) => n.title === 'Lunch Crew' && n.body === 'FlappyFan sent a message.'));
		await electronApp.evaluate(() => global.__e2eNotes.find((n) => n.title === 'Lunch Crew').emit('click'));
		await win.waitForSelector('.dm-bubble:has-text("lunch?")');
		await pickFromMenu('Leave Group');
		await win.click('.dm-head .icon-btn');
		await win.click('.modal .actions .btn.danger');
		await win.waitForSelector('.dm-conv:has-text("Lunch Crew")', { state: 'detached' });
		await win.keyboard.press('Escape');
		await win.waitForSelector('.dm-layer', { state: 'detached' });
		site.state.incoming.delete(CHALLENGER);
		await inFront(true);
	});

	await step('another device asking for the messages is named', async () => {
		site.state.pairing = [{ device: 'd'.repeat(32), label: 'Chrome on Mac', granted: 0 }];
		await load('conversations');
		await win.waitForSelector('.heads-up:has-text("Chrome on Mac is asking to read your encrypted messages.")');
		site.state.pairing = [];
		await load('conversations');
		await win.waitForSelector('.heads-up', { state: 'detached' });
	});

	const hub = (note) => electronApp.evaluate((_electron, n) => global.__e2eHub(n), note);
	const invite = (id) => hub({ t: 'invite', id, from: { uuid: CHALLENGER, name: 'NewChallenger' }, expires: Math.round(Date.now() / 1000) + 60 });

	await step('a Tower challenge while the app is in front is a banner, gone once called off', async () => {
		assert.strictEqual(await invite('AbCdEfGh00000001'), 1);
		await win.waitForSelector('.heads-up:has-text("NewChallenger challenged you to Tower Versus.") button:has-text("Accept")');
		await hub({ t: 'invite_cancel', id: 'AbCdEfGh00000001' });
		await win.waitForSelector('.heads-up', { state: 'detached' });
		await invite('AbCdEfGh00000002');
		await win.click('.heads-up button:has-text("Decline")');
		await until('the site to be told', () => site.state.answered.some(([id, accept]) => id === 'AbCdEfGh00000002' && accept === '0'));
	});

	await step('a kind of notification turned off in Settings is not shown', async () => {
		await win.evaluate(() => window.native.prefs.set({ notifyFriends: false }));
		await load('dashboard');
		await nav('Friends');
		await until('the request to be gone', async () => (await win.locator('.list-row:has-text("NewChallenger")').count()) === 0);
		site.state.incoming.add(CHALLENGER);
		const asked = requests('/v2/app/profile.php').length;
		await load('dashboard');
		await until('the list to be asked for', () => requests('/v2/app/profile.php').length > asked);
		await wait(500);
		assert.strictEqual(await win.locator('.heads-up').count(), 0);
		assert.strictEqual((await win.evaluate(() => window.native.prefs.get())).notifyFriends, false);
		await win.evaluate(() => window.native.prefs.set({ notifyFriends: true }));
		site.state.incoming.delete(CHALLENGER);
	});

	await step('My Profile', async () => {
		await nav('My Profile');
		await win.waitForSelector('.profile-head');
		await win.waitForSelector('text=Golden Folder');
		await shot('07-profile');
	});

	await step('a friend in the sidebar is selected while their profile is open', async () => {
		await win.click('.sidebar .nav-friend:not(.empty)');
		await win.waitForSelector('.profile-head');
		await win.waitForSelector('.sidebar .nav-friend[aria-current="page"]');
		assert.ok(!(await win.$('.sidebar .nav-item[aria-current="page"]')), 'a section is selected too');
		await shot('07b-friend-profile');
	});

	await step('Challenge on a friend\'s profile opens Tower with the challenge', async () => {
		await electronApp.evaluate(({ app }) => {
			globalThis.e2eNavigations = [];
			app.on('web-contents-created', (_event, contents) => {
				contents.on('did-start-navigation', (details) => globalThis.e2eNavigations.push(details.url));
			});
		});
		await win.click('.profile-head button:has-text("Challenge")');
		await until('Tower to be open', () => win.evaluate(() => window.native.games.state()).then((s) => s && s.name === 'tower'));
		const asked = await until('the challenge in the address', () => electronApp.evaluate(() => globalThis.e2eNavigations)
			.then((urls) => urls.find((u) => u.startsWith('https://empanadas.io/tower'))));
		assert.match(asked, /^https:\/\/empanadas\.io\/tower\?challenge=[0-9a-f]{32}$/);
		const refresh = () => electronApp.evaluate(async ({ webContents }) => {
			const tower = webContents.getAllWebContents().find((c) => c.getURL().startsWith('https://empanadas.io/tower') && !c.isLoading());
			return tower ? tower.executeJavaScript("window.electronWindow && window.electronWindow.refreshGame('vs=abcdefgh12345678')") : null;
		});
		const refreshed = await until('Tower to ask for a fresh copy of itself', refresh);
		assert.strictEqual(refreshed && refreshed.ok, true, 'Tower could not ask for a fresh copy of itself: ' + JSON.stringify(refreshed));
		await until('Tower to reopen on the match', () => electronApp.evaluate(() => globalThis.e2eNavigations)
			.then((urls) => urls.includes('https://empanadas.io/tower?vs=abcdefgh12345678')));
		const again = await until('Tower to load again', refresh);
		assert.strictEqual(again && again.reason, 'too_soon', 'a second refresh straight after went ahead');
		await win.click('.titlebar button:has-text("Home")');
		await until('Tower to close', () => win.evaluate(() => window.native.games.state()).then((s) => s === null));
	});

	await step('Settings, and a setting saved to the account', async () => {
		await win.click('.nav-account');
		await win.waitForSelector('.setting:has-text("Game Recaps")');
		const before = site.state.settings.promoemails;
		await win.click('.setting:has-text("News and Offers") .switch');
		await until('the setting to reach the site', () => site.state.settings.promoemails !== before);
		assert.strictEqual(await win.locator('.app-alert.info:has-text("Version 2.1")').count(), 1, 'the alert for Settings is not in Settings');
		assert.strictEqual(await win.locator('.app-alert.info .app-alert-close').count(), 0, 'an alert that can\'t be dismissed has a close button');
		await shot('08-settings');
	});

	await step('deleting after an old sign-in opens the confirm page, which closes itself', async () => {
		site.state.oldSignIn = true;
		await win.click('button:has-text("Delete…")');
		await win.fill('.modal input', 'DELETE');
		const [page] = await Promise.all([
			electronApp.waitForEvent('window'),
			win.click('.modal button:has-text("Delete Account")')
		]);
		await page.waitForSelector('button:has-text("Confirm")');
		const closed = page.waitForEvent('close');
		await page.click('button:has-text("Confirm")');
		await closed;
		await win.waitForSelector('text=Choose Delete Account again.');
		assert.strictEqual(site.state.oldSignIn, false);
		assert.ok(site.state.sessions.size, 'signed out');
	});

	await step('Updates, with the post\'s script dropped', async () => {
		await win.click('.titlebar button[title="Updates"]');
		await win.waitForSelector('text=The desktop app goes native');
		const scripts = await win.evaluate(() => document.querySelectorAll('.post-body script').length);
		assert.strictEqual(scripts, 0);
		await shot('09-updates');
	});

	await step('Spin plays from the copy on disk, saving to the account', async () => {
		await nav('Games');
		const pagesBefore = requests('/spin').length + requests('/spin.html').length;
		const savesBefore = site.state.requests.filter((r) => r.path === '/v2/getdata.php' && r.cookie.includes('UAK=sess')).length;
		await win.click('.game-card:has-text("The Spin Game") button:has-text("Play")');
		await until('the game to be open', () => win.evaluate(() => window.native.games.state()).then((s) => s && s.name === 'spin'));
		const game = await until('the game page', () => electronApp.context().pages().find((p) => p.url().startsWith('https://empanadas.io/spin')));
		await game.waitForLoadState('load', { timeout: 20000 });
		await wait(2500);
		const pagesAfter = requests('/spin').length + requests('/spin.html').length;
		assert.strictEqual(pagesAfter, pagesBefore, 'the game page was fetched from the site instead of from disk');
		const fetchedScripts = site.state.requests.filter((r) => r.at > Date.now() - 4000 && /\/Content\/Code\/JS\/(core|spin)\.js/.test(r.path));
		assert.strictEqual(fetchedScripts.length, 0, 'the game\'s scripts came from the site');
		const saves = site.state.requests.filter((r) => r.path === '/v2/getdata.php' && r.cookie.includes('UAK=sess')).length;
		console.log('        save requests with the account\'s session: ' + (saves - savesBefore));
		const title = await game.title();
		console.log('        game title: ' + title);
		await shot('10-playing-spin');
	});

	await step('in full screen the bar slides in over the game without moving it', async () => {
		const bounds = () => electronApp.evaluate(({ BrowserWindow }) => {
			const w = BrowserWindow.getAllWindows().find((x) => x.webContents.getURL().startsWith('app://shell'));
			const views = w.contentView.children.map((v) => ({ url: v.webContents.getURL(), bounds: v.getBounds(), visible: v.getVisible() }));
			return { fullscreen: w.isFullScreen(), content: w.getContentBounds(), views };
		});
		await electronApp.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find((x) => x.webContents.getURL().startsWith('app://shell')).setFullScreen(true));
		const full = await until('full screen', () => bounds().then((b) => b.fullscreen && b));
		await wait(500);
		const before = (await bounds()).views.find((v) => v.url.startsWith('https://empanadas.io/spin')).bounds;
		assert.strictEqual(before.y, 0, 'the game is not at the top in full screen');
		const c = full.content;
		execFileSync('xdotool', ['mousemove', String(c.x + 200), String(c.y + 1)]);
		const shown = await until('the bar over the game', () => bounds().then((b) => b.views.find((v) => v.url === 'app://shell/bar.html' && v.visible)));
		const bar = await until('the bar page', () => electronApp.context().pages().find((p) => p.url() === 'app://shell/bar.html'));
		await bar.waitForSelector('.app.bar-revealed .titlebar button:has-text("Home")');
		const during = (await bounds()).views.find((v) => v.url.startsWith('https://empanadas.io/spin')).bounds;
		assert.deepStrictEqual(during, before, 'the game moved when the bar showed');
		assert.strictEqual(shown.bounds.y, 0);
		await shot('11-full-screen-bar');
		execFileSync('xdotool', ['mousemove', String(c.x + 200), String(c.y + 400)]);
		await until('the bar to hide', () => bounds().then((b) => !b.views.some((v) => v.url === 'app://shell/bar.html' && v.visible)));
		await electronApp.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find((x) => x.webContents.getURL().startsWith('app://shell')).setFullScreen(false));
		await until('a window again', () => bounds().then((b) => !b.fullscreen));
	});

	const mainWin = (fn, arg) => electronApp.evaluate(({ BrowserWindow }, [src, a]) => {
		const w = BrowserWindow.getAllWindows().find((x) => x.webContents.getURL().startsWith('app://shell'));
		return new Function('w', 'a', src)(w, a);
	}, [fn, arg]);
	const gameView = 'return w.contentView.children.find((v) => v.webContents.getURL().startsWith("https://empanadas.io/spin"))';

	await step('a toast while playing shows over the game', async () => {
		const page = await until('the toasts page', () => electronApp.context().pages().find((p) => p.url() === 'app://shell/toasts.html'));
		await page.evaluate(() => window.dispatchEvent(new Event('offline')));
		const view = await until('the toasts over the game', () => mainWin('const v = w.contentView.children.find((x) => x.webContents.getURL() === "app://shell/toasts.html"); return v && v.getVisible() && v.getBounds();'));
		assert.ok(view.height > 40, 'the toasts view is ' + view.height + ' tall');
		const [width, height] = await mainWin('return w.getContentSize();');
		assert.ok(view.y + view.height === height && Math.abs(view.x * 2 + view.width - width) <= 1, 'not at the bottom middle: ' + JSON.stringify(view));
		await page.waitForSelector('.toast:has-text("offline")');
		await shot('12-toast-over-game');
		await page.click('.toast');
		await until('the toasts to go', () => mainWin('const v = w.contentView.children.find((x) => x.webContents.getURL() === "app://shell/toasts.html"); return v && !v.getVisible();'));
	});

	await step('a Tower challenge over a game has its answers on it', async () => {
		const page = electronApp.context().pages().find((p) => p.url() === 'app://shell/toasts.html');
		await page.evaluate(() => new MutationObserver((_changes, seen) => {
			const b = document.querySelector('.heads-up .btn');
			if (b) { seen.disconnect(); b.click(); }
		}).observe(document.getElementById('toasts'), { childList: true }));
		await invite('AbCdEfGh00000003');
		await page.waitForSelector('.heads-up:has-text("NewChallenger challenged you to Tower Versus.")');
		const spin = () => win.evaluate(() => window.native.games.state()).then((s) => !!s && s.name === 'spin');
		await wait(800);
		assert.strictEqual(await page.locator('.heads-up').count(), 1, 'a click as it came up answered it');
		await shot('12-challenge-over-game');
		await page.screenshot({ path: path.join(out, '12-challenge.png') });
		await page.click('.heads-up button:has-text("Decline")');
		await until('the site to be told', () => site.state.answered.some(([id, accept]) => id === 'AbCdEfGh00000003' && accept === '0'));
		await until('the toasts to go', () => mainWin('const v = w.contentView.children.find((x) => x.webContents.getURL() === "app://shell/toasts.html"); return v && !v.getVisible();'));
		assert.ok(await spin(), 'the game was closed');
		assert.ok(await mainWin(gameView + '.webContents.isFocused()'), 'the game lost the keyboard');
	});

	await step('the game\'s own full screen takes the window with it, and back', async () => {
		const request = (js) => mainWin(gameView + '.webContents.executeJavaScript(a, true)', js);
		await request('document.documentElement.requestFullscreen()');
		await until('full screen', () => mainWin('return w.isFullScreen()'));
		await request('document.exitFullscreen()');
		await until('a window again', () => mainWin('return !w.isFullScreen()'));
		await request('document.documentElement.requestFullscreen()');
		await until('full screen', () => mainWin('return w.isFullScreen()'));
		await mainWin('w.setFullScreen(false)');
		await until('a window again', () => mainWin('return !w.isFullScreen()'));
		await until('the game out of its full screen', () => request('!document.fullscreenElement'));
	});

	await step('View > Zoom zooms the screens and moves the game below the taller bar, not the game', async () => {
		const zoom = (label) => electronApp.evaluate(({ Menu }, l) => Menu.getApplicationMenu().items.find((i) => i.label === 'View').submenu.items.find((i) => i.label === l && i.visible).click(), label);
		await zoom('Zoom In');
		await wait(300);
		const factor = await mainWin('return w.webContents.getZoomFactor()');
		assert.ok(factor > 1, 'the screens were not zoomed');
		assert.strictEqual(await mainWin(gameView + '.webContents.getZoomFactor()'), 1, 'the game was zoomed');
		assert.strictEqual((await mainWin(gameView + '.getBounds()')).y, Math.round(44 * factor));
		await zoom('Actual Size');
		await wait(300);
		assert.strictEqual((await mainWin(gameView + '.getBounds()')).y, 44);
	});

	await step('accepting one over a game opens Tower on the match', async () => {
		await invite('AbCdEfGh00000004');
		const page = electronApp.context().pages().find((p) => p.url() === 'app://shell/toasts.html');
		await page.waitForSelector('.heads-up');
		await wait(800);
		// Tower takes the match off its address as soon as it has read it.
		await electronApp.evaluate(({ app }) => {
			global.__e2eWent = [];
			app.on('web-contents-created', (e, c) => c.on('did-navigate', (e, url) => global.__e2eWent.push(url)));
		});
		await page.click('.heads-up button:has-text("Accept")');
		await until('Tower on the match', () => electronApp.evaluate(() => global.__e2eWent.some((url) => url.endsWith('/tower?vs=AbCdEfGh00000004'))));
		assert.ok(site.state.answered.some(([id, accept]) => id === 'AbCdEfGh00000004' && accept === '1'), 'the site was not told');
		await win.evaluate(() => window.native.games.play('spin'));
		await until('Spin again', () => win.evaluate(() => window.native.games.state()).then((s) => !!s && s.name === 'spin'));
	});

	await step('Home closes the game', async () => {
		await win.click('.titlebar button:has-text("Home")');
		await until('the game to close', () => win.evaluate(() => window.native.games.state()).then((s) => s === null));
		assert.ok(!electronApp.context().pages().some((p) => p.url().startsWith('https://empanadas.io/spin')));
		await win.waitForSelector('.game-card.recent .game-art.spin svg.game-glyph');
		await shot('04-games-jump-back-in');
	});

	await step('offline, Flappy still starts from the copy on disk', async () => {
		site.state.down = true;
		await win.click('.game-card:has-text("Flappy Empanada") button:has-text("Play")');
		const game = await until('the game page', () => electronApp.context().pages().find((p) => p.url().startsWith('https://empanadas.io/flappy')));
		await game.waitForLoadState('load', { timeout: 20000 });
		await wait(2500);
		const hasGame = await game.evaluate(() => !!document.querySelector('canvas, #game, body') && document.body.innerText.length > 0);
		assert.ok(hasGame, 'the page is empty');
		await shot('11-flappy-offline');
		await win.click('.titlebar button:has-text("Home")');
		await until('the game to close', () => win.evaluate(() => window.native.games.state()).then((s) => s === null));
		site.state.down = false;
	});

	await step('one of each in the window: the sidebar has the sections, your account opens Settings', async () => {
		const labels = await win.$$eval('.sidebar .nav-item', (els) => els.map((e) => e.querySelector('span:not(.nav-ic)').textContent.trim()));
		assert.deepStrictEqual(labels, ['Home', 'Games', 'Leaderboards', 'Friends', 'Messages', 'My Profile']);
		assert.ok(!(await win.$('.titlebar-avatar')), 'a second account button in the title bar');
		await win.click('.nav-account');
		await win.waitForSelector('.nav-account[aria-current="page"]');
		await win.waitForSelector('.setting:has-text("Sign Out")');
		await wait(300);
		await shot('12-sidebar-settings');
	});

	await step('Messages holds the keyboard while it is open and gives it back, and the sidebar is symbols when narrow', async () => {
		await win.click('.sidebar .nav-item:has-text("Home")');
		await win.waitForSelector('.home');
		await win.locator('.sidebar .nav-item:has-text("Messages")').focus();
		await win.keyboard.press('Enter');
		await until('Messages to have the focus', () => win.evaluate(() => !!document.activeElement.closest('.dm-sheet')));
		assert.ok(await win.evaluate(() => document.getElementById('content').inert), 'what is behind Messages can still be tabbed to');
		await win.evaluate(() => document.querySelector('.dm-sheet').focus());
		await win.keyboard.press('Escape');
		await win.waitForSelector('.dm-layer', { state: 'detached' });
		assert.ok(await win.evaluate(() => !document.getElementById('content').inert && document.activeElement.matches('.nav-item[data-screen="messages"]')), 'the focus was lost');
		const zoom = (to) => electronApp.evaluate(({ BrowserWindow }, factor) => {
			BrowserWindow.getAllWindows().find((w) => w.webContents.getURL().startsWith('app://shell')).webContents.setZoomFactor(factor);
		}, to);
		await zoom(1.8);
		try {
			await until('a narrow sidebar', () => win.evaluate(() => document.getElementById('sidebar').offsetWidth < 80));
			assert.strictEqual(await win.getAttribute('.nav-item[data-screen="games"]', 'title'), 'Games');
			await shot('12b-narrow');
		} finally {
			await zoom(1);
		}
		await until('the whole sidebar', () => win.evaluate(() => document.getElementById('sidebar').offsetWidth > 200));
	});

	await step('the app\'s own settings, in Settings: updates, the cache and the versions', async () => {
		await win.click('.sidebar .nav-item:has-text("Home")');
		await electronApp.evaluate(({ app }, link) => app.emit('second-instance', {}, ['electron', link], '/'), 'empanadas-io://appsettings');
		await win.waitForSelector('.nav-account[aria-current="page"]');
		await win.waitForSelector('.setting:has-text("Keep Spinning When Closed")');
		await win.waitForSelector('.setting:has-text("Check for Updates")');
		await win.waitForSelector('.setting:has-text("Game Recaps")');
		const atApp = await win.evaluate(() => {
			const part = document.querySelector('.settings-app').getBoundingClientRect();
			const content = document.querySelector('#content').getBoundingClientRect();
			return part.top - content.top;
		});
		assert.ok(atApp < 80, 'not scrolled to the app\'s part: ' + atApp);
		const versions = await win.$$eval('.version-row', (rows) => rows.map((r) => r.textContent));
		const want = await electronApp.evaluate(() => ({ electron: process.versions.electron, chrome: process.versions.chrome }));
		assert.ok(versions.some((t) => t.includes('Electron') && t.includes(want.electron)), 'no Electron version: ' + versions.join(' | '));
		assert.ok(versions.some((t) => t.includes('Chromium') && t.includes(want.chrome)), 'no Chromium version');
		await until('the cache size', () => win.$('.setting:has-text("Cache") .desc:not(:has-text("Working it out"))'));
		await win.click('.setting:has-text("Cache") button:has-text("Clear Cache")');
		await win.waitForSelector('.toast:has-text("Cache cleared")');
		await shot('13-app-settings');
		await win.evaluate(() => document.querySelector('.version-row').scrollIntoView({ block: 'center' }));
		await shot('14-app-settings-versions');
	});

	await step('Settings: Server Status, and the status page in a sheet', async () => {
		await win.waitForSelector('.setting:has-text("App Components")');
		const row = '.setting.status-row';
		await win.waitForSelector(row + ':has-text("Possible Outage")', { timeout: 15000 });
		assert.ok(await win.$(row + ' .status-dot.yellow.live'), 'no pulsing yellow light');
		await win.evaluate(() => document.querySelector('.status-row').scrollIntoView({ block: 'center' }));
		await shot('15-app-settings-server-status');

		const statusContents = () => electronApp.evaluate(({ webContents }) => {
			const c = webContents.getAllWebContents().find((w) => /statuspage\.io/.test(w.getURL()));
			return c ? c.id : null;
		});
		const inPage = (js) => electronApp.evaluate(({ webContents }, src) => {
			const c = webContents.getAllWebContents().find((w) => /statuspage\.io/.test(w.getURL()));
			// With a user gesture, as a click.
			return c ? c.executeJavaScript(src, true) : null;
		}, js);
		const pageView = () => electronApp.evaluate(({ BrowserWindow }) => {
			const w = BrowserWindow.getAllWindows().find((x) => x.webContents.getURL().startsWith('app://shell'));
			const v = w.contentView.children.find((c) => c.webContents && /statuspage\.io/.test(c.webContents.getURL()));
			return v ? { visible: v.getVisible(), bounds: v.getBounds() } : null;
		});

		await win.click(row);
		await win.waitForSelector('.status-sheet:has-text("Server Status")');
		await until('the status page on screen', async () => {
			const v = await pageView();
			return v && v.visible && v.bounds.width > 200 && v.bounds.height > 200;
		});
		const body = await win.$eval('.status-sheet-body', (el) => {
			const r = el.getBoundingClientRect();
			return { x: Math.round(r.left), y: Math.round(r.top), width: Math.round(r.width), height: Math.round(r.height) };
		});
		const view = await pageView();
		assert.ok(Math.abs(view.bounds.x - body.x) <= 1 && Math.abs(view.bounds.y - body.y) <= 1, 'the page is not over the sheet: ' + JSON.stringify([view.bounds, body]));
		assert.strictEqual(await inPage('getComputedStyle(document.querySelector(".updates-dropdown-container")).display'), 'none', 'Subscribe still shows');
		assert.strictEqual(await inPage('getComputedStyle(document.querySelector(".powered-by")).display'), 'none', 'Powered by still shows');
		assert.ok(await win.$('.status-sheet-back[hidden]'), 'Back shows before a link was followed');
		await shot('16-status-page-sheet');

		await inPage('document.querySelector("a.incident").click()');
		await win.waitForSelector('.status-sheet-back:not([hidden])');
		await win.click('.status-sheet-back');
		await win.waitForSelector('.status-sheet-back[hidden]', { state: 'attached' });
		await until('the page back', async () => (await inPage('location.pathname')) === '/');
		await inPage('document.querySelector("a.away").click()');
		await until('the browser opened', async () =>
			(await electronApp.evaluate(() => global.__e2eOpened)).includes('https://example.com/elsewhere'));
		assert.strictEqual(await inPage('location.hostname'), 'empanadas.statuspage.io');

		await win.click('.status-sheet button:has-text("Done")');
		await win.waitForSelector('.status-sheet', { state: 'detached' });
		await until('the page gone', async () => !(await statusContents()));
		assert.ok(!(await pageView()), 'the view is still in the window');
	});

	await step('Sign Out, from Settings, goes back to the welcome screen', async () => {
		await win.click('.nav-account');
		await win.click('.setting:has-text("Sign Out") button:has-text("Sign Out")');
		await win.click('.modal button:has-text("Sign Out")');
		await win.waitForSelector('.welcome', { timeout: 15000 });
		assert.ok(requests('/v2/auth/logout.php').length >= 1, 'the site was not told');
		const cookies = await electronApp.evaluate(async ({ session }) => {
			const all = [...await session.defaultSession.cookies.get({}), ...await session.fromPartition('persist:play').cookies.get({})];
			return all.filter((c) => c.name === 'UAK').length;
		});
		assert.strictEqual(cookies, 0, 'the session cookie is still kept');
	});

	await step('a link opened while signed out opens after signing in', async () => {
		await openLink('empanadas-io://leaderboard');
		await win.waitForSelector('.toast:has-text("Sign in to open that link.")');
		const before = (await electronApp.evaluate(() => global.__e2eOpened)).length;
		await win.click('text=Yup! Sign In');
		const all = await until('the browser to open', async () => {
			const list = await electronApp.evaluate(() => global.__e2eOpened);
			return list.length > before ? list : null;
		});
		await signInFrom(all[all.length - 1]);
		await win.waitForSelector('.board-scope', { timeout: 20000 });
	});

	await step('a session the site ended goes back to the welcome screen, which says so', async () => {
		site.state.sessions.clear();
		await win.click('[aria-label="Refresh"]');
		await win.waitForSelector('.welcome .lead:has-text("been signed out")', { timeout: 15000 });
	});

	if (consoleErrors.length) console.log('\n  console errors in the app\'s window:\n    ' + consoleErrors.join('\n    '));
	await electronApp.close();

	await step('a broken deploy of the screens: the app falls back to its own, and skips that one', async () => {
		site.state.resourceOverrides.set('js/main.js', 'throw new Error("a bad deploy");\n');
		const again = await _electron.launch({
			executablePath: require(path.join(root, 'node_modules', 'electron')),
			args: [...(asRoot ? ['--no-sandbox'] : []), path.join(__dirname, 'app'), '--no-update'],
			env: Object.assign({}, process.env, { E2E_PORT: String(port), E2E_USER_DATA: userData, E2E_RELEASE_KEYS: key.file, EMPANADAS_RESOURCES: 'on' })
		});
		try {
			const w = await again.firstWindow();
			await w.waitForURL(/^app:\/\/shell\//, { timeout: 20000 });
			await w.waitForSelector('.welcome', { timeout: 40000 });
			const status = await w.evaluate(() => window.native.resources.status());
			assert.strictEqual(status.serving, '', 'still serving the broken set');
			const marker = await w.evaluate(() => getComputedStyle(document.documentElement).getPropertyValue('--e2e-over-the-air').trim());
			assert.strictEqual(marker, '', 'not the app\'s own stylesheet');
			await w.screenshot({ path: path.join(out, '13-fallback-to-bundled.png') });
		} finally {
			await again.close();
		}
	});
	await site.close();
	key.close();
	fs.rmSync(tmp, { recursive: true, force: true });

	const failed = results.filter((r) => r[0] === 'FAIL');
	console.log('\n' + (results.length - failed.length) + ' of ' + results.length + ' end-to-end steps passed; screenshots in ' + out);
	if (failed.length || consoleErrors.length) process.exit(1);
}

main().catch((err) => {
	console.error(err);
	process.exit(1);
});
