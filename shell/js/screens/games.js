
import { h, replace, button, icon } from '../dom.js';
import { num, ago, bytes, GAMES, GAME_ORDER } from '../format.js';
import { gameArt } from '../components.js';

// The site's "bug_report" subject (feedbackSubjects() in v2/_lib.php).
const BUG_REPORT = 5;
const REPORT_REASON = { spin: BUG_REPORT, flappy: BUG_REPORT, tower: BUG_REPORT };

export function mount(container, { app }) {
	const inner = h('div', { class: 'content-inner' });
	replace(container, inner);

	let status = app.state.games;
	let dashboard = app.state.dashboard;
	let board = null;

	function rankIn(name) {
		if (!board || !Array.isArray(board[name])) return null;
		const me = board[name].find((row) => row.id === board.you);
		return me ? me.rank : null;
	}

	function statsOf(name) {
		const d = dashboard || {};
		if (name === 'spin') {
			const s = d.spin || {};
			return [['Spins', s.lifetime], ['Prestige', s.prestige], ['Ascensions', s.ascends]];
		}
		const g = d[name] || {};
		return [['Best', g.high], ['Last', g.recent], ['Rounds', g.played]];
	}

	function offlineMark(name) {
		if (!status) return null;
		const mark = (cls, label, child) => h('span', { class: 'offline-mark ' + cls, role: 'img', title: label, 'aria-label': label }, child);
		if (status.games && status.games[name] && status.games[name].ready) {
			return mark('ready', 'Offline ready: plays without a connection', icon('cloud'));
		}
		if (status.syncing) return mark('', 'Downloading…', h('span', { class: 'spinner' }));
		return mark('', 'Online only: downloaded the first time you play it', icon('download'));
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
			if (id === 'report') app.navigate({ screen: 'feedback', reason: REPORT_REASON[name] });
		});
	}

	function card(name, recent) {
		const history = (status && status.history) || {};
		const rank = rankIn(name);
		const playing = status && status.playing === name;
		const el = h('div', { class: 'card game-card' + (recent ? ' recent' : '') },
			gameArt(name, { badge: rank ? h('span', { class: 'badge' }, '#' + num(rank)) : null }),
			h('div', null,
				recent ? h('div', { class: 'eyebrow' }, 'Jump back in') : null,
				h('h3', { class: 'game-title' }, GAMES[name].full, offlineMark(name)),
				h('div', { class: 'muted small', style: { marginTop: '2px' } }, GAMES[name].blurb)),
			h('div', { class: 'stats' }, statsOf(name).map(([k, v]) =>
				h('div', { class: 'stat' }, h('div', { class: 'k' }, k), h('div', { class: 'v', title: num(v) }, num(v))))),
			h('div', { class: 'meta' },
				h('span', null, history[name] ? 'Played ' + ago(history[name]) : 'Not played on this computer yet')),
			h('div', { class: 'foot' },
				button(playing ? 'Playing' : 'Play', () => app.play(name), { kind: 'primary', icon: 'play' }),
				h('div', { class: 'spacer' }),
				h('button', { type: 'button', class: 'icon-btn more', title: 'More', 'aria-label': 'More for ' + GAMES[name].full, 'aria-haspopup': 'menu', onclick: () => menu(name) }, icon('more'))));
		el.addEventListener('contextmenu', (e) => { e.preventDefault(); menu(name); });
		return el;
	}

	function draw() {
		const history = (status && status.history) || {};
		const recent = GAME_ORDER.slice().sort((a, b) => (history[b] || 0) - (history[a] || 0))[0];
		const hasRecent = !!history[recent];

		const foot = status ? h('div', { class: 'muted small games-foot' },
			icon('download'),
			h('span', { title: status.files ? num(status.files) + ' game files kept on this computer' : null }, status.files ? bytes(status.bytes) : 'Downloads the first time you play'),
			status.syncing
				? h('span', { class: 'row-flex' }, '·', h('span', { class: 'spinner' }), 'Updating ' + num(status.progress.done) + ' of ' + num(status.progress.total))
				: status.syncedAt ? h('span', null, '· Checked ' + ago(status.syncedAt)) : null,
			button('Check for Updates', async (e) => {
				const btn = e.currentTarget;
				btn.disabled = true;
				status = await window.native.games.update();
				draw();
			}, { kind: 'quiet small', disabled: status.syncing || !navigator.onLine })) : null;

		replace(inner,
			h('div', { class: 'page-head' }, h('div', null, h('h1', null, 'Games'), h('div', { class: 'sub' }, 'Kept on this computer, so they start fast and work offline.'))),
			h('div', { class: 'grid three' }, GAME_ORDER.map((name) => card(name, hasRecent && name === recent))),
			foot);
	}

	draw();
	window.native.games.status().then((s) => { status = s; draw(); });
	window.native.data.cached('leaderboard').then((r) => { if (r && r.data) { board = r.data; draw(); } });
	if (!dashboard) window.native.data.cached('dashboard').then((r) => { if (r && r.data) { dashboard = r.data; draw(); } });

	const offs = [
		app.on('games', (s) => { status = s; draw(); }),
		app.on('dashboard', (r) => { if (r && r.data) { dashboard = r.data; draw(); } })
	];

	return {
		title: 'Games',
		async refresh() {
			status = await window.native.games.status();
			const b = await window.native.data.load('leaderboard');
			if (b && b.data) board = b.data;
			draw();
		},
		destroy() { offs.forEach((off) => off()); }
	};
}
