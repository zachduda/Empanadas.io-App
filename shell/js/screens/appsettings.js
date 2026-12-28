// The app's own part of Settings, below the account's (settings.js mounts it): updates, cache, kept games, Keep Spinning When Closed, notifications, versions (for bug reports) and Server Status. None needs the site, so it shows offline.

import { h, patch, button, busy, icon, copyText } from '../dom.js';
import { setting, settingsGroup, settingSwitch as toggle } from '../components.js';
import { num, ago, bytes, GAMES, openGames } from '../format.js';
import { levelOf, statusDot, openStatusSheet } from '../statussheet.js';

// The main process caches Statuspage's answer for as long.
const STATUS_EVERY = 60 * 1000;

const UPDATE_TEXT = {
	idle: 'Checks by itself every few hours, and asks before downloading and again before installing.',
	checking: 'Checking for updates…',
	'up-to-date': "You're up to date.",
	available: 'A new version is available.',
	downloading: 'Downloading the update…',
	verifying: "Checking the update's signature…",
	ready: 'The update is ready to install.',
	installing: 'Installing. The app will restart.',
	declined: 'Update postponed.',
	error: "Couldn't check for updates."
};

// The updater asks before it downloads or installs.
const UPDATE_BUTTON = { checking: 'Checking…', available: 'Get Update…', declined: 'Get Update…', ready: 'Install…' };

const WORKING = ['checking', 'downloading', 'verifying', 'installing'];

const PLATFORM = { darwin: 'Mac', win32: 'Windows', linux: 'Linux' };

