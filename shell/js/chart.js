// The Spin Progress chart as SVG. history is the dashboard's spin_history: [{ date, spins }], spins being the lifetime total that day.

import { h, svg, patch, replace } from './dom.js';
import { num, short, parseDay, dayLabel } from './format.js';

// As the iOS app's (SpinHistory in DashboardData.swift).
const RANGES = [
	{ id: '1w', label: '1W', days: 7, during: 'This Week', none: 'this week' },
	{ id: '1m', label: '1M', days: 30, during: 'This Month', none: 'this month' },
	{ id: '3m', label: '3M', days: 91, during: 'Last 3 Months', none: 'in 3 months' },
	{ id: '1y', label: '1Y', days: 365, during: 'This Year', none: 'this year' },
	{ id: 'all', label: 'All', days: Infinity, during: 'All Time', none: 'yet' }
];

const dayNumber = (d) => Date.UTC(d.getFullYear(), d.getMonth(), d.getDate()) / 86400000;

export function points(history) {
	const all = (Array.isArray(history) ? history : [])
		.map((p) => ({ day: parseDay(p && p.date), total: Math.max(0, Number(p && p.spins) || 0) }))
		.filter((p) => p.day)
		.sort((a, b) => a.day - b.day);
	return all.map((p, i) => ({ day: p.day, n: dayNumber(p.day), total: p.total, gained: i ? Math.max(0, p.total - all[i - 1].total) : 0 }));
}

// Today counts as one of the days: 1W is today and the six before it.
const firstDay = (days, now) => (Number.isFinite(days) ? dayNumber(now) - days + 1 : -Infinity);

export function inRange(all, days, now = new Date()) {
	return all.filter((p) => p.n >= firstDay(days, now));
}

// The last total less the one standing when the range began: the last day before it, else its own first.
export function gained(all, days, now = new Date()) {
	if (!all.length) return 0;
	const from = firstDay(days, now);
	const base = all.filter((p) => p.n < from).pop() || all[0];
	return Math.max(0, all[all.length - 1].total - base.total);
}

function niceStep(value) {
	const exp = Math.pow(10, Math.floor(Math.log10(Math.max(1, value))));
	return ([1, 2, 5].find((step) => step * exp >= value) || 10) * exp;
}

const KEPT = 'spin-chart';

function keptView() {
	try {
		const v = JSON.parse(localStorage.getItem(KEPT)) || {};
		return { range: RANGES.some((r) => r.id === v.range) ? v.range : '1m', mode: v.mode === 'daily' ? 'daily' : 'total' };
	} catch (err) {
		return { range: '1m', mode: 'total' };
	}
}

