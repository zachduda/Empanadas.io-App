
import { h, svg, avatar, picture, icon } from './dom.js';
import { num, short } from './format.js';

// Solid white symbols on a 24-unit grid over each game's colour (app.css .game-art), as the iOS app shows games.
const SOLID = { stroke: 'currentColor', 'stroke-linejoin': 'round' };

// One of Spin's two arrows; the other is this turned half way round.
function loopArrow(turn) {
	const at = turn ? { transform: 'rotate(' + turn + ' 12 12)' } : {};
	return [
		['path', Object.assign({ d: 'M5.11 8.79A7.6 7.6 0 0 1 15.8 5.42', fill: 'none', stroke: 'currentColor', 'stroke-width': 2.6, 'stroke-linecap': 'round' }, at)],
		['path', Object.assign({ d: 'M17.45 2.56 19.61 7.62 14.15 8.28z', 'stroke-width': 1.2 }, SOLID, at)]
	];
}

const GLYPHS = {
	spin: [...loopArrow(0), ...loopArrow(180)],
	flappy: [
		['path', { 'fill-rule': 'evenodd', d: 'M11.6 6.2a7 7 0 1 0 0 14 7 7 0 0 0 0-14zM14.9 9.7a1.3 1.3 0 1 1 0 2.6 1.3 1.3 0 0 1 0-2.6zM7.3 14.4C8.5 11.8 11.6 11.3 13.6 13.3 11.4 12.9 9 13.3 7.3 14.4z' }],
		['path', Object.assign({ d: 'M8 10.2 3.2 8 5.4 14.4z', 'stroke-width': 1.4 }, SOLID)],
		['path', Object.assign({ d: 'M17.4 10.3 22 12.4 17.6 14.6z', 'stroke-width': 1.4 }, SOLID)]
	],
	tower: [
		['path', Object.assign({ d: 'M12 3 20.6 7.3 12 11.6 3.4 7.3z', 'stroke-width': 1.4 }, SOLID)],
		['path', Object.assign({ d: 'M3.4 11 12 15.3 20.6 11v1.9L12 17.2 3.4 12.9z', 'stroke-width': 1.4 }, SOLID)],
		['path', Object.assign({ d: 'M3.4 16.2 12 20.5 20.6 16.2v1.9L12 22.4 3.4 18.1z', 'stroke-width': 1.4 }, SOLID)]
	],
	goop: [
		['path', Object.assign({ 'fill-rule': 'evenodd', 'stroke-width': 1.4, d: 'M4 3.4 9 6.5a11.5 11.5 0 0 1 6 0l5-3.1v9.4c0 4.3-3.6 7.8-8 7.8s-8-3.5-8-7.8zM8.7 10.6a1.6 2 0 1 0 0 4 1.6 2 0 0 0 0-4zM15.3 10.6a1.6 2 0 1 0 0 4 1.6 2 0 0 0 0-4zM10.9 16h2.2L12 17.3z' }, SOLID)]
	]
};

const BOXES = { flappy: '1.4 2.2 22 22' };

export function gameGlyph(name) {
	return svg('svg', { viewBox: BOXES[name] || '0 0 24 24', class: 'game-glyph', 'aria-hidden': 'true', focusable: 'false' },
		(GLYPHS[name] || []).map(([tag, attrs]) => svg(tag, attrs)));
}

export function gameArt(name) {
	return h('div', { class: 'game-art ' + name }, gameGlyph(name));
}

// A white symbol on its colour (app.css .t-*); a game's name draws its glyph.
export function symbolTile(name, tint, size = '') {
	return h('span', { class: 'symbol-tile ' + tint + (size ? ' ' + size : ''), 'aria-hidden': 'true' }, GLYPHS[name] ? gameGlyph(name) : icon(name));
}

export function cardTitle(symbol, tint, title, aside) {
	return h('div', { class: 'card-title' }, symbolTile(symbol, tint), title, aside ? h('span', { class: 'aside' }, aside) : null);
}

// [{ label, xp, percent }], as the profile gives it.
export function xpBreakdown(parts) {
	return h('div', { class: 'breakdown' }, parts.map((part) =>
		h('div', { class: 'item' },
			h('span', null, part.label),
			h('span', { class: 'muted num' }, num(part.xp) + ' XP'),
			h('div', { class: 'meter' }, h('span', { style: { width: Math.min(100, Number(part.percent) || 0) + '%' } })))));
}

