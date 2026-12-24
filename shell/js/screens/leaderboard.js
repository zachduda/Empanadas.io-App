// Refreshes while showing, at the pace the site's cache rebuilds.

import { h, replace } from '../dom.js';
import { num, ago, GAMES, GAME_ORDER, openGames } from '../format.js';
import { load, staleBanner, errorState, skeleton } from '../data.js';
import { playerRow } from '../components.js';


export function mount(container, { app, params }) {
	const inner = h('div', { class: 'content-inner narrow' });
	replace(container, inner);
	const asked = params && params.game;
	// Today's Daily Tower (the site's tower_daily) is a choice under Tower.
	let daily = asked === 'tower_daily';
	let game = daily ? 'tower' : GAME_ORDER.includes(asked) ? asked : 'spin';
	let last = null;
	let timer = null;
	let gone = false;

	function boardKey() {
		return game === 'tower' && daily ? 'tower_daily' : game;
	}

	function subtitle(name, row) {
		if (row.private) return 'Private profile';
		if (name === 'spin') return 'Prestige ' + num(row.prestige) + ' · ' + num(row.ascends) + ' ascensions';
		if (name === 'tower_daily') return '';
		if (name === 'goop') return row.level ? 'Reached level ' + num(row.level) : '';
		return row.recent !== undefined ? 'Last round ' + num(row.recent) : '';
	}

	// Only sent to players let in while Goop's Galaxy is in early access.
	function games() {
		return openGames(last && last.data ? last.data : app.state.dashboard);
	}

	function draw() {
		const result = last;
		if (result && result.data && !games().includes(game)) game = 'spin';
		const segmented = h('div', { class: 'segmented', role: 'group', 'aria-label': 'Game' },
			games().map((name) => h('button', {
				type: 'button',
				'aria-pressed': String(name === game),
				onclick: () => { game = name; draw(); }
			}, GAMES[name].name)));
		const head = h('div', { class: 'page-head' },
			h('div', null, h('h1', null, 'Leaderboards'),
				h('div', { class: 'sub' }, result && result.data ? 'Updated ' + ago((result.data.generated || 0) * 1000) : ' ')),
			h('div', { class: 'actions' }, segmented));
		const scope = game !== 'tower' ? null : h('div', { class: 'board-scope' },
			h('div', { class: 'segmented', role: 'group', 'aria-label': 'Tower board' },
				[['All Time', false], ['Today', true]].map(([label, value]) => h('button', {
					type: 'button',
					'aria-pressed': String(daily === value),
					onclick: () => { daily = value; draw(); }
				}, label))),
			daily ? h('span', { class: 'muted small' }, 'Best runs on today\'s Daily Tower. A new one starts at midnight UTC.') : null);

		if (!result) {
			replace(inner, head, scope, skeleton(8, 40));
			return;
		}
		if (!result.data) {
			replace(inner, head, scope, errorState(result, refresh));
			return;
		}
		const key = boardKey();
		const rows = Array.isArray(result.data[key]) ? result.data[key] : [];
		const you = result.data.you;
		const unit = game === 'spin' ? 'spins' : game === 'tower' ? 'floors' : 'points';
		const place = rows.some((row) => row.id === you) ? 0 : Number(result.data.places && result.data.places[key]) || 0;
		replace(inner, staleBanner(result, refresh), head, scope,
			place > 0 ? h('button', { type: 'button', class: 'card clickable board-place', onclick: () => app.navigate({ screen: 'profile' }) },
				h('span', null, 'Your place'), h('b', { class: 'num' }, '#' + num(place))) : null,
			h('div', { class: 'card flush' }, rows.length ? h('div', { class: 'list' }, rows.map((row) => {
				const r = Number(row.rank) || 0;
				const rank = h('div', { class: 'rank' + (r >= 1 && r <= 3 ? ' medal r' + r : '') }, String(r));
				const el = playerRow(row, {
					subtitle: subtitle(key, row),
					me: row.id === you,
					trail: row.private ? null : h('div', { style: { textAlign: 'right' } },
						h('div', { class: 'score' }, num(row.score)), h('div', { class: 'muted small' }, unit)),
					onOpen: () => app.navigate({ screen: 'profile', id: row.id })
				});
				el.insertBefore(rank, el.firstChild);
				return el;
			})) : h('div', { class: 'list-empty' }, key === 'tower_daily' ? 'Nobody has climbed today\'s Daily Tower yet.' : 'Nobody on this board yet.')));
	}

	function schedule() {
		clearTimeout(timer);
		if (gone) return;
		const ttl = last && last.data && last.data.ttl ? Number(last.data.ttl) : 45;
		const age = last && last.data && last.data.age ? Number(last.data.age) : 0;
		const wait = Math.max(15, ttl - age + 2) * 1000;
		timer = setTimeout(() => refresh().finally(schedule), wait);
	}

	function render(result) {
		if (gone || !result || (!result.data && last && last.data)) return;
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
		destroy() { gone = true; clearTimeout(timer); }
	};
}