export function spinChart() {
	let { range, mode } = keptView();
	let all = [];
	let given = '';
	const pick = () => {
		try { localStorage.setItem(KEPT, JSON.stringify({ range, mode })); } catch (err) { /* until the next draw */ }
		draw();
	};
	const readout = h('div', { class: 'chart-readout' });
	const modes = h('div', { class: 'segmented wide', role: 'group', 'aria-label': 'Show' });
	const ranges = h('div', { class: 'segmented wide', role: 'group', 'aria-label': 'Range' });
	const holder = h('div', { style: { position: 'relative' } });
	const root = h('div', { class: 'spin-chart' }, readout, modes, holder, ranges);

	const choices = (items, current, onPick) => items.map((item) =>
		h('button', { type: 'button', 'aria-pressed': String(item.id === current), onclick: () => onPick(item.id) }, item.label));

	const nothing = (title, text) => replace(holder, h('div', { class: 'empty-state chart-empty' }, title ? h('h2', null, title) : null, h('p', null, text)));

	function draw() {
		const { days, during, none } = RANGES.find((r) => r.id === range);
		const enough = all.length >= 2;
		modes.hidden = ranges.hidden = !enough;
		if (!enough) {
			replace(readout);
			nothing('Not Enough Progress Yet', "Keep playing the Spin Game, and over time this shows the spins you've earned. It can take a couple of days to appear.");
			return;
		}
		patch(modes, choices([{ id: 'total', label: 'Total' }, { id: 'daily', label: 'Per Day' }], mode, (id) => { mode = id; pick(); }));
		patch(ranges, choices(RANGES, range, (id) => { range = id; pick(); }));

		const say = (value, side, sideLabel) => replace(readout,
			h('div', null, h('div', { class: 'big' }, value), h('div', { class: 'muted small' }, 'Lifetime Spins')),
			h('div', { class: 'side' }, h('div', { class: 'gain' + (side ? '' : ' none') }, '+' + num(side)), h('div', { class: 'muted small' }, sideLabel)));
		const latest = () => say(num(all[all.length - 1].total), gained(all, days), during);
		latest();

		const data = inRange(all, days);
		if (!data.length) {
			nothing(null, 'No spins saved ' + none + '. Try a longer range.');
			return;
		}

		const width = Math.max(240, holder.clientWidth || 640);
		const height = 220;
		const pad = { l: 4, r: 48, t: 10, b: 26 };
		const bottom = height - pad.b;
		const daily = mode === 'daily';
		const valueOf = (p) => (daily ? p.gained : p.total);
		const first = data[0].n;
		const span = data[data.length - 1].n - first;
		const bar = daily ? Math.max(1.5, Math.min(18, (width - pad.l - pad.r) / (span + 1) - 2)) : 0;
		const left = pad.l + bar / 2;
		const plot = width - pad.r - bar / 2 - left;
		const at = (n) => (span ? left + ((n - first) / span) * plot : left + plot / 2);

		const high = Math.max(...data.map(valueOf));
		const low = daily ? 0 : Math.min(...data.map(valueOf));
		const step = niceStep((high - low) / 3);
		const floor = Math.floor(low / step) * step;
		const max = Math.max(floor + step, Math.ceil(high / step) * step);
		const y = (v) => pad.t + (1 - (v - floor) / (max - floor)) * (bottom - pad.t);

		const grid = [];
		for (let v = floor; v <= max; v += step) {
			grid.push(svg('line', { class: 'grid-line', x1: pad.l, x2: width - pad.r, y1: y(v), y2: y(v) }));
			grid.push(svg('text', { class: 'axis', x: width - pad.r + 8, y: y(v) + 4 }, short(Math.round(v))));
		}
		const every = Math.max(1, Math.ceil((span + 1) / Math.max(2, Math.min(7, Math.floor(plot / 95)))));
		const format = span > 200 ? { month: 'short', year: 'numeric' } : { month: 'short', day: 'numeric' };
		const start = data[0].day;
		const dates = [];
		for (let n = 0; n <= span; n += every) {
			const px = at(first + n);
			dates.push(svg('line', { class: 'grid-line dashed', x1: px, x2: px, y1: pad.t, y2: bottom }));
			dates.push(svg('text', { class: 'axis', x: px, y: height - 6, 'text-anchor': n === 0 && span ? 'start' : 'middle' },
				dayLabel(new Date(start.getFullYear(), start.getMonth(), start.getDate() + n), format)));
		}

		let marks;
		if (daily) {
			marks = data.map((p) => svg('rect', { class: 'bar', x: at(p.n) - bar / 2, y: y(p.gained), width: bar, height: Math.max(0, bottom - y(p.gained)), rx: Math.min(3, bar / 2) }));
		} else if (span) {
			const line = data.map((p, i) => (i ? 'L' : 'M') + at(p.n).toFixed(1) + ' ' + y(p.total).toFixed(1)).join(' ');
			marks = [svg('path', { class: 'area', d: line + ' L' + at(first + span).toFixed(1) + ' ' + bottom + ' L' + at(first).toFixed(1) + ' ' + bottom + ' Z' }),
				svg('path', { class: 'line', d: line })];
		} else {
			marks = [svg('circle', { class: 'dot', cx: at(first), cy: y(data[0].total), r: 4 })];
		}

		const cursor = svg('line', { class: 'cursor', y1: pad.t, y2: bottom, visibility: 'hidden' });
		const dot = svg('circle', { class: 'dot', r: 4, visibility: 'hidden' });
		const chart = svg('svg', { class: 'chart', viewBox: '0 0 ' + width + ' ' + height, width, height,
			role: 'slider', tabindex: 0, 'aria-valuemin': 1, 'aria-valuemax': data.length,
			'aria-label': (daily ? 'Spins earned each day' : 'Lifetime spins over time') + ', ' + during.toLowerCase() + ': ' + num(gained(all, days)) + ' new spins. Day' },
			svg('defs', null, svg('linearGradient', { id: 'chartFill', x1: 0, x2: 0, y1: 0, y2: 1 },
				svg('stop', { offset: '0%', 'stop-color': 'var(--chart)', 'stop-opacity': '0.35' }),
				svg('stop', { offset: '100%', 'stop-color': 'var(--chart)', 'stop-opacity': '0.02' }))),
			grid, dates, marks, cursor, dot);

		const dayOf = (p) => dayLabel(p.day, { weekday: 'short', month: 'short', day: 'numeric', year: 'numeric' });
		let on = data.length - 1;
		const name = () => {
			chart.setAttribute('aria-valuenow', on + 1);
			chart.setAttribute('aria-valuetext', dayOf(data[on]) + ': ' + num(data[on].total) + ' lifetime spins, ' + num(data[on].gained) + ' that day');
		};
		const mark = (p) => {
			cursor.setAttribute('x1', at(p.n));
			cursor.setAttribute('x2', at(p.n));
			cursor.setAttribute('visibility', 'visible');
			dot.setAttribute('cx', at(p.n));
			dot.setAttribute('cy', y(valueOf(p)));
			dot.setAttribute('visibility', 'visible');
			say(num(p.total), p.gained, dayOf(p));
		};
		const unmark = () => {
			cursor.setAttribute('visibility', 'hidden');
			dot.setAttribute('visibility', 'hidden');
			latest();
		};
		chart.addEventListener('pointermove', (e) => {
			const box = chart.getBoundingClientRect();
			const px = ((e.clientX - box.left) / box.width) * width;
			mark(data.reduce((best, one) => (Math.abs(at(one.n) - px) < Math.abs(at(best.n) - px) ? one : best)));
		});
		chart.addEventListener('pointerleave', unmark);
		chart.addEventListener('blur', unmark);
		chart.addEventListener('keydown', (e) => {
			const to = { ArrowLeft: on - 1, ArrowDown: on - 1, ArrowRight: on + 1, ArrowUp: on + 1, PageDown: on - 7, PageUp: on + 7, Home: 0, End: data.length - 1 }[e.key];
			if (to === undefined || e.altKey || e.ctrlKey || e.metaKey) return;
			e.preventDefault();
			on = Math.max(0, Math.min(data.length - 1, to));
			name();
			mark(data[on]);
		});
		name();
		const held = holder.contains(document.activeElement);
		replace(holder, chart);
		if (held) chart.focus({ preventScroll: true });
	}

	let lastWidth = 0;
	const observer = new ResizeObserver(() => {
		const w = holder.clientWidth;
		if (Math.abs(w - lastWidth) > 8) {
			lastWidth = w;
			draw();
		}
	});
	observer.observe(holder);

	return {
		el: root,
		update(history) {
			const next = JSON.stringify(history || []);
			if (next === given) return;
			given = next;
			all = points(history);
			draw();
		},
		destroy() { observer.disconnect(); }
	};
}
