// The Spin Progress chart as SVG. history is the dashboard's spin_history: [{ date, spins }], spins being the lifetime total that day.

import { h, svg, replace } from './dom.js';
import { num, short, parseDay, dayLabel } from './format.js';

const RANGES = [
	{ id: '1w', label: '1W', days: 7, during: 'This Week' },
	{ id: '1m', label: '1M', days: 30, during: 'This Month' },
	{ id: '3m', label: '3M', days: 90, during: 'Last 3 Months' },
	{ id: '1y', label: '1Y', days: 365, during: 'This Year' },
	{ id: 'all', label: 'All', days: Infinity, during: 'All Time' }
];

export function points(history, rangeDays, mode) {
	const all = (Array.isArray(history) ? history : [])
		.map((p) => ({ day: parseDay(p.date), total: Math.max(0, Number(p.spins) || 0) }))
		.filter((p) => p.day)
		.sort((a, b) => a.day - b.day);
	if (!all.length) return [];
	const last = all[all.length - 1].day;
	const from = Number.isFinite(rangeDays) ? new Date(last.getFullYear(), last.getMonth(), last.getDate() - rangeDays + 1) : null;
	const out = [];
	for (let i = 0; i < all.length; i++) {
		const p = all[i];
		const daily = i === 0 ? 0 : Math.max(0, p.total - all[i - 1].total);
		if (from && p.day < from) continue;
		out.push({ day: p.day, value: mode === 'daily' ? daily : p.total, total: p.total, daily });
	}
	return out;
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

export function spinChart(history) {
	let { range, mode } = keptView();
	const pick = () => {
		try { localStorage.setItem(KEPT, JSON.stringify({ range, mode })); } catch (err) { /* until the next draw */ }
		draw();
	};
	const readout = h('div', { class: 'chart-readout' });
	const modes = h('div');
	const ranges = h('div');
	const holder = h('div', { style: { position: 'relative' } });

	const segmented = (items, current, onPick) => h('div', { class: 'segmented wide', role: 'group' },
		items.map((item) => {
			const b = h('button', { type: 'button', 'aria-pressed': String(item.id === current) }, item.label);
			b.addEventListener('click', () => onPick(item.id));
			return b;
		}));

	const root = h('div', { class: 'spin-chart' }, readout, modes, holder, ranges);

	function drawHead() {
		replace(modes, segmented([{ id: 'total', label: 'Total' }, { id: 'daily', label: 'Per Day' }], mode, (id) => { mode = id; pick(); }));
		replace(ranges, segmented(RANGES, range, (id) => { range = id; pick(); }));
	}

	function draw() {
		drawHead();
		const days = RANGES.find((r) => r.id === range).days;
		const data = points(history, days, mode);
		const width = Math.max(240, holder.clientWidth || 640);
		const height = 220;
		const pad = { l: 4, r: 48, t: 10, b: 26 };
		if (data.length < 2) {
			replace(holder, h('div', { class: 'empty-state', style: { padding: '50px 0' } }, 'Play some Spin and your progress shows up here.'));
			readout.textContent = '';
			return;
		}
		const high = Math.max(...data.map((p) => p.value));
		const low = mode === 'total' ? Math.min(...data.map((p) => p.value)) : 0;
		const step = niceStep((high - low) / 3);
		const floor = Math.floor(low / step) * step;
		const max = Math.max(floor + step, Math.ceil(high / step) * step);
		const x = (i) => pad.l + (i / (data.length - 1)) * (width - pad.l - pad.r);
		const y = (v) => pad.t + (1 - (v - floor) / Math.max(1, max - floor)) * (height - pad.t - pad.b);

		const grid = [];
		for (let v = floor; v <= max; v += step) {
			grid.push(svg('line', { class: 'grid-line', x1: pad.l, x2: width - pad.r, y1: y(v), y2: y(v) }));
			grid.push(svg('text', { class: 'axis', x: width - pad.r + 8, y: y(v) + 4 }, short(Math.round(v))));
		}
		const labelEvery = Math.max(1, Math.ceil(data.length / Math.max(3, Math.min(8, Math.floor(width / 95)))));
		const labelled = data.map((p, i) => i).filter((i) => i % labelEvery === 0 && (i === 0 || data.length - 1 - i >= labelEvery / 2));
		const xLabels = labelled.map((i) => [
			svg('line', { class: 'grid-line dashed', x1: x(i), x2: x(i), y1: pad.t, y2: height - pad.b }),
			svg('text', { class: 'axis', x: x(i), y: height - 6, 'text-anchor': i === 0 ? 'start' : 'middle' }, dayLabel(data[i].day))
		]).flat();

		let marks;
		if (mode === 'daily') {
			const bw = Math.max(1.5, Math.min(18, (width - pad.l - pad.r) / data.length - 2));
			marks = data.map((p, i) => svg('rect', { class: 'bar', x: x(i) - bw / 2, y: y(p.value), width: bw, height: Math.max(0, y(floor) - y(p.value)), rx: Math.min(3, bw / 2) }));
		} else {
			const line = data.map((p, i) => (i ? 'L' : 'M') + x(i).toFixed(1) + ' ' + y(p.value).toFixed(1)).join(' ');
			const area = line + ' L' + x(data.length - 1).toFixed(1) + ' ' + y(floor) + ' L' + x(0).toFixed(1) + ' ' + y(floor) + ' Z';
			marks = [svg('path', { class: 'area', d: area }), svg('path', { class: 'line', d: line })];
		}

		const cursor = svg('line', { class: 'cursor', y1: pad.t, y2: height - pad.b, visibility: 'hidden' });
		const dot = svg('circle', { class: 'dot', r: 4, visibility: 'hidden' });
		const chart = svg('svg', { class: 'chart', viewBox: '0 0 ' + width + ' ' + height, width, height, role: 'img', 'aria-label': 'Spin progress chart' },
			svg('defs', null, svg('linearGradient', { id: 'chartFill', x1: 0, x2: 0, y1: 0, y2: 1 },
				svg('stop', { offset: '0%', 'stop-color': 'var(--chart)', 'stop-opacity': '0.35' }),
				svg('stop', { offset: '100%', 'stop-color': 'var(--chart)', 'stop-opacity': '0.02' }))),
			grid, xLabels, marks, cursor, dot);

		const say = (value, label, side, sideLabel) => replace(readout,
			h('div', null, h('div', { class: 'big' }, value), h('div', { class: 'muted small' }, label)),
			h('div', { class: 'side' }, h('div', { class: 'gain' + (side ? '' : ' none') }, '+' + num(side)), h('div', { class: 'muted small' }, sideLabel)));
		const describe = (p) => say(num(p.total), 'Lifetime spins', p.daily, dayLabel(p.day, { weekday: 'short', month: 'short', day: 'numeric', year: 'numeric' }));
		const latest = () => say(num(data[data.length - 1].total), 'Lifetime spins',
			Math.max(0, data[data.length - 1].total - data[0].total), RANGES.find((r) => r.id === range).during);
		chart.addEventListener('mousemove', (e) => {
			const box = chart.getBoundingClientRect();
			const px = ((e.clientX - box.left) / box.width) * width;
			const i = Math.max(0, Math.min(data.length - 1, Math.round(((px - pad.l) / (width - pad.l - pad.r)) * (data.length - 1))));
			cursor.setAttribute('x1', x(i));
			cursor.setAttribute('x2', x(i));
			cursor.setAttribute('visibility', 'visible');
			dot.setAttribute('cx', x(i));
			dot.setAttribute('cy', y(data[i].value));
			dot.setAttribute('visibility', 'visible');
			describe(data[i]);
		});
		chart.addEventListener('mouseleave', () => {
			cursor.setAttribute('visibility', 'hidden');
			dot.setAttribute('visibility', 'hidden');
			latest();
		});
		replace(holder, chart);
		latest();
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
	drawHead();

	return {
		el: root,
		update(next) {
			history = next;
			draw();
		},
		destroy() { observer.disconnect(); }
	};
}
