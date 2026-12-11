import { h, icon } from './dom.js';

// Toasts over a game, as app.toast() in main.js draws them under it.
const overlay = window.overlay;
const list = document.getElementById('toasts');
document.documentElement.classList.add('platform-' + overlay.platform);

function toast(message, kind = 'info', timeout = 4500) {
	const t = h('div', { class: 'toast ' + kind, role: kind === 'error' ? 'alert' : 'status' },
		icon(kind === 'error' ? 'alert' : kind === 'success' ? 'check' : 'info'), h('div', null, message));
	t.addEventListener('click', () => t.remove());
	list.appendChild(t);
	setTimeout(() => t.remove(), timeout);
}

new ResizeObserver(() => overlay.toastsSize(list.childElementCount ? list.getBoundingClientRect().bottom : 0)).observe(list);
new MutationObserver(() => { if (!list.childElementCount) overlay.toastsSize(0); }).observe(list, { childList: true });

overlay.on('toast', (t) => t && toast(String(t.message || ''), t.kind || 'info'));
window.addEventListener('online', () => toast("You're back online.", 'success'));
window.addEventListener('offline', () => toast("You're offline. Games you've downloaded still work.", 'info'));
