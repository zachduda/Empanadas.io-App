
import { h, replace, patch, button, icon } from '../dom.js';
import { num, short, ago, bytes, GAMES, openGames } from '../format.js';
import { gameArt, gameGlyph } from '../components.js';
import { get } from '../data.js';
import { alertBanners } from '../alerts.js';

const BUG_REPORT = 5;

export function mount(container, { app }) {
	const inner = h('div', { class: 'content-inner' });
	const cards = h('div', { class: 'grid two' });
	const foot = h('div', { class: 'muted small games-foot', hidden: true });
	const alerts = alertBanners(app, 'games');
	replace(container, inner);
	replace(inner, h('div', { class: 'page-head' }, h('div', null, h('h1', null, 'Games'))), alerts.el, cards, foot);

	let status = app.state.games;
	let dashboard = app.state.dashboard;
	let board = null;
	let gone = false;

	function rankIn(name) {
		if (!board || !Array.isArray(board[name])) return null;
		const me = board[name].find((row) => row.id === board.you);
		return me ? me.rank : Number(board.places && board.places[name]) || null;
	}

	// Three of the player's numbers for each game, as the iOS app's cards.
	function numbers(name) {
		const d = (dashboard && dashboard[name]) || {};
		if (name === 'spin') return [['Spins', d.lifetime], ['Prestige', d.prestige], ['Ascensions', d.ascends]];
		if (name === 'goop') return [['Best', d.high], ['Furthest', d.furthest], ['Runs', d.played]];
		return [[name === 'tower' ? 'Tallest' : 'Best', d.high], ['Last', d.recent], [name === 'tower' ? 'Runs' : 'Rounds', d.played]];
	}

	function offlineMark(name) {
		if (!status) return null;
		const mark = (cls, label, child, text) => h('span', { class: 'game-pill offline-mark ' + cls, role: 'img', title: label, 'aria-label': label }, child, text);
		if (status.games && status.games[name] && status.games[name].ready) {
			return mark('ready', 'Offline ready: plays without a connection', icon('cloud'), 'Offline');
		}
		if (status.syncing) return mark('', 'Downloading…', h('span', { class: 'spinner' }), 'Downloading');
		return mark('', 'Online only: downloaded the first time you play it', icon('download'), 'Online only');
	}

	function menu(name) {
		app.contextMenu([
			{ id: 'play', label: 'Play ' + GAMES[name].full },
			{ type: 'separator' },
			{ id: 'board', label: 'View Leaderboard' },
			{ id: 'report', label: 'Report a Problem…' }
		], (id) => {
			if (id === 'play') app.play(name);
			if (id === 'board') app.navigate({ screen: 'leaderboard', game: name });
			if (id === 'report') app.navigate({ screen: 'feedback', reason: BUG_REPORT });
		});
	}

	function card(name, recent) {
		const history = (status && status.history) || {};
		const rank = rankIn(name);
		const playing = status && status.playing === name;
		const full = GAMES[name].full;
		const el = h('div', { class: 'game-card ' + name + (recent ? ' recent' : '') },
			h('div', { class: 'art-watermark' }, gameGlyph(name)),
			h('div', { class: 'game-top' },
				gameArt(name),
				h('div', { class: 'game-heading' },
					h('h3', { class: 'game-title' }, full),
					h('div', { class: 'game-blurb' }, GAMES[name].blurb)),
				h('button', { type: 'button', class: 'icon-btn more', title: 'More', 'aria-label': 'More for ' + full, 'aria-haspopup': 'menu', onclick: () => menu(name) }, icon('more'))),
			h('div', { class: 'game-pills' },
				history[name] ? h('span', { class: 'game-pill played' }, icon('clock'), 'Played ' + ago(history[name])) : null,
				rank ? h('span', { class: 'game-pill', title: 'Your place on the leaderboard' }, icon('trophyFill'), '#' + num(rank)) : null,
				offlineMark(name)),
			h('div', { class: 'game-numbers' }, numbers(name).map(([label, value]) =>
				h('div', { class: 'game-number', title: dashboard ? num(value) + ' ' + label.toLowerCase() : null },
					h('b', null, dashboard ? short(value) : '–'), h('span', null, label)))),
			button(playing ? 'Playing' : 'Play', () => app.play(name), { kind: 'play-btn', icon: 'playFill', ariaLabel: (playing ? 'Playing ' : 'Play ') + full }));
		el.addEventListener('contextmenu', (e) => { e.preventDefault(); menu(name); });
		return el;
	}

	async function checkForUpdates(e) {
		e.currentTarget.disabled = true;
		try {
			status = await window.native.games.update();
		} catch (err) {
			app.toast("Couldn't check for updates. Try again.", 'error');
		}
		draw();
	}

	// Only what changed is swapped: the main process says how a download is going several times a second.
	function draw() {
		if (gone) return;
		const history = (status && status.history) || {};
		const recent = openGames(dashboard).sort((a, b) => (history[b] || 0) - (history[a] || 0))[0];
		patch(cards, openGames(dashboard).map((name) => card(name, !!history[recent] && name === recent)));
		foot.hidden = !status;
		if (!status) return;
		patch(foot,
			icon('download'),
			h('span', { title: status.files ? num(status.files) + ' game files kept on this computer' : null }, status.files ? bytes(status.bytes) : 'Downloads the first time you play'),
			status.syncing
				? h('span', { class: 'row-flex' }, '·', h('span', { class: 'spinner' }), 'Updating ' + num(status.progress.done) + ' of ' + num(status.progress.total))
				: status.syncedAt ? h('span', null, '· Checked ' + ago(status.syncedAt)) : null,
			!status.syncing && status.lastError ? h('span', null, '· ' + status.lastError) : null,
			button('Check for Updates', checkForUpdates, { kind: 'small', disabled: status.syncing || !navigator.onLine }));
	}

	draw();
	window.native.games.status().then((s) => { status = s; draw(); }, () => {});
	window.native.data.cached('leaderboard').then((r) => { if (r && r.data) { board = r.data; draw(); } }, () => {});
	if (!dashboard) window.native.data.cached('dashboard').then((r) => { if (r && r.data) { dashboard = r.data; draw(); } }, () => {});

	const offs = [
		app.on('games', (s) => { status = s; draw(); }),
		app.on('dashboard', (r) => { if (r && r.data) { dashboard = r.data; draw(); } })
	];
	window.addEventListener('online', draw);
	window.addEventListener('offline', draw);

	return {
		title: 'Games',
		async refresh() {
			const [s, b, d] = await Promise.all([window.native.games.status().catch(() => null), get('leaderboard'), get('dashboard')]);
			status = s || status;
			board = b.data || board;
			dashboard = d.data || dashboard;
			draw();
			if (!b.ok && !d.ok) app.toast(d.error.message, 'error');
		},
		destroy() {
			gone = true;
			window.removeEventListener('online', draw);
			window.removeEventListener('offline', draw);
			offs.forEach((off) => off());
			alerts.destroy();
		}
	};
}
