import { addToast, h, button, icon, iconButton } from './dom.js';

// Toasts over a game, as app.toast() in main.js draws them under it.
const overlay = window.overlay;
const list = document.getElementById('toasts');
document.documentElement.classList.add('platform-' + overlay.platform);

const toast = (message, kind) => addToast(list, message, kind);

new ResizeObserver(() => overlay.toastsSize(list.childElementCount ? list.getBoundingClientRect().bottom : 0)).observe(list);
new MutationObserver(() => { if (!list.childElementCount) overlay.toastsSize(0); }).observe(list, { childList: true });

// A Tower challenge. A click meant for the game as it comes up must not answer it.
const ARMED_AFTER = 700;
function showNote({ key, title, body, answers, over }) {
	for (const el of [...list.children]) if (el.dataset.key === key) el.remove();
	if (over) return;
	const shownAt = performance.now();
	const answer = (index) => {
		if (performance.now() - shownAt < ARMED_AFTER) return;
		el.remove();
		overlay.answer(key, index);
	};
	const el = h('div', { class: 'heads-up', 'data-key': key },
		h('div', { class: 'heads-up-open' }, h('span', { class: 'heads-up-icon', 'aria-hidden': 'true' }, icon('trophy')),
			h('span', { class: 'heads-up-text' }, h('span', { class: 'heads-up-title' }, title), h('span', { class: 'heads-up-body' }, body))),
		iconButton('close', 'Dismiss', () => answer(null), { class: 'heads-up-close' }),
		h('div', { class: 'heads-up-actions' }, answers.map((text, i) => button(text, () => answer(i), { kind: i ? 'small' : 'small primary', ariaLabel: text + '. ' + body })).reverse()));
	list.appendChild(el);
}
overlay.on('note', (note) => note && showNote(note));

overlay.on('toast', (t) => t && toast(String(t.message || ''), t.kind || 'info'));
window.addEventListener('online', () => toast("You're back online.", 'success'));
window.addEventListener('offline', () => toast("You're offline. Games you've downloaded still work.", 'info'));
