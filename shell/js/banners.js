// Notifications while the app is in front, as iOS's banners: who, what, and for a friend request its answer. main.js in the app sends them (tell()); a click opens what it is about.

import { h, avatar, button, busy, iconButton, icon } from './dom.js';
import { act } from './data.js';

const SHOWN_FOR = 6000;
const SHOWN_MAX = 3;
// Its answer when it is clicked itself.
const OPEN = -1;

const sameId = (a, b) => String(a || '').toLowerCase().replace(/-/g, '') === String(b || '').toLowerCase().replace(/-/g, '');

// What the player is already looking at needs no banner.
function onScreen(state, { route, conversations }) {
	if (conversations || (route && route.screen === 'messages')) return !!state.panel && !state.panel.closing;
	if (!route || route.screen !== state.route.screen || state.panel) return false;
	return !route.id || route.screen === 'updates' || sameId(route.id, state.route.id);
}

export function createBanners(list, { app, open }) {
	function leave(el) {
		if (el.classList.contains('leaving')) return;
		el.classList.add('leaving');
		const done = () => el.remove();
		el.addEventListener('animationend', done, { once: true });
		setTimeout(done, 400);
	}

	async function answer(el, friend, accept, pressed) {
		const result = await busy(pressed, () => act('answerFriend', { id: friend, accept }));
		leave(el);
		if (!result.ok) {
			app.toast(result.error.message, 'error');
			return;
		}
		app.toast(accept ? "You're now friends!" : 'Request declined.', 'success');
		if (['friends', 'profile'].includes(app.state.route.screen) && app.state.current && app.state.current.refresh) app.state.current.refresh();
	}

	return {
		show(notice) {
			if (notice && notice.over) {
				for (const el of list.children) if (el.dataset.key === notice.key) leave(el);
				return;
			}
			if (!notice || typeof notice.title !== 'string' || !app.state.session.signedIn || onScreen(app.state, notice)) return;
			for (const el of [...list.children]) if (notice.key && el.dataset.key === notice.key) el.remove();
			while (list.childElementCount >= SHOWN_MAX) list.firstElementChild.remove();
			const el = h('div', { class: 'heads-up', 'data-key': notice.key || null },
				h('button', { type: 'button', class: 'heads-up-open', onclick: () => { leave(el); if (notice.route) open(notice.route); else if (notice.answers) act('answerNote', { key: notice.key, index: OPEN }); } },
					notice.picture ? avatar(notice.picture) : h('span', { class: 'heads-up-icon', 'aria-hidden': 'true' }, icon(notice.answers ? 'trophy' : 'bell')),
					h('span', { class: 'heads-up-text' }, h('span', { class: 'heads-up-title' }, notice.title), h('span', { class: 'heads-up-body' }, notice.body || ''))),
				iconButton('close', 'Dismiss', () => { leave(el); if (notice.answers) act('answerNote', { key: notice.key, index: null }); }, { class: 'heads-up-close' }),
				notice.friend ? h('div', { class: 'heads-up-actions' },
					button('Decline', (e) => answer(el, notice.friend, false, e.currentTarget), { kind: 'small', ariaLabel: 'Decline. ' + notice.body }),
					button('Accept', (e) => answer(el, notice.friend, true, e.currentTarget), { kind: 'small primary', ariaLabel: 'Accept. ' + notice.body })) : null,
				notice.answers ? h('div', { class: 'heads-up-actions' }, notice.answers.map((text, i) =>
					button(text, () => { leave(el); act('answerNote', { key: notice.key, index: i }); }, { kind: i ? 'small' : 'small primary', ariaLabel: text + '. ' + notice.body })).reverse()) : null);
			let timer = 0;
			const wait = () => { clearTimeout(timer); timer = setTimeout(() => (el.matches(':hover, :focus-within') ? wait() : leave(el)), notice.lasts || SHOWN_FOR); };
			el.addEventListener('pointerleave', wait);
			el.addEventListener('focusout', wait);
			list.appendChild(el);
			wait();
		},
		clear: () => list.replaceChildren()
	};
}
