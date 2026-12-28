// Save Points: restoring asks first; the site keeps what it replaces as a new save point, so a restore can be undone from the same list. Through /v2/gamehistory.php. Laid out as the iOS app's Manage Game Data (SavePointsView.swift).

import { h, replace, button, busy, icon } from '../dom.js';
import { num, ago, goopOpen } from '../format.js';
import { gameGlyph, cardTitle } from '../components.js';
import { act, get, errorState, skeleton } from '../data.js';

const FIELDS = [
	{ key: 'prestige', label: 'Prestige', icon: 'crownFill', tint: 't-friends' },
	{ key: 'ascensions', label: 'Ascensions', icon: 'sparkFill', tint: 't-ascensions' },
	{ key: 'manual_spins', label: 'Manual Spins', game: 'spin', tint: 't-spin', spin: true },
	{ key: 'peppers', label: 'Peppers', icon: 'pepper', tint: 't-peppers' },
	{ key: 'flappy_best', label: 'Flappy Best', game: 'flappy', tint: 't-flappy' },
	{ key: 'tower_best', label: 'Tower Best', game: 'tower', tint: 't-tower' },
	{ key: 'goop_best', label: "Goop's Galaxy Best", game: 'goop', tint: 't-goop' }
];
let shown = FIELDS;
const SPIN_KEYS = ['prestige', 'ascensions', 'manual_spins'];

const compact = new Intl.NumberFormat(undefined, { notation: 'compact', maximumFractionDigits: 1 });
const nyParts = new Intl.DateTimeFormat('en-US', { timeZone: 'America/New_York', hourCycle: 'h23', year: 'numeric', month: 'numeric', day: 'numeric', hour: 'numeric', minute: 'numeric', second: 'numeric' });

// The site writes "Y-m-d H:i:s" in New York's time.
export function siteDate(text) {
	const m = /^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2}):(\d{2})$/.exec(String(text || ''));
	if (!m) return null;
	const wall = Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +m[6]);
	const p = Object.fromEntries(nyParts.formatToParts(new Date(wall)).map((x) => [x.type, Number(x.value)]));
	const offset = Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second) - wall;
	return new Date(wall - offset);
}

const value = (n) => (n === null || n === undefined ? '—' : num(n));
// Points from before Goop's Galaxy leave it as it is.
const changes = (point, key) => (key === 'goop_best' ? point.full && point[key] != null : point.full || SPIN_KEYS.includes(key));

function when(point) {
	const at = siteDate(point.date);
	const thisYear = at && at.getFullYear() === new Date().getFullYear();
	return {
		at,
		title: !at ? (point.label || point.date) : thisYear
			? at.toLocaleString(undefined, { weekday: 'long', hour: 'numeric', minute: '2-digit' })
			: at.toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }),
		date: at ? at.toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : (point.label || point.date),
		ago: at ? ago(at.getTime()) : (point.ago || '')
	};
}

function glyph(f, kept) {
	return h('span', { class: 'sp-glyph ' + (kept ? 'kept' : f.tint), 'aria-hidden': 'true' }, f.game ? gameGlyph(f.game) : icon(f.icon));
}

function delta(diff) {
	const up = diff > 0;
	return h('span', { class: 'sp-delta ' + (up ? 'up' : 'down'), title: num(Math.abs(diff)) + (up ? ' higher' : ' lower') + ' than now' },
		up ? '↑' : '↓', compact.format(Math.abs(diff)));
}

function stats(source, { now, point } = {}) {
	return h('div', { class: 'sp-stats' + (point ? '' : ' tiled') }, shown.map((f) => {
		const kept = point ? !changes(point, f.key) : false;
		const diff = now && !kept ? Number(source[f.key] || 0) - Number(now[f.key] || 0) : 0;
		return h('div', { class: 'sp-stat' + (point ? '' : ' ' + f.tint) + (kept ? ' kept' : ''), title: kept ? 'Not in this save point, so restoring it leaves this as it is' : null },
			h('div', { class: 'k' }, glyph(f, kept), f.label),
			h('div', { class: 'v' }, value(source[f.key])),
			kept ? h('div', { class: 'sp-unchanged' }, 'Unchanged') : diff ? delta(diff) : null);
	}));
}

function calendar(at, faded) {
	return h('div', { class: 'sp-cal' + (faded ? ' faded' : ''), 'aria-hidden': 'true' },
		h('div', { class: 'm' }, at ? at.toLocaleString(undefined, { month: 'short' }).toUpperCase() : '—'),
		h('div', { class: 'd' }, at ? String(at.getDate()) : '?'));
}

function tag(text, iconName, kind) {
	return h('span', { class: 'sp-tag ' + kind }, icon(iconName), text);
}

function sectionTitle(text, iconName) {
	return h('h2', { class: 'sp-section' }, icon(iconName), text);
}

function notice(iconName, kind, title, text, action) {
	return h('div', { class: 'card sp-notice' },
		h('span', { class: 'sp-notice-ico ' + kind, 'aria-hidden': 'true' }, icon(iconName)),
		h('div', null, title ? h('div', { class: 'title' }, title) : null, h('div', { class: 'text' }, text), action || null));
}

