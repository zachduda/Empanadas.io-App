// Alerts set in the site's admin (App Alerts), sent with the dashboard. As iOS: AlertBanner.swift.

import { h, replace, icon } from './dom.js';

const DISMISSED_KEY = 'alerts.dismissed';
const STYLES = {
	info: ['info', 'Info'],
	success: ['check', 'Good news'],
	warning: ['alert', 'Warning'],
	critical: ['alert', 'Important']
};
const seen = new Set();
const calm = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;

const keyOf = (a) => String(a.key || a.id);

function dismissed() {
	try {
		const list = JSON.parse(localStorage.getItem(DISMISSED_KEY) || '[]');
		return new Set(Array.isArray(list) ? list.filter((k) => typeof k === 'string') : []);
	} catch (err) {
		return new Set();
	}
}

// Only keys the site still sends are kept, so the list doesn't grow.
function remember(key, current) {
	const live = new Set(current.map(keyOf));
	const list = [...dismissed()].filter((k) => live.has(k) && k !== key);
	list.push(key);
	try { localStorage.setItem(DISMISSED_KEY, JSON.stringify(list)); } catch (err) { /* shown again next launch */ }
}

function sent(dashboard) {
	const list = dashboard && Array.isArray(dashboard.alerts) ? dashboard.alerts : [];
	return list.filter((a) => a && typeof a === 'object' && (a.key || a.id)
		&& typeof a.message === 'string' && a.message.trim() && Array.isArray(a.screens));
}

export function safeLink(link) {
	if (!link || typeof link.url !== 'string') return null;
	let u;
	try { u = new URL(link.url); } catch (err) { return null; }
	if (u.protocol !== 'https:' || !u.hostname || u.username || u.password) return null;
	const host = u.hostname.toLowerCase();
	const label = typeof link.label === 'string' && link.label.trim() ? link.label.trim() : 'Learn More';
	return { url: u.href, label, host, site: host === 'empanadas.io' || host.endsWith('.empanadas.io') };
}

export function alertsFor(screen, dashboard, now = Date.now()) {
	const gone = dismissed();
	return sent(dashboard).filter((a) => a.screens.includes(screen)
		&& !(a.dismissible !== false && gone.has(keyOf(a)))
		&& !(Number.isFinite(a.ends) && a.ends * 1000 <= now));
}

function banner(alert, onDismiss) {
	const style = STYLES[alert.style] ? alert.style : 'info';
	const [iconName, spoken] = STYLES[style];
	const title = typeof alert.title === 'string' ? alert.title.trim() : '';
	const link = safeLink(alert.link);
	const fresh = !seen.has(keyOf(alert));
	seen.add(keyOf(alert));
	const el = h('div', {
		class: 'app-alert ' + style + (fresh && !calm() ? ' fresh' : ''),
		role: fresh ? (style === 'critical' ? 'alert' : 'status') : null
	},
		h('span', { class: 'app-alert-icon' }, icon(iconName)),
		h('div', { class: 'app-alert-text' },
			h('span', { class: 'sr-only' }, spoken + ': '),
			title ? h('div', { class: 'app-alert-title' }, title) : null,
			h('div', { class: 'app-alert-message' + (title ? '' : ' alone') }, alert.message.trim())),
		link ? h('a', {
			class: 'app-alert-link',
			href: link.url,
			target: '_blank',
			rel: 'noopener noreferrer',
			title: link.site ? null : 'Opens ' + link.host + ' in your browser'
		}, link.label, icon(link.site ? 'chevron' : 'external')) : null,
		alert.dismissible !== false ? h('button', {
			type: 'button',
			class: 'icon-btn app-alert-close',
			title: 'Dismiss',
			'aria-label': 'Dismiss' + (title ? ' ' + title : ' alert'),
			onclick: () => onDismiss(alert, el)
		}, icon('close')) : null);
	return el;
}

// One box per screen, first on the page; it follows the dashboard and hides alerts as they end.
export function alertBanners(app, screen) {
	const el = h('div', { class: 'app-alerts', hidden: true });
	let drawn = null;
	let timer = null;

	function dismiss(alert, node) {
		remember(keyOf(alert), sent(app.state.dashboard));
		if (calm()) return draw();
		node.classList.add('leaving');
		const done = () => { clearTimeout(fallback); draw(); };
		const fallback = setTimeout(done, 400);
		node.addEventListener('animationend', done, { once: true });
	}

	function draw() {
		clearTimeout(timer);
		const now = Date.now();
		const list = alertsFor(screen, app.state.dashboard, now);
		const sig = JSON.stringify(list);
		if (sig !== drawn) {
			drawn = sig;
			const held = el.contains(document.activeElement);
			replace(el, list.map((a) => banner(a, dismiss)));
			el.hidden = !list.length;
			if (held) (el.querySelector('.app-alert-close, .app-alert-link') || document.getElementById('content')).focus({ preventScroll: true });
		}
		const ends = list.map((a) => a.ends * 1000 - now).filter((ms) => Number.isFinite(ms) && ms > 0);
		if (ends.length) timer = setTimeout(draw, Math.min(Math.min(...ends) + 500, 2 ** 31 - 1));
	}

	draw();
	const off = app.on('dashboard', (r) => { if (r && r.data) draw(); });
	return { el, draw, destroy() { off(); clearTimeout(timer); } };
}
