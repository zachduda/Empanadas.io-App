// Updates: the site's announcements (api.empanadas.io/v1/updates.php), one post a request. Posts since the player last looked are marked New, with a dot on the title bar bell.

import { h, replace, button, avatar, icon } from '../dom.js';
import { dayLabel } from '../format.js';
import { get, staleBanner } from '../data.js';
import { sanitize } from '../sanitize.js';

const SEEN_KEY = 'updates.seen';
let lastCheck = 0;

function seen() {
	try { return localStorage.getItem(SEEN_KEY); } catch (err) { return null; }
}

function markSeen(id) {
	try { localStorage.setItem(SEEN_KEY, String(id)); } catch (err) { /* only a dot */ }
}

// The site caches the answer for ten minutes.
export async function checkForNew(app) {
	if (Date.now() - lastCheck < 10 * 60 * 1000) return;
	lastCheck = Date.now();
	const result = await get('announcement', { page: 0 });
	// Asked again next time.
	if (!result.ok) lastCheck = 0;
	const post = result.data && result.data.found ? result.data : null;
	if (!post || !post.id) return;
	const before = seen();
	// A new account starts with everything read, as on the site.
	if (!before) markSeen(post.id);
	app.setHasNewUpdates(!!before && before !== String(post.id));
}

function postDate(value) {
	const d = new Date(String(value || '').replace(' ', 'T'));
	return isNaN(d) ? String(value || '') : dayLabel(d, { month: 'long', day: 'numeric', year: 'numeric' });
}

export function mount(container, { app, params }) {
	const inner = h('div', { class: 'content-inner narrow' });
	const list = h('div', { class: 'stack' });
	const more = h('div', { style: { padding: '16px 0', textAlign: 'center' } });
	const linked = !!(params && params.id);
	const seeAll = () => button('See All Updates', () => app.navigate({ screen: 'updates' }), { kind: 'small' });
	replace(container, inner);
	replace(inner, h('div', { class: 'page-head' }, h('div', null, h('h1', null, 'Updates'), h('div', { class: 'sub' }, "What's new on Empanadas.io.")),
		linked ? h('div', { class: 'actions' }, seeAll()) : null), list, more);

	const before = seen();
	let page = 0;
	let total = null;
	let loading = false;
	// A Refresh drops the answer still on its way.
	let run = 0;
	// How many posts are newer than the last one seen. Opened at an older post, that isn't known, so nothing is marked.
	let newCount = 0;
	const shown = new Set();

	function card(post) {
		const author = post.author || {};
		return h('article', { class: 'card post' + (post.isNew ? ' new' : '') },
			h('div', { class: 'row-flex', style: { marginBottom: '4px' } },
				h('h2', null, post.title || 'Update'),
				post.isNew ? h('span', { class: 'badge accent' }, 'New') : null),
			h('div', { class: 'byline' }, avatar(author.pfp, 'sm'), h('span', null, author.username || 'Empanadas.io'), h('span', null, '·'), h('span', null, postDate(post.date)),
				post.edited ? h('span', null, '(edited)') : null),
			sanitize(post.content));
	}

	const done = () => replace(more, h('div', { class: 'muted small' }, "That's everything."));

	async function next() {
		if (loading || (total !== null && page >= total)) return;
		loading = true;
		const mine = run;
		const first = !shown.size;
		replace(more, h('span', { class: 'spinner', style: { display: 'inline-block' } }));
		const result = await get('announcement', linked && first ? { id: params.id } : { page });
		if (mine !== run) return;
		const post = result.data;
		const found = !!(post && post.found);
		if (!result.ok) {
			loading = false;
			// Offline: the newest post was kept.
			if (first && !linked && found) {
				shown.add(String(post.id));
				list.appendChild(card(post));
				observer.unobserve(more);
				replace(more, staleBanner(result, restart));
				return;
			}
			replace(more, h('div', { class: 'banner error' }, icon('alert'), result.error.message,
				h('div', { class: 'actions' }, button('Try Again', next, { kind: 'small' }))));
			return;
		}
		if (!found) {
			loading = false;
			total = page;
			if (!first) done();
			else if (linked) replace(more, h('div', { class: 'empty-state' }, "That announcement isn't around anymore.", h('div', { class: 'actions' }, seeAll())));
			else replace(more, h('div', { class: 'empty-state' }, 'No updates yet.'));
			return;
		}
		if (first && !linked && before && String(post.id) !== before) {
			const at = await get('announcement', { id: before });
			if (mine !== run) return;
			// Taken down since, or unknown: only the newest counts.
			newCount = at.ok && at.data && at.data.found ? Number(at.data.page) || 0 : 1;
		}
		loading = false;
		total = Number(post.total) || total;
		page = (Number(post.page) || page) + 1;
		if (first && Number(post.page) === 0) {
			markSeen(post.id);
			app.setHasNewUpdates(false);
		}
		// Something posted since moves every post down one: this one is already showing.
		const repeat = shown.has(String(post.id));
		if (!repeat) {
			shown.add(String(post.id));
			post.isNew = Number(post.page) < newCount;
			list.appendChild(card(post));
		}
		if (total !== null && page >= total) {
			done();
			return;
		}
		if (repeat) {
			await next();
			return;
		}
		replace(more, button('Show Older', next, { kind: 'small' }));
		// Observed afresh: it only reports a change, and after a short post the end is still in view.
		observer.unobserve(more);
		observer.observe(more);
	}

	function restart() {
		run++;
		loading = false;
		replace(list);
		shown.clear();
		page = 0;
		total = null;
		newCount = 0;
		observer.observe(more);
		return next();
	}

	const observer = new IntersectionObserver((entries) => {
		if (entries.some((e) => e.isIntersecting)) next();
	}, { root: container, rootMargin: '400px' });
	observer.observe(more);
	next();

	return {
		title: 'Updates',
		refresh: restart,
		destroy() {
			run++;
			observer.disconnect();
		}
	};
}