export function mount(container, { app }) {
	shown = FIELDS.filter((f) => f.game !== 'goop' || goopOpen(app.state.dashboard));
	const inner = h('div', { class: 'content-inner narrow' });
	replace(container, inner);

	let current = null;
	let before = null;
	let points = [];
	let list = null;
	let more = null;
	let note = null;
	let currentCard = null;

	function compareRows(point) {
		return h('div', { class: 'sp-compare' },
			h('div', { class: 'sp-compare-head' }, h('span', null, ''), h('span', null, 'Now → Save Point')),
			shown.map((f) => {
				const moves = changes(point, f.key);
				const diff = Number(point[f.key] || 0) - Number(current[f.key] || 0);
				return h('div', { class: 'sp-compare-row' },
					h('span', { class: 'k' }, glyph(f, !moves), f.label),
					moves
						? h('span', { class: 'v' }, h('span', { class: 'was' }, value(current[f.key])), h('span', { class: 'to', 'aria-label': 'becomes' }, '→'),
							h('b', null, value(point[f.key])), diff ? h('span', { class: 'sp-trend ' + (diff > 0 ? 'up' : 'down') }, diff > 0 ? '▲' : '▼') : null)
						: h('span', { class: 'v kept' }, value(current[f.key]) + ' · No change'));
			}));
	}

	let restoring = false;

	async function restore(point) {
		if (restoring) return;
		const sure = await app.confirm({
			title: 'Overwrite Save?',
			message: 'Your saves will be overwritten with the save point from ' + when(point).date + '.',
			body: h('div', null,
				compareRows(point),
				h('p', { class: 'sp-fine' }, point.full
					? 'Your ' + (goopOpen(app.state.dashboard) && changes(point, 'goop_best') ? "Spin, Flappy, Tower and Goop's Galaxy" : 'Spin, Flappy and Tower') + ' saves and your pepper balance all go back to this point.'
					: 'This save point is from before the other games and peppers were kept with it, so only the Spin Game changes.'),
				h('p', { class: 'sp-fine' }, (app.state.game ? 'Your open game closes first. ' : '') + 'Your current progress is kept as a new save point first, so you can undo this.')),
			confirm: 'Overwrite My Saves',
			danger: true
		});
		if (!sure) return;
		restoring = true;
		list.inert = true;
		app.toast('Restoring your saves…', 'info');
		const result = await act('restoreSavePoint', { id: point.id });
		restoring = false;
		if (!result.ok) {
			list.inert = false;
			app.toast(result.error.message, 'error');
			return;
		}
		app.toast('Restored. Your games pick it up the next time they open.', 'success');
		start();
	}

	function row(point) {
		const w = when(point);
		const tags = [
			!point.full ? tag('Spin Only', 'refresh', 'spin') : null,
			!point.restorable ? tag('Before an Anti-Cheat Reset', 'shield', 'danger') : null
		].filter(Boolean);
		const head = h('div', { class: 'sp-point-head' },
			calendar(w.at, !point.restorable),
			h('div', { class: 'main' },
				h('div', { class: 'title' }, w.title),
				w.ago ? h('div', { class: 'ago' }, w.ago.charAt(0).toUpperCase() + w.ago.slice(1)) : null),
			point.restorable
				? h('span', { class: 'sp-restore' }, icon('history'), 'Restore')
				: h('span', { class: 'sp-lock', title: "Can't be restored" }, icon('lock')));
		const body = [head, tags.length ? h('div', { class: 'sp-tags' }, tags) : null, h('div', { class: 'sp-divider' }), stats(point, { now: current, point })];
		if (!point.restorable) return h('div', { class: 'card sp-point' }, body);
		return h('button', { type: 'button', class: 'card sp-point clickable', onclick: () => restore(point) }, h('span', { class: 'sr-only' }, 'Restore the save point from '), body);
	}

	function draw() {
		replace(currentCard,
			cardTitle('gamesFill', 't-spin', 'Your Current Save'),
			stats(current));
		replace(list, points.length
			? points.map(row)
			: notice('clock', 't-idle', 'No Save Points Yet', "They're recorded as you play the Spin Game, about once a day. Check back after your next session."));
		note.hidden = !points.some((p) => !p.full);
	}

	let run = 0;

	async function page(first) {
		const mine = first ? ++run : run;
		const result = await get('savePoints', first ? {} : { before });
		if (mine !== run) return;
		if (!result.ok) {
			if (first) replace(inner, header(), errorState(result, start));
			else app.toast(result.error.message, 'error');
			return;
		}
		const d = result.data;
		current = d.current || current || {};
		before = d.before;
		const listed = new Set(points.map((p) => p.id));
		points = (first ? [] : points).concat((d.points || []).filter((p) => first || !listed.has(p.id)));
		if (first) {
			currentCard = h('div', { class: 'card sp-current' });
			list = h('div', { class: 'sp-list' });
			more = h('div', { class: 'sp-more' });
			note = h('p', { class: 'sp-note', hidden: true }, icon('info'), 'Spin Only save points are older. Restoring one puts back the Spin Game and leaves the other games and your peppers as they are.');
			replace(inner, header(), currentCard, sectionTitle('Save Points', 'history'), list, more, note);
		}
		draw();
		replace(more, d.more ? button('Show Older', (e) => busy(e.currentTarget, () => page(false)), { kind: 'small pill' }) : null);
	}

	function header() {
		return h('div', { class: 'sp-banner wave-banner' },
			h('span', { class: 'sp-banner-ico', 'aria-hidden': 'true' }, icon('history')),
			h('div', null,
				h('h1', null, 'Your Progress, Backed Up'),
				h('p', null, 'Every so often we back up your progress, in case something happens. Pick a save point to put your games back the way they were then.')));
	}

	function start() {
		points = [];
		replace(inner, header(), h('div', { class: 'card' }, skeleton(4, 40)));
		return page(true);
	}

	start();
	return { title: 'Manage Game Data', refresh: start };
}
