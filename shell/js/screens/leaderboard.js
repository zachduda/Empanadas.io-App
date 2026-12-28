// Refreshes while showing, at the pace the site's cache rebuilds. As iOS: LeaderboardView.swift.

import { h, replace, patch, icon } from '../dom.js';
import { num, plural, ago, GAMES, GAME_ORDER, openGames } from '../format.js';
import { load, staleBanner, errorState, skeleton } from '../data.js';
import { playerRow, gameGlyph } from '../components.js';

const UNIT = { spin: 'spin', flappy: 'point', tower: 'floor', goop: 'point' };

const TITLES = {
	spin: ['Most Manual Spins', 'Ranked by spins made by hand.'],
	flappy: ['Best Flappy Scores', "Ranked by each player's best run."],
	tower: ['Tallest Towers', "Ranked by each player's tallest stack."],
	goop: ["Goop's Galaxy Aces", "Ranked by each player's best run."]
};

// A game's second board, in the website's words.
const OTHER = {
	tower: {
		key: 'tower_daily', label: 'Today', title: "Today's Daily Tower", best: 'daily_best',
		note: "Best runs on today's Daily Tower. A new one starts at 3 AM Eastern.",
		empty: "climbed today's Daily Tower yet"
	},
	goop: {
		key: 'goop_weekly', label: 'This Week', title: "This Week's Challenge", best: 'weekly_best',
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
	const about = h('div', { class: 'board-about' });
	const updated = h('div', { class: 'board-live' });
	const gamePick = h('div', { class: 'board-places', role: 'group', 'aria-label': 'Game' });
	const scope = h('div', { class: 'board-scope' });
	const board = h('div');
	replace(container, inner);
	replace(inner, banner,
		h('div', { class: 'page-head' }, h('h1', null, 'Leaderboards')),
		h('div', { class: 'board-banner wave-banner' }, h('div', { class: 'board-top' }, h('span', { class: 'board-cup', 'aria-hidden': 'true' }, icon('trophyFill')), about, updated), gamePick),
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
		if (row.private) return 'Private Profile';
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
		patch(gamePick, games.map((name) => {
			const place = Number(data && data.places && data.places[OTHER[name] && picked.other.has(name) ? OTHER[name].key : name]) || 0;
			return h('button', {
				type: 'button',
				class: 'board-place',
				'data-key': name,
				'aria-pressed': String(name === picked.game),
				onclick: () => { picked.game = name; draw(); }
			}, h('span', { class: 'game' }, gameGlyph(name), GAMES[name].name),
			h('span', { class: 'place', 'aria-hidden': 'true' }, place ? '#' + num(place) : '–'),
			h('span', { class: 'sr-only' }, place ? ", you're number " + num(place) : ", you're not on it yet"));
		}));
		const other = OTHER[picked.game];
		const showing = !!other && picked.other.has(picked.game);
		patch(about, h('h2', null, showing ? other.title : TITLES[picked.game][0]),
			h('p', null, picked.friends ? 'Ranked among you and your friends.' : TITLES[picked.game][1]));
		updated.hidden = !(data && data.generated);
		if (!updated.hidden) patch(updated, h('span', { class: 'dot' + (navigator.onLine ? ' on' : '') }), navigator.onLine ? 'Updated ' + ago(data.generated * 1000) : 'Saved for offline');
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
