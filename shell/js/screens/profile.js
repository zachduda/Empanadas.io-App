// A player's profile from /v2/app/profile.php: own (My Profile) without an id, anyone's with one, under the site's rules (a friends-only profile shows a stranger only name and picture).

import { h, replace, keepFocus, button, busy, icon, avatar } from '../dom.js';
import { num, plural, dayLabel, pumpkinSeason } from '../format.js';
import { act, load, staleBanner, errorState, skeleton } from '../data.js';
import { badges, cardTitle, presenceOf, playerRow, xpBreakdown } from '../components.js';
import { relationButtons, canChallenge, challenge } from '../friendship.js';

// Kept for the session; asked again only if over a minute old.
const recent = new Map();

const BIO_MAX = 200;

export function mount(container, { app, params }) {
	const id = params && params.id ? String(params.id).toLowerCase() : null;
	const inner = h('div', { class: 'content-inner' });
	replace(container, inner);
	let last = null;
	let editor = null;
	const editButton = button('Edit Status', edit, { kind: 'small', icon: 'pencil' });
	let gone = false;

	function stat(k, v) {
		return h('div', { class: 'stat' }, h('div', { class: 'k' }, k), h('div', { class: 'v', title: num(v) }, num(v)));
	}

	// Made once per edit, so an answer landing meanwhile leaves the text and the caret alone.
	function bioEditor(text) {
		const field = h('input', { class: 'field', type: 'text', value: text, placeholder: 'Say something about yourself', 'aria-label': 'Your status', spellcheck: 'true' });
		const stop = () => {
			editor = null;
			draw();
			editButton.focus({ preventScroll: true });
		};
		const save = button('Save', () => busy(save, async () => {
			const result = await act('updateBio', { text: field.value });
			if (!result.ok) {
				app.toast(result.error.message, 'error');
				return;
			}
			if (last.data && last.data.profile) last.data.profile.bio = field.value.trim();
			app.toast('Status updated.', 'success');
			stop();
			refresh();
		}), { kind: 'primary small' });
		// Counted as the site does: an emoji is one character, where maxlength makes it two.
		field.addEventListener('input', (e) => {
			const all = [...field.value];
			if (!e.isComposing && all.length > BIO_MAX) field.value = all.slice(0, BIO_MAX).join('');
		});
		field.addEventListener('keydown', (e) => {
			if (e.key === 'Enter' && !e.isComposing) save.click();
			if (e.key === 'Escape') { e.stopPropagation(); stop(); }
		});
		return { field, el: h('div', { class: 'row-flex', style: { marginTop: '8px' } }, field, save, button('Cancel', stop, { kind: 'small' })) };
	}

	function edit() {
		editor = bioEditor((last.data.profile && last.data.profile.bio) || '');
		draw();
		editor.field.focus();
	}

	function draw() {
		const field = editor && document.activeElement === editor.field ? editor.field : null;
		const caret = field && [field.selectionStart, field.selectionEnd];
		keepFocus(inner, drawAll);
		if (field) field.setSelectionRange(...caret);
	}

	function drawAll() {
		const result = last;
		if (!result) {
			replace(inner, skeleton(4, 24));
			return;
		}
		if (!result.data) {
			replace(inner, errorState(result, refresh));
			return;
		}
		const d = result.data;
		const p = d.profile || {};
		const rel = d.relationship || { state: p.is_self ? 'self' : 'none' };
		const self = rel.state === 'self' || p.is_self;
		const xp = d.xp;
		const stats = d.stats;
		const friends = d.friends;
		app.setTitle(self ? 'My Profile' : p.username);

		editButton.disabled = !!editor;
		const actions = self
			? [button('Change Picture', () => window.native.site.open('picture'), { kind: 'small' }),
				editButton]
			: [rel.state === 'friends' ? button('Message', () => app.navigate({ screen: 'messages', id: p.id }), { kind: 'primary small', icon: 'message' }) : null,
				rel.state === 'friends' && canChallenge() ? button('Challenge', () => challenge(app, p.id), { kind: 'small', icon: 'bolt', title: 'Challenge ' + p.username + ' to Tower Versus' }) : null,
				relationButtons(app, { id: p.id, username: p.username, relation: rel.state, acceptsRequests: rel.accepts_requests !== false }, () => {
					recent.clear();
					refresh();
				})];

		const presence = p.presence && p.presence.state ? presenceOf(p.presence.state) : null;
		const head = h('div', { class: 'card wave-banner profile-banner' },
			h('div', { class: 'profile-head' },
				avatar(p.pfp, 'lg', presence),
				h('div', { class: 'who' },
					h('h1', null, p.username || 'Player', badges(p)),
					editor && self ? editor.el : (p.bio ? h('div', { class: 'bio selectable' }, p.bio) : (self ? h('div', { class: 'bio muted' }, 'No status yet.') : null)),
					h('div', { class: 'facts' },
						p.presence && p.presence.label ? h('span', null, p.presence.label) : null,
						p.member_since ? h('span', null, 'Joined ' + dayLabel(p.member_since, { month: 'long', year: 'numeric' })) : null,
						p.days !== null && p.days !== undefined ? h('span', null, plural(p.days, 'day') + ' on Empanadas.io') : null,
						p.private && !self ? h('span', null, 'This profile is private.') : null)),
				h('div', { class: 'actions' }, actions)));

		const blocks = [];
		const side = new Map();
		if (xp) {
			blocks.push(h('div', { class: 'card' },
				cardTitle('starFill', 't-xp', 'Experience', num(xp.total) + ' XP'),
				h('div', { class: 'xp-rank', style: { marginBottom: '14px' } },
					h('div', { class: 'xp-icon' }, xp.icon || '⭐'),
					h('div', { style: { flex: '1' } },
						h('div', { class: 'xp-name' }, xp.rank),
						h('div', { class: 'muted small' }, xp.next_rank && xp.next ? num(Math.max(0, xp.next - xp.total)) + ' XP to ' + xp.next_rank : 'Top rank'),
						h('div', { class: 'meter t-xp', style: { marginTop: '8px' } }, h('span', { style: { width: Math.min(100, Number(xp.progress) || 0) + '%' } })))),
				Array.isArray(xp.breakdown) && xp.breakdown.length ? xpBreakdown(xp.breakdown) : null));
		}
		if (stats) {
			const cells = [];
			if (stats.spin) cells.push(stat('Lifetime Spins', stats.spin.lifetime), stat('Spins Now', stats.spin.current), stat('Prestige', stats.spin.prestige), stat('Ascensions', stats.spin.ascends));
			if (stats.flappy) cells.push(stat('Flappy Best', stats.flappy.high), stat('Flappy Rounds', stats.flappy.played));
			if (stats.tower) cells.push(stat('Tower Best', stats.tower.high), stat('Tower Rounds', stats.tower.played), stat('Best Streak', stats.tower.best_streak), stat('Perfect Drops', stats.tower.perfects));
			if (stats.goop) cells.push(stat("Goop's Galaxy Best", stats.goop.high), stat("Goop's Galaxy Runs", stats.goop.played), stat('Furthest Level', stats.goop.furthest), stat('Rats Blasted', stats.goop.rats));
			if (stats.peppers) cells.push(stat('Peppers', stats.peppers.current), stat('Peppers Earned', stats.peppers.lifetime));
			if (pumpkinSeason()) cells.push(stat('Pumpkins', stats.pumpkins));
			const statsCard = h('div', { class: 'card' }, cardTitle('chart', 't-chart', 'Stats'), h('div', { class: 'stat-grid' }, cells));
			side.set(statsCard, 'right');
			blocks.push(statsCard);
		}
		if (p.star_sign && p.star_sign.name) {
			blocks.push(h('div', { class: 'card' }, cardTitle('sparkFill', 't-ascensions', 'Star Sign'),
				h('div', { class: 'sign' }, h('div', { class: 'symbol' }, p.star_sign.symbol || '✨'),
					h('div', null, h('div', { style: { fontWeight: '700' } }, p.star_sign.name), h('div', { class: 'muted small selectable' }, p.star_sign.blurb || '')))));
		}
		if (friends && Array.isArray(friends.list)) {
			const list = friends.list.filter((f) => f.relation === 'friends' || !self);
			const friendsCard = h('div', { class: 'card flush' },
				cardTitle('usersFill', 't-friends', 'Friends', num(friends.total)),
				list.length ? h('div', { class: 'list' }, list.slice(0, 50).map((f) => playerRow(f, {
					subtitle: f.is_you ? 'You' : (f.label || null),
					onOpen: f.is_you ? () => app.navigate({ screen: 'profile' }) : () => app.navigate({ screen: 'profile', id: f.id })
				}))) : h('div', { class: 'list-empty' }, self ? 'No friends yet.' : 'No friends to show.'));
			side.set(friendsCard, 'right');
			blocks.push(friendsCard);
		}

		replace(inner, staleBanner(result, refresh), head,
			blocks.length ? h('div', { class: 'grid two profile-grid' },
				h('div', { class: 'stack' }, blocks.filter((b) => side.get(b) !== 'right')),
				h('div', { class: 'stack' }, blocks.filter((b) => side.get(b) === 'right'))) : (p.private ? h('div', { class: 'empty-state' }, icon('shield'), h('h2', null, 'Private profile'), h('p', null, 'Only their friends can see more.')) : null));
	}

	function render(result) {
		if (gone || !result || (!result.data && last && last.data)) return;
		last = result;
		if (id && result.ok && result.data) recent.set(id, { result, at: Date.now() });
		draw();
	}

	function refresh() {
		return load('profile', id ? { id } : {}, render, { cached: false });
	}

	const kept = id ? recent.get(id) : null;
	if (kept) {
		last = kept.result;
		draw();
		if (Date.now() - kept.at > 60 * 1000) refresh();
	} else {
		draw();
		load('profile', id ? { id } : {}, render);
	}

	return { title: id ? 'Profile' : 'My Profile', refresh, destroy() { gone = true; } };
}

export function forgetProfiles() {
	recent.clear();
}
