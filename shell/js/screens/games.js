
import { h, replace, button, icon } from '../dom.js';
import { num, ago, bytes, GAMES, GAME_ORDER } from '../format.js';
import { gameArt } from '../components.js';
import { alertBanners } from '../alerts.js';

const BUG_REPORT = 5;
const REPORT_REASON = { spin: BUG_REPORT, flappy: BUG_REPORT, tower: BUG_REPORT };

export function mount(container, { app }) {
	const inner = h('div', { class: 'content-inner' });
	replace(container, inner);

	let status = app.state.games;
	let dashboard = app.state.dashboard;
	let board = null;
	const alerts = alertBanners(app, 'games');

	function rankIn(name) {
		if (!board || !Array.isArray(board[name])) return null;
		const me = board[name].find((row) => row.id === board.you);
		return me ? me.rank : null;
	}

	// One number per game; the rest are on the leaderboards and the profile.
	function headline(name) {
		const d = dashboard || {};
		return name === 'spin' ? ['Spins', (d.spin || {}).lifetime] : ['Best', (d[name] || {}).high];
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
		const [statLabel, statValue] = headline(name);
		const el = h('div', { class: 'card game-card ' + name + (recent ? ' recent' : '') },
			gameArt(name, { badge: rank ? h('span', { class: 'badge' }, '#' + num(rank)) : null }),
			h('div', null,
				recent ? h('div', { class: 'eyebrow' }, 'Jump back in') : null,
				h('div', { class: 'game-title-row' }, h('h3', { class: 'game-title' }, GAMES[name].full, offlineMark(name)), h('button', { type: 'button', class: 'icon-btn more', title: 'More', 'aria-label': 'More for ' + GAMES[name].full, 'aria-haspopup': 'menu', onclick: () => menu(name) }, icon('more'))),
				history[name] ? null : h('div', { class: 'muted small', style: { marginTop: '2px' } }, GAMES[name].blurb)),
			h('div', { class: 'meta' },
				statValue ? h('span', { class: 'headline', title: num(statValue) + ' ' + statLabel.toLowerCase() }, h('b', null, num(statValue)), ' ' + statLabel.toLowerCase()) : null,
				statValue && history[name] ? h('span', null, '·') : null,
				history[name] ? h('span', null, 'Played ' + ago(history[name])) : null),
			h('div', { class: 'foot' },
				button(playing ? 'Playing' : 'Play', () => app.play(name), { kind: 'play-btn', icon: 'play', ariaLabel: (playing ? 'Playing ' : 'Play ') + GAMES[name].full })));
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
			h('div', { class: 'page-head' }, h('div', null, h('h1', null, 'Games'))),
			alerts.el,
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
		destroy() {
			offs.forEach((off) => off());
			alerts.destroy();
		}
	};
}