export function presenceOf(state) {
	const s = String(state || '').toLowerCase();
	if (s === 'online') return 'online';
	if (s === 'away' || s === 'recent' || s === 'idle') return 'away';
	return 'offline';
}

export function numberTile(label, value, symbol, tint) {
	return h('div', { class: 'tile', title: num(value) },
		symbolTile(symbol, tint, 'large'),
		h('div', { class: 'main' },
			h('div', { class: 'value num' }, short(value)),
			h('div', { class: 'label' }, label)));
}

// A row with buttons of its own can't be one: its name is the button then, stretched over the row (app.css .row-open).
export function playerRow(player, { subtitle, trail, onOpen, lead = null, me = false } = {}) {
	const held = trail ? h('div', { class: 'trail' }, trail) : null;
	const split = !!onOpen && !!held && !!held.querySelector('button');
	const end = held || (onOpen ? h('div', { class: 'trail' }) : null);
	if (onOpen && !split) end.appendChild(icon('chevron', 'row-chevron'));
	const row = h(onOpen && !split ? 'button' : 'div', {
		type: onOpen && !split ? 'button' : null,
		class: 'list-row' + (me ? ' me' : '') + (onOpen ? ' clickable' : ''),
		'data-key': player.id
	},
	lead,
	avatar(player.pfp, null, player.state ? presenceOf(player.state) : null),
	h(split ? 'button' : 'div', { type: split ? 'button' : null, class: 'main' + (split ? ' row-open' : '') },
		h('div', { class: 'title' }, player.username || 'Player'),
		subtitle ? h('div', { class: 'subtitle' }, subtitle) : null),
	end);
	if (onOpen) (split ? row.querySelector('.row-open') : row).addEventListener('click', onOpen);
	return row;
}

export function badges(profile) {
	return [
		profile.admin ? h('span', { class: 'badge accent', title: 'Empanadas.io staff' }, icon('shield'), 'Staff') : null,
		profile.supporter ? h('span', { class: 'badge gold', title: 'Supports Empanadas.io' }, icon('starFill'), 'Supporter') : null,
		profile.vip ? h('span', { class: 'badge gold' }, 'VIP') : null
	];
}

export { picture };

// Shared by settings.js and appsettings.js. Several of its buttons say "Manage" or "Open", so each is named after its row too.
export function setting(title, desc, control, leadIcon) {
	const about = desc ? 'about-' + title.toLowerCase().replace(/[^a-z0-9]+/g, '-') : null;
	for (const el of [control].flat()) {
		if (!el) continue;
		if (el.localName === 'button' && !el.hasAttribute('aria-label')) el.setAttribute('aria-label', el.textContent + ', ' + title);
		if (about && el.localName !== 'span') el.setAttribute('aria-describedby', about);
	}
	return h('div', { class: 'setting' },
		leadIcon ? icon(leadIcon, 'lead') : null,
		h('div', { class: 'main' }, h('div', { class: 'title' }, title), desc ? h('div', { class: 'desc', id: about }, desc) : null),
		control ? h('div', { class: 'control' }, control) : null);
}

export function settingsGroup(title, rows, foot = null) {
	return h('section', { class: 'settings-group' }, title ? h('h2', null, title) : null, h('div', { class: 'card' }, rows), foot ? h('p', { class: 'foot' }, foot) : null);
}

// onChange(on) resolves false to put the switch back. Not disabled meanwhile, which would take the focus off it. data-on is for patch(), which can't see checked.
export function settingSwitch(checked, onChange, { disabled = false, label } = {}) {
	const input = h('input', { type: 'checkbox', class: 'switch', role: 'switch', 'aria-label': label, 'data-on': String(!!checked), disabled });
	let saving = false;
	const set = (on) => {
		input.checked = on;
		input.dataset.on = String(on);
	};
	set(!!checked);
	input.addEventListener('click', (e) => { if (saving) e.preventDefault(); });
	input.addEventListener('change', async () => {
		const want = input.checked;
		set(want);
		saving = true;
		const ok = await Promise.resolve(onChange(want)).catch(() => false);
		saving = false;
		if (ok === false) set(!want);
	});
	return input;
}
