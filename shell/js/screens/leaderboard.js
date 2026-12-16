// Refreshes while showing, at the pace the site's cache rebuilds.

import { h, replace } from '../dom.js';
import { num, ago, GAMES, GAME_ORDER } from '../format.js';
import { load, staleBanner, errorState, skeleton } from '../data.js';
import { playerRow } from '../components.js';


// Each game's board, then today's Daily Tower (the site's tower_daily).
const BOARDS = GAME_ORDER.concat('tower_daily');
const BOARD_NAMES = { tower_daily: 'Daily' };

export function mount(container, { app, params }) {
	const inner = h('div', { class: 'content-inner narrow' });
	replace(container, inner);
	let game = BOARDS.includes(params && params.game) ? params.game : 'spin';
	let last = null;
	let timer = null;

	function subtitle(name, row) {
		if (row.private) return 'Private profile';
		if (name === 'spin') return 'Prestige ' + num(row.prestige) + ' · ' + num(row.ascends) + ' ascensions';
		if (name === 'tower_daily') return '';
		return row.recent !== undefined ? 'Last round ' + num(row.recent) : '';
	}

	function draw() {
		const result = last;
		const segmented = h('div', { class: 'segmented', role: 'group', 'aria-label': 'Game' },
			BOARDS.map((name) => h('button', {
				type: 'button',
				'aria-pressed': String(name === game),
				title: name === 'tower_daily' ? 'Today\'s Daily Tower' : null,
				onclick: () => { game = name; draw(); }
			}, BOARD_NAMES[name] || GAMES[name].name)));
		const head = h('div', { class: 'page-head' },
			h('div', null, h('h1', null, 'Leaderboards'),
				h('div', { class: 'sub' }, result && result.data ? 'Updated ' + ago((result.data.generated || 0) * 1000) : ' ')),
			h('div', { class: 'actions' }, segmented));

		if (!result) {
			replace(inner, head, skeleton(8, 40));
			return;
		}
		if (!result.data) {
			replace(inner, head, errorState(result, refresh));
			return;
		}
		const rows = Array.isArray(result.data[game]) ? result.data[game] : [];
		const you = result.data.you;
		const unit = game === 'spin' ? 'spins' : game === 'flappy' ? 'points' : 'floors';
		const note = game === 'tower_daily'
			? h('p', { class: 'muted small', style: { margin: '-8px 0 14px' } }, 'Best runs on today\'s Daily Tower. A new one starts at midnight UTC.') : null;
		replace(inner, staleBanner(result, refresh), head, note,
			h('div', { class: 'card flush' }, rows.length ? h('div', { class: 'list' }, rows.map((row) => {
				const r = Number(row.rank) || 0;
				const rank = h('div', { class: 'rank' + (r >= 1 && r <= 3 ? ' medal r' + r : '') }, String(r));
				const el = playerRow(row, {
					subtitle: subtitle(game, row),
					me: row.id === you,
					trail: row.private ? null : h('div', { style: { textAlign: 'right' } },
						h('div', { class: 'score' }, num(row.score)), h('div', { class: 'muted small' }, unit)),
					onOpen: () => app.navigate({ screen: 'profile', id: row.id })
				});
				el.insertBefore(rank, el.firstChild);
				return el;
			})) : h('div', { class: 'list-empty' }, game === 'tower_daily' ? 'Nobody has climbed today\'s Daily Tower yet.' : 'Nobody on this board yet.')));
	}

	function schedule() {
		clearTimeout(timer);
		const ttl = last && last.data && last.data.ttl ? Number(last.data.ttl) : 45;
		const age = last && last.data && last.data.age ? Number(last.data.age) : 0;
		const wait = Math.max(15, ttl - age + 2) * 1000;
		timer = setTimeout(() => refresh().finally(schedule), wait);
	}

	function render(result) {
		if (!result || (!result.data && last && last.data)) return;
		last = result;
		draw();
	}

	function refresh() {
		return load('leaderboard', {}, render, { cached: false });
	}

	draw();
	load('leaderboard', {}, render).finally(schedule);

	return {
		title: 'Leaderboards',
		refresh,
		destroy() { clearTimeout(timer); }
	};
}
