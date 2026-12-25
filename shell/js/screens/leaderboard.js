// Refreshes while showing, at the pace the site's cache rebuilds. As iOS: LeaderboardView.swift.

import { h, replace, patch, icon } from '../dom.js';
import { num, plural, ago, GAMES, GAME_ORDER, openGames } from '../format.js';
import { load, staleBanner, errorState, skeleton } from '../data.js';
import { playerRow } from '../components.js';

const UNIT = { spin: 'spin', flappy: 'point', tower: 'floor', goop: 'point' };

// A game's second board, in the website's words.
const OTHER = {
	tower: {
		key: 'tower_daily', label: 'Today', best: 'daily_best',
		note: "Best runs on today's Daily Tower. A new one starts at 3 AM Eastern.",
		empty: "climbed today's Daily Tower yet"
	},
	goop: {
		key: 'goop_weekly', label: 'This Week', best: 'weekly_best',
		note: "Best runs on this week's challenge. A new one starts every Monday at 3 AM Eastern.",
		empty: "flown this week's challenge yet"
	}
};

// What was picked last, so Back and the sidebar return to it.
const picked = { game: 'spin', friends: false, other: new Set() };

function open(board) {
	const game = GAME_ORDER.includes(board) ? board : Object.keys(OTHER).find((name) => OTHER[name].key === board);
	if (!game) return;
	picked.game = game;
	if (game === board) picked.other.delete(game);
	else picked.other.add(game);
}

