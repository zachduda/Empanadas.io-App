// Rewards from Jeff (the site's /v2/admin/rewards), one at a time in a dialog when a new dashboard has one. As iOS: JeffGift.swift.

import { h, replace, clear, button } from './dom.js';
import { num } from './format.js';
import { act } from './data.js';
import { symbolTile } from './components.js';

const ART = { peppers: ['pepper', 't-peppers'], spins: ['spin', 't-spin'], auto_spinners: ['bolt', 't-xp'], pumpkins: ['giftFill', 't-pumpkin'] };
// "Later" is until the next launch, or this long in an app left open.
const LATER = 12 * 3600 * 1000;

const calm = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;
const jeff = (name) => (calm() ? 'jeff.png' : name + '.gif');

// A reward this version can show, or null.
export function giftOf(reward) {
	if (!reward || typeof reward !== 'object' || !(Number(reward.id) > 0) || !Array.isArray(reward.items)) return null;
	const items = reward.items.filter((i) => i && Number(i.amount) > 0);
	return items.length ? { id: Number(reward.id), title: String(reward.title || ''), message: String(reward.message || ''), items } : null;
}

export const giftText = (items) => items.map((i) => '+' + num(i.amount) + ' ' + String(i.label || '')).join(', ');

// busy(): nothing may open over what is up now. claimed(peppers): the balance, null when it isn't known.
export function createGifts({ root, busy, claimed, toast }) {
	let waiting = [];
	let open = null;
	let timer = 0;
	const done = new Set();
	const later = new Map();

	function next() {
		clearTimeout(timer);
		// Another dialog took the place of this one.
		if (open && !open.el.isConnected) open.close();
		if (open || !waiting.length) return;
		if (busy()) {
			timer = setTimeout(next, 1000);
			return;
		}
		show(waiting.shift());
	}

	function show(gift) {
		const returnFocus = document.activeElement;
		const picture = h('img', { class: 'gift-jeff', src: jeff('jeffhat'), alt: 'Jeff the Giraffe', draggable: 'false' });
		const title = h('h2', { id: 'gift-title' }, gift.title || 'Jeff sent you a gift!');
		const text = gift.message ? h('p', { id: 'gift-message' }, gift.message) : null;
		const note = h('p', { class: 'gift-note', role: 'status' });
		const wait = button('Later', () => close());
		const claim = button('Claim', () => (settled ? close() : take()), { kind: 'primary' });
		const el = h('div', { class: 'modal-backdrop' },
			h('div', { class: 'modal gift', role: 'dialog', 'aria-modal': 'true', 'aria-labelledby': 'gift-title', 'aria-describedby': text ? 'gift-message' : null },
				picture, title, text,
				h('ul', { class: 'gift-items' }, gift.items.map((i) => {
					const [symbol, tint] = ART[i.kind] || ['giftFill', 't-peppers'];
					return h('li', null, symbolTile(symbol, tint, 'large'), h('b', null, '+' + num(i.amount)), h('span', null, String(i.label || '')));
				})),
				note,
				h('div', { class: 'actions' }, wait, claim)));
		let settled = false;
		let sending = false;

		function close() {
			if (!open || open.el !== el) return;
			document.removeEventListener('keydown', onKey, true);
			if (!settled) later.set(gift.id, Date.now() + LATER);
			open = null;
			if (el.isConnected) clear(root);
			// Once main.js has let go of what was behind.
			queueMicrotask(() => { if (returnFocus && returnFocus.isConnected) returnFocus.focus({ preventScroll: true }); });
			timer = setTimeout(next, 400);
		}

		function finish(message, label = 'Close') {
			settled = true;
			done.add(gift.id);
			note.textContent = message;
			wait.remove();
			claim.textContent = label;
			claim.disabled = false;
			claim.focus();
		}

		async function take() {
			if (sending) return;
			sending = true;
			claim.disabled = true;
			claim.textContent = 'Claiming…';
			note.textContent = '';
			const result = await act('claimReward', { id: gift.id });
			sending = false;
			const reply = result.ok ? result.data || {} : null;
			if (reply && reply.claimed) claimed(reply.peppers);
			// Closed meanwhile.
			if (!el.isConnected) {
				if (reply) done.add(gift.id);
				if (reply && reply.claimed) toast(giftText(gift.items) + '!', 'success');
				return;
			}
			if (reply && reply.claimed) {
				picture.src = jeff('jeffhearts');
				title.textContent = "It's all yours!";
				if (text) text.remove();
				el.firstChild.classList.add('is-claimed');
				finish(gift.items.some((i) => i.game === 'spin') ? "They're waiting for you in Spin the Empanada." : '', 'Thanks, Jeff!');
			} else if (reply) {
				finish(reply.reason === 'claimed' ? 'You already have this one.' : "This one isn't available anymore.");
			} else if (result.error.code === 'invalid') {
				// An older app showing the site's newer screens.
				finish('Update Empanadas.io to claim this here, or claim it on the website.');
			} else {
				claim.disabled = false;
				claim.textContent = 'Try Again';
				claim.focus();
				note.textContent = result.error.message || "That didn't go through. Try again in a moment.";
			}
		}

		function onKey(e) {
			if (e.key !== 'Escape' || !el.isConnected) return;
			e.preventDefault();
			e.stopPropagation();
			close();
		}

		open = { id: gift.id, el, close };
		document.addEventListener('keydown', onKey, true);
		replace(root, el);
		claim.focus();
	}

	return {
		offer(list) {
			const now = Date.now();
			waiting = (Array.isArray(list) ? list : []).map(giftOf)
				.filter((g) => g && !done.has(g.id) && !(later.get(g.id) > now) && !(open && open.id === g.id));
			next();
		},
		forget() {
			waiting = [];
			if (open) open.close();
			clearTimeout(timer);
			later.clear();
			done.clear();
		}
	};
}