// Returns its refresh and destroy.
export function mountAppPart(inner, { app }) {
	let info = app.state.info || {};
	let games = app.state.games;
	let bg = { available: false, enabled: false };
	let update = { status: 'idle' };
	let cacheBytes = null;
	let clearing = false;
	let looks = null;
	let checkingAll = false;
	const canCheckAll = !!(window.native && window.native.resources && window.native.resources.check);
	let prefs = { notifications: true, messagePreviews: true };
	let serverLevel = 'checking';
	const hasStatus = !!(window.native && window.native.status);
	const offs = [];

	function updateRows() {
		const s = update.status || 'idle';
		let text = UPDATE_TEXT[s] || UPDATE_TEXT.idle;
		if (update.version && ['available', 'declined', 'downloading', 'verifying', 'ready', 'installing'].includes(s)) {
			text = text.replace(/\.$/, '') + ' (' + update.version + ').';
		}
		if (s === 'up-to-date' && info.version) text = "You're up to date. " + info.version + ' is the latest version.';
		// One was found, and it is getting it that failed.
		if (s === 'error' && update.version && update.version !== info.version) text = "Couldn't update to " + update.version + '.';
		if (s === 'error' && update.error) text += ' ' + update.error;
		const rows = [setting('Empanadas.io ' + (info.version || ''), text,
			button(UPDATE_BUTTON[s] || 'Check for Updates', (e) => busy(e.currentTarget, async () => {
				const r = await window.native.updater.check().catch(() => ({ status: 'error' }));
				if (r && r.status) update = r;
				if (!r || r.status === 'idle') app.toast('Updates are turned off in this copy of the app.', 'info');
				draw();
			}), { kind: 'small primary', icon: UPDATE_BUTTON[s] && s !== 'checking' ? 'download' : 'refresh', disabled: WORKING.includes(s) }), 'download')];
		if (s === 'downloading') {
			const pct = Math.round((Number(update.progress) || 0) * 100);
			rows.push(h('div', { class: 'setting' },
				h('div', { class: 'main' },
					h('div', { class: 'meter', role: 'progressbar', 'aria-label': 'Update download', 'aria-valuemin': '0', 'aria-valuemax': '100', 'aria-valuenow': String(pct) },
						h('span', { style: { width: pct + '%' } })),
					h('div', { class: 'desc' }, pct + '%'))));
		}
		return rows;
	}

	function storageRows() {
		const s = games || {};
		const syncing = !!s.syncing;
		const rows = [
			setting('Cache', (cacheBytes === null ? 'Working it out…' : bytes(cacheBytes) + '.') +
				" Fixes screens or games that look out of date. You stay signed in, and your saves and downloaded games aren't touched.",
			button(clearing ? 'Clearing…' : 'Clear Cache', clearCache, { kind: 'small', icon: 'trash', disabled: clearing }), 'trash'),
			setting('Game Files',
				(s.files ? num(s.files) + ' files, ' + bytes(s.bytes) : 'Nothing kept yet') +
				(s.syncedAt ? ' · checked ' + ago(s.syncedAt) : '') +
				(syncing && s.progress ? ' · updating ' + num(s.progress.done) + ' of ' + num(s.progress.total) : '') +
				(!syncing && s.lastError ? ' · ' + s.lastError : ''),
				[canCheckAll ? null : button('Check Now', (e) => fetchGames(e, 'update'), { kind: 'small', disabled: syncing || !navigator.onLine }),
					button('Download Again', async (e) => {
						const event = { currentTarget: e.currentTarget };
						const sure = await app.confirm({ title: 'Download the games again?', message: 'The copy on this computer is deleted and fetched fresh from empanadas.io. Your saves are not touched.', confirm: 'Download Again' });
						if (sure) fetchGames(event, 'clear');
					}, { kind: 'small', disabled: syncing || !navigator.onLine })], 'download')
		];
		for (const name of openGames(app.state.dashboard)) {
			const ready = s.games && s.games[name] && s.games[name].ready;
			rows.push(setting(GAMES[name].full,
				ready ? 'Downloaded. Plays without a connection.' : (syncing ? 'Downloading…' : 'Not fully downloaded yet.'),
				ready ? h('span', { class: 'badge success' }, icon('check'), 'Ready') : h('span', { class: 'badge' }, syncing ? 'Downloading' : 'Online Only')));
		}
		return rows;
	}

	async function clearCache() {
		clearing = true;
		draw();
		const r = await window.native.cache.clear().catch(() => null);
		app.toast(r && r.ok ? 'Cache cleared.' : "Part of the cache couldn't be cleared.", r && r.ok ? 'success' : 'error');
		const size = await window.native.cache.size().catch(() => null);
		cacheBytes = size ? size.bytes : cacheBytes;
		clearing = false;
		draw();
	}

	function fetchGames(e, how) {
		return busy(e.currentTarget, async () => {
			games = await window.native.games[how]().catch(() => games);
			draw();
		});
	}

	function looksText(r) {
		const checked = r.checkedAt ? ' Checked ' + ago(r.checkedAt) + '.' : '';
		if (r.serving) return 'The latest from empanadas.io, updated ' + ago(r.updatedAt) + '.' + checked;
		return 'Built into this version of the app.' + (r.enabled ? checked : '');
	}

	// Apps from before native.info() carried versions still say them in the user agent.
	function fromUserAgent(name) {
		const m = new RegExp('\\b' + name + '/([0-9.]+)').exec(navigator.userAgent || '');
		return m ? m[1] : null;
	}

	function versionLines() {
		const v = Object.assign({ electron: fromUserAgent('Electron'), chrome: fromUserAgent('Chrome') }, info.versions || {});
		return [
			['Empanadas.io', info.version ? info.version + (info.packaged === false ? ' (from source)' : '') : null],
			['Electron', v.electron],
			['Chromium', v.chrome],
			['Node.js', v.node],
			['V8', v.v8],
			['System', info.os ? info.os + (info.arch ? ' (' + info.arch + ')' : '') : (PLATFORM[info.platform] || info.platform)]
		].filter(([, value]) => value);
	}

	async function checkAll() {
		checkingAll = true;
		draw();
		try {
			const r = await window.native.resources.check();
			if (r) {
				looks = r.resources || looks;
				games = r.games || games;
				const res = r.result || {};
				if (res.status === 'failed' || (games && games.lastError)) {
					const why = res.status === 'failed' ? res.error : games.lastError;
					app.toast("Couldn't finish checking" + (why ? ': ' + String(why).slice(0, 120) : '') + '. Try again later.', 'error');
				} else if (res.changed) app.toast('Downloaded new app components. Restart the app to use them.', 'success');
				else app.toast('Everything is up to date.', 'success');
			}
		} catch (err) {
			app.toast("Couldn't check right now.", 'error');
		}
		checkingAll = false;
		draw();
	}

	function aboutRows() {
		const lines = versionLines();
		const rows = lines.map(([label, value]) => h('div', { class: 'setting version-row' },
			h('div', { class: 'main' }, h('div', { class: 'title' }, label)),
			h('div', { class: 'control' }, h('code', { class: 'selectable' }, value))));
		if (looks) {
			rows.push(setting('App Components and Games', looksText(looks) + ((looks.kept && looks.kept !== looks.serving) ? ' A newer set downloaded. Restart the app to use it.' : ''),
				canCheckAll ? button(checkingAll ? 'Checking…' : 'Check Now', checkAll, { kind: 'small', icon: 'refresh', disabled: checkingAll || (games && games.syncing) || !navigator.onLine }) : null));
		}
		const ua = info.userAgent || navigator.userAgent;
		if (ua) {
			rows.push(h('div', { class: 'setting' },
				h('div', { class: 'main' },
					h('div', { class: 'title' }, 'User Agent'),
					h('div', { class: 'desc selectable mono-wrap' }, ua))));
		}
		rows.push(setting('Copy Version Info', 'For a bug report or Send Feedback.',
			button('Copy', async () => {
				const text = lines.map(([label, value]) => label + ': ' + value).join('\n') +
					(ua ? '\nUser Agent: ' + ua : '');
				if (await copyText(text)) app.toast('Copied the version info.', 'success');
				else app.toast("Couldn't copy. Select the text instead.", 'error');
			}, { kind: 'small' }), 'info'));
		return rows;
	}

	function statusRows() {
		const online = navigator.onLine;
		const text = online ? levelOf(serverLevel).title : "You're Offline";
		const row = h('button', {
			type: 'button', class: 'setting status-row'
		},
		h('span', { class: 'status-light' }, online ? statusDot(serverLevel) : icon('offline')),
		h('div', { class: 'main' },
			h('div', { class: 'title' }, text),
			h('div', { class: 'desc' }, online ? 'View the full status page' : "The status shows once you're back online.")),
		icon('chevron', 'trail'));
		row.addEventListener('click', () => openStatusSheet());
		return [row];
	}

	async function checkStatus(force = false) {
		if (!hasStatus || !navigator.onLine || (document.hidden && !force)) return;
		const r = await window.native.status.get(force).catch(() => null);
		const next = r && r.level ? r.level : 'unknown';
		if (next !== serverLevel) {
			serverLevel = next;
			draw();
		}
	}

	async function setPref(change) {
		prefs = await window.native.prefs.set(change);
		draw();
	}

	function frameRateRow() {
		if (!('frameRate' in prefs)) return null;
		const caps = [30, 60, 120].filter((fps) => !prefs.refreshRate || fps <= prefs.refreshRate);
		const current = caps.includes(Number(prefs.frameRate)) ? Number(prefs.frameRate) : 0;
		const auto = 'Auto' + (prefs.refreshRate ? ' (' + prefs.refreshRate + ')' : '');
		return setting('Game Frame Rate', 'Auto matches your display. A lower cap can save power. Applies from the next game you open.',
			h('div', { class: 'segmented', role: 'group', 'aria-label': 'Game Frame Rate' },
				[[auto, 0]].concat(caps.map((fps) => [String(fps), fps])).map(([label, value]) => h('button', {
					type: 'button',
					'aria-pressed': String(current === value),
					onclick: () => { if (current !== value) setPref({ frameRate: value }); }
				}, label))));
	}

	function lowPowerRow() {
		if (!('lowPower' in prefs)) return null;
		return setting('Low Power Mode', 'Games run at up to 30 FPS with fewer effects. Applies from the next game you open.',
			toggle(prefs.lowPower === true, async (on) => {
				await setPref({ lowPower: on });
				return prefs.lowPower === on;
			}, { label: 'Low Power Mode' }));
	}

	const prefSwitch = (name, label, disabled = false) => toggle(prefs[name] !== false, async (on) => {
		await setPref({ [name]: on });
		return prefs[name] === on;
	}, { disabled, label });

	// Apps from before the kinds had switches have the one.
	const hasKinds = () => 'notifyFriends' in prefs;

	function notificationRows() {
		const off = prefs.notifications === false;
		const kind = (name, title, desc) => setting(title, desc, prefSwitch(name, title, off));
		return [
			setting('Notifications', hasKinds() ? 'Turns all of them on or off.' : 'Friend requests and messages, when the app is in the background.', prefSwitch('notifications', 'Notifications'), 'bell'),
			...(hasKinds() ? [
				kind('notifyMessages', 'Messages', 'Reply or mark one as read from the notification.'),
				setting('Message Previews', 'What a message says. Encrypted conversations never show one.', prefSwitch('messagePreviews', 'Message Previews', off || prefs.notifyMessages === false)),
				kind('notifyFriends', 'Friend Requests', 'New requests, and answers to yours.'),
				kind('notifyChallenges', 'Tower Versus Challenges', 'When a friend challenges you, or takes you up on one.'),
				kind('notifyScores', 'Friends Beating Your Best', "In Flappy Empanada, Empanada Tower and Goop's Galaxy."),
				kind('notifyReminders', 'Daily Reward Reminder', 'Before your streak runs out.'),
				kind('notifyPosts', 'Announcements', 'News from Empanadas.io.')
			] : [setting('Message Previews', 'What a message says, in its notification. Encrypted conversations never show one.', prefSwitch('messagePreviews', 'Message Previews', off))]),
			prefs.notificationSettings ? setting('Notification Settings', 'Sounds, banners and Do Not Disturb are set on your computer.',
				button('Open', () => window.native.external.open('notifications'), { kind: 'small', icon: 'external' })) : null
		];
	}

	// Each group is made once and only its changed rows are swapped: a download redraws this several times a second, and a click on a row being replaced is lost.
	const groups = new Map();
	function group(title, rows, foot = null) {
		if (!groups.has(title)) groups.set(title, settingsGroup(title, [], ' '));
		patch(groups.get(title).querySelector('.card'), rows);
		groups.get(title).querySelector('.foot').textContent = foot || '';
		return groups.get(title);
	}

	function draw() {
		patch(inner,
			group('Updates', updateRows()),
			group('This Computer', [
				setting('Keep Spinning When Closed', bg.available
					? 'Closing the window during Spin keeps your Auto Spinners going from the ' + (info.isMac ? 'menu bar' : 'system tray') + ', until 100,000 Spins.'
					: 'Not available on this computer.',
				toggle(bg.enabled, async (on) => {
					bg = await window.native.background.set(on);
					draw();
					return bg.enabled === on;
				}, { disabled: !bg.available, label: 'Keep Spinning When Closed' })),
				lowPowerRow(),
				frameRateRow()
			]),
			group('Notifications', notificationRows(), hasKinds() ? 'Shown while the app is open. The daily reminder comes at 8 PM if you haven\'t claimed your peppers, and pauses after three days without a claim. You\'re told of a beaten best once a day per game at most. ' +
				'You\'re still told when a new device asks for your messages with Messages off.' : null),
			group('Storage', storageRows()),
			group('About This App', aboutRows()),
			hasStatus ? group('Server Status', statusRows()) : null);
	}

	draw();
	Promise.all([
		window.native.info(), window.native.background.status(), window.native.updater.state(),
		window.native.cache.size(), window.native.prefs.get(), window.native.games.status(),
		window.native.resources ? window.native.resources.status().catch(() => null) : null
	].map((p) => Promise.resolve(p).catch(() => null))).then(([i, b, u, c, p, g, r]) => {
		info = i || info;
		bg = b || bg;
		update = u || update;
		cacheBytes = c ? c.bytes : null;
		prefs = p || prefs;
		games = g || games;
		looks = r || null;
		draw();
	});
	offs.push(window.native.updater.onState((s) => { update = s; draw(); }));
	if (hasStatus) {
		checkStatus();
		const timer = setInterval(() => checkStatus(), STATUS_EVERY);
		const onOnline = () => { draw(); checkStatus(true); };
		const onOffline = () => draw();
		window.addEventListener('online', onOnline);
		window.addEventListener('offline', onOffline);
		offs.push(() => {
			clearInterval(timer);
			window.removeEventListener('online', onOnline);
			window.removeEventListener('offline', onOffline);
		});
	}
	offs.push(app.on('games', (s) => { games = s; draw(); }));
	offs.push(app.on('background', (s) => { bg = s; draw(); }));

	return {
		refresh: () => Promise.all([
			window.native.cache.size().then((c) => { cacheBytes = c ? c.bytes : cacheBytes; draw(); }),
			checkStatus(true)
		]),
		destroy() { offs.forEach((off) => off()); }
	};
}