export function mount(container, { app, params }) {
	const inner = h('div', { class: 'content-inner narrow' });
	const banner = h('div');
	const updated = h('div', { class: 'sub' }, ' ');
	const gamePick = h('div', { class: 'segmented', role: 'group', 'aria-label': 'Game' });
	const scope = h('div', { class: 'board-scope' });
	const board = h('div');
	replace(container, inner);
	replace(inner, banner,
		h('div', { class: 'page-head' }, h('div', null, h('h1', null, 'Leaderboards'), updated), h('div', { class: 'actions' }, gamePick)),
		scope, board);

	if (params && params.game) {
		open(params.game);
		// Coming back with Back is to the board picked since.
		delete params.game;
	}
	const answers = { everyone: null, friends: null };
	let timer = null;
	let gone = false;

	const current = () => answers[picked.friends ? 'friends' : 'everyone'];

	function boardKey() {
		return OTHER[picked.game] && picked.other.has(picked.game) ? OTHER[picked.game].key : picked.game;
	}

	function subtitle(key, row) {
		if (row.private) return 'Private profile';
		if (key === 'spin') return 'Prestige ' + num(row.prestige) + ' · ' + plural(row.ascends, 'ascension');
		if (key === 'tower_daily' || key === 'goop_weekly') return '';
		if (key === 'goop') return row.level ? 'Reached level ' + num(row.level) : '';
		return row.recent !== undefined ? 'Last round ' + num(row.recent) : '';
	}

	function row(key, r, me) {
		const rank = Number(r.rank) || 0;
		return playerRow(r, {
			subtitle: subtitle(key, r),
			me,
			lead: h('div', { class: 'rank' + (rank >= 1 && rank <= 3 ? ' medal r' + rank : '') }, num(rank)),
			trail: r.private
				? h('span', { class: 'muted', title: 'Private' }, icon('lock'))
				: h('div', { style: { textAlign: 'right' } }, h('div', { class: 'score' }, num(r.score)), h('div', { class: 'muted small' }, UNIT[picked.game] + (Number(r.score) === 1 ? '' : 's'))),
			onOpen: () => app.navigate(me ? { screen: 'profile' } : { screen: 'profile', id: r.id })
		});
	}

	// For a board that doesn't list the player: their place from the site, their numbers from the dashboard.
	function ownRow(key, data) {
		const rank = Number(data.places && data.places[key]) || 0;
		const d = app.state.dashboard;
		if (rank < 1 || !d || !d.account) return null;
		const other = OTHER[picked.game] && OTHER[picked.game].key === key ? OTHER[picked.game] : null;
		const mine = d[picked.game] || {};
		const score = other ? data[other.best] : picked.game === 'spin' ? mine.lifetime : mine.high;
		if (score === null || score === undefined) return null;
		return row(key, { id: data.you, username: d.account.username, pfp: d.account.pfp, rank, score, prestige: mine.prestige, ascends: mine.ascends, recent: mine.recent, level: mine.furthest }, true);
	}

	function choices(label, options, now, pick) {
		return h('div', { class: 'segmented', role: 'group', 'aria-label': label, 'data-key': label }, options.map(([text, value]) =>
			h('button', { type: 'button', 'aria-pressed': String(value === now), onclick: () => { pick(value); draw(); } }, text)));
	}

	function drawHead(result) {
		const data = result && result.data;
		const games = openGames(data || app.state.dashboard);
		// Only sent to players let in while Goop's Galaxy is in early access.
		if (data && !games.includes(picked.game)) picked.game = 'spin';
		patch(gamePick, games.map((name) => h('button', {
			type: 'button',
			'aria-pressed': String(name === picked.game),
			onclick: () => { picked.game = name; draw(); }
		}, GAMES[name].name)));
		updated.textContent = data && data.generated ? 'Updated ' + ago(data.generated * 1000) : ' ';
		const other = OTHER[picked.game];
		const showing = !!other && picked.other.has(picked.game);
		patch(scope,
			choices('Players', [['Everyone', false], ['Friends', true]], picked.friends, (value) => {
				if (picked.friends === value) return;
				picked.friends = value;
				start();
			}),
			other ? choices(GAMES[picked.game].name + ' board', [['All Time', false], [other.label, true]], showing, (value) => {
				if (value) picked.other.add(picked.game);
				else picked.other.delete(picked.game);
			}) : null,
			showing ? h('span', { class: 'muted small' }, other.note) : null);
	}

	function draw() {
		const result = current();
		drawHead(result);
		patch(banner, staleBanner(result, refresh));
		if (!result || !result.data) {
			replace(board, result ? errorState(result, refresh) : skeleton(8, 40));
			return;
		}
		const data = result.data;
		const key = boardKey();
		const rows = Array.isArray(data[key]) ? data[key] : [];
		const listed = rows.some((r) => r.id === data.you);
		const own = listed ? null : ownRow(key, data);
		const other = OTHER[picked.game];
		const nobody = (picked.friends ? 'None of your friends have ' : 'Nobody has ') + (other && other.key === key ? other.empty : 'made it onto this board yet') + '. Be the first!';
		if (!board.querySelector('.list')) replace(board, h('div', { class: 'card flush' }, h('div', { class: 'list' })), h('div'));
		patch(board.querySelector('.list'), rows.length ? rows.map((r) => row(key, r, r.id === data.you)) : h('div', { class: 'list-empty' }, nobody));
		patch(board.lastChild,
			own ? h('div', { class: 'card flush board-own' }, h('div', { class: 'card-title' }, 'Your Place'), own) : null,
			h('p', { class: 'muted small board-note' }, picked.friends
				? 'You and your friends, whether or not your profiles are private.'
				: 'Private profiles keep their place, but their scores are hidden.'));
	}

	// As the website and iOS pace themselves.
	function pace() {
		const data = current() && current().data;
		const left = (data && data.ttl ? Number(data.ttl) : 45) - (data && data.age ? Number(data.age) : 0) + 2;
		return Math.min(120, Math.max(15, left)) * 1000;
	}

	function schedule() {
		clearTimeout(timer);
		if (!gone && !document.hidden) timer = setTimeout(() => refresh(), pace());
	}

	// A site or an app from before the friends board answers with everyone's.
	function take(friends, result) {
		if (gone || !result) return;
		const name = friends ? 'friends' : 'everyone';
		if (friends && result.data && result.data.scope !== 'friends') {
			if (!result.fresh) return;
			result = { ok: false, error: { code: 'unavailable', message: "The friends board isn't available yet. Update the app, or try again later." } };
		}
		if (!result.data && answers[name] && answers[name].data) return;
		answers[name] = result;
		if (friends === picked.friends) draw();
	}

	function fetchBoard(cached) {
		const friends = picked.friends;
		return load('leaderboard', friends ? { friends: true } : {}, (result) => take(friends, result), { cached }).finally(schedule);
	}

	const refresh = () => fetchBoard(false);
	const start = () => fetchBoard(!current());

	function seen() {
		if (document.hidden) clearTimeout(timer);
		else refresh();
	}

	draw();
	start();
	document.addEventListener('visibilitychange', seen);

	return {
		title: 'Leaderboards',
		refresh,
		destroy() {
			gone = true;
			clearTimeout(timer);
			document.removeEventListener('visibilitychange', seen);
		}
	};
}
