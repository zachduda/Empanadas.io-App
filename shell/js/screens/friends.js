// Friends: search as you type (/v2/app/search.php), requests to answer, requests sent and friends, online first, all from the player's own profile.

import { h, replace, patch, icon, iconButton, button } from '../dom.js';
import { num, plural } from '../format.js';
import { get, load, staleBanner, errorState, skeleton } from '../data.js';
import { playerRow, badges } from '../components.js';
import { relationButtons, canChallenge, challenge, friendAction } from '../friendship.js';
import { forgetProfiles } from './profile.js';

const RELATION_LABEL = {
	self: 'You',
	friends: 'Friends',
	outgoing: 'Request sent',
	incoming: 'Wants to be your friend',
	none: null
};

// Who is online is asked again this often while the screen shows.
const PRESENCE_EVERY = 60 * 1000;

export function mount(container, { app, params }) {
	const inner = h('div', { class: 'content-inner narrow' });
	replace(container, inner);

	const field = h('input', { class: 'field', type: 'search', placeholder: 'Find friends by username', 'aria-label': 'Find friends', spellcheck: 'false', autocomplete: 'off', maxlength: '16' });
	const results = h('div');
	const mine = h('div');
	const told = h('div', { class: 'sr-only', role: 'status' });
	replace(inner,
		h('div', { class: 'page-head' }, h('div', null, h('h1', null, 'Friends'), h('div', { class: 'sub' }, "Add friends to see when they're online and how they're doing."))),
		h('div', { class: 'search-field', style: { marginBottom: '16px' } }, icon('search'), field),
		told,
		results,
		mine);

	let searchSeq = 0;
	let searchTimer = null;
	let page = 0;
	let query = '';
	let found = [];
	let hasMore = false;
	let own = null;
	let askedAt = 0;
	let gone = false;

	async function search(more = false) {
		const seq = ++searchSeq;
		const q = more ? query : field.value.trim();
		if (q.length < 2) {
			query = '';
			found = [];
			drawResults();
			return;
		}
		const next = more ? page + 1 : 0;
		// The same search again (after a request, or Refresh) keeps its results up meanwhile.
		if (!more && q !== query) replace(results, h('div', { class: 'card', style: { marginBottom: '16px' } }, skeleton(3, 30)));
		const result = await get('search', { q, page: next });
		if (seq !== searchSeq || gone) return;
		if (!result.ok) {
			if (more || q === query) app.toast(result.error.message, 'error');
			else replace(results, h('div', { class: 'banner error' }, icon('alert'), result.error.message,
				h('div', { class: 'actions' }, button('Try Again', () => search(), { kind: 'small' }))));
			return;
		}
		page = next;
		query = q;
		const rows = Array.isArray(result.data.results) ? result.data.results : [];
		const listed = new Set(more ? found.map((p) => p.id) : []);
		found = more ? found.concat(rows.filter((p) => !listed.has(p.id))) : rows;
		hasMore = !!result.data.has_more;
		drawResults();
	}

	const after = () => {
		forgetProfiles();
		if (query) search();
		return loadOwn();
	};

	// Each card is made once, so a refresh only swaps the rows that changed.
	const cards = new Map();
	function list(name, title, aside, rows, empty) {
		if (!cards.has(name)) cards.set(name, h('div', { class: 'card flush', style: { marginBottom: '16px' } }, h('div', { class: 'card-title' }), h('div', { class: 'list' })));
		const card = cards.get(name);
		patch(card.firstChild, title, aside === null ? null : h('span', { class: 'aside' }, aside));
		patch(card.lastChild, rows.length ? rows : h('div', { class: 'list-empty' }, empty));
		return card;
	}

	function drawResults() {
		told.textContent = !query ? '' : found.length ? plural(found.length, 'player') + ' found' + (hasMore ? ', with more to show' : '') + '.' : 'Nobody by that name.';
		if (!query) {
			replace(results);
			return;
		}
		patch(results,
			list('results', 'Results for “' + query + '”', null, found.map((p) => playerRow(p, {
				subtitle: p.private && p.relation !== 'friends' ? 'Private profile' : RELATION_LABEL[p.relation] || null,
				trail: [badges(p), relationButtons(app, { id: p.id, username: p.username, relation: p.relation, acceptsRequests: p.accepts_requests !== false }, after)],
				onOpen: p.relation === 'self' ? () => app.navigate({ screen: 'profile' }) : () => app.navigate({ screen: 'profile', id: p.id })
			})), 'Nobody by that name.'),
			hasMore ? h('div', { style: { margin: '-6px 0 20px', textAlign: 'center' } }, button('Show More', () => search(true), { kind: 'small' })) : null);
	}

	function friendRow(f) {
		const open = () => app.navigate({ screen: 'profile', id: f.id });
		const message = () => app.navigate({ screen: 'messages', id: f.id });
		const row = playerRow(f, {
			subtitle: f.label || null,
			trail: [canChallenge() ? iconButton('bolt', 'Challenge ' + f.username + ' to Tower Versus', () => challenge(app, f.id)) : null,
				iconButton('message', 'Message ' + f.username, message)],
			onOpen: open
		});
		row.addEventListener('contextmenu', (e) => {
			e.preventDefault();
			app.contextMenu([
				{ id: 'profile', label: 'View Profile' },
				{ id: 'message', label: 'Message' },
				canChallenge() ? { id: 'challenge', label: 'Challenge to Tower Versus' } : null,
				{ type: 'separator' },
				{ id: 'unfriend', label: 'Unfriend ' + f.username + '…' }
			].filter(Boolean), async (id) => {
				if (id === 'profile') open();
				if (id === 'message') message();
				if (id === 'challenge') challenge(app, f.id);
				if (id === 'unfriend' && await friendAction(app, 'unfriend', f.id, f.username)) after();
			});
		});
		return row;
	}

	function drawOwn(result) {
		if (!result || gone) return;
		if (!result.data) {
			if (!own) replace(mine, errorState(result, loadOwn));
			return;
		}
		own = result;
		const all = (result.data.friends && Array.isArray(result.data.friends.list)) ? result.data.friends.list : [];
		const request = (f) => playerRow(f, {
			subtitle: f.label || null,
			trail: relationButtons(app, { id: f.id, username: f.username, relation: f.relation }, after),
			onOpen: () => app.navigate({ screen: 'profile', id: f.id })
		});
		const incoming = all.filter((f) => f.relation === 'incoming');
		const outgoing = all.filter((f) => f.relation === 'outgoing');
		const order = { online: 0, away: 1, recent: 1 };
		const friends = all.filter((f) => f.relation === 'friends')
			.sort((a, b) => (order[a.state] ?? 2) - (order[b.state] ?? 2) || String(a.username).localeCompare(String(b.username)));
		app.setPendingFriends(incoming.length);
		patch(mine,
			staleBanner(result, loadOwn),
			incoming.length ? list('incoming', 'Friend Requests', num(incoming.length), incoming.map(request)) : null,
			list('friends', 'Your Friends', num(friends.length), friends.map(friendRow), 'No friends yet. Search for someone above.'),
			outgoing.length ? list('outgoing', 'Requests You Sent', num(outgoing.length), outgoing.map(request)) : null);
	}

	function loadOwn() {
		askedAt = Date.now();
		return load('profile', {}, drawOwn, { cached: !own });
	}

	const presence = () => { if (!document.hidden && navigator.onLine && Date.now() - askedAt > PRESENCE_EVERY / 2) loadOwn(); };
	const timer = setInterval(presence, PRESENCE_EVERY);
	document.addEventListener('visibilitychange', presence);

	field.addEventListener('input', () => {
		clearTimeout(searchTimer);
		searchTimer = setTimeout(() => search(), 250);
	});
	field.addEventListener('keydown', (e) => {
		if (e.key === 'Escape' && field.value) {
			e.stopPropagation();
			clearTimeout(searchTimer);
			field.value = '';
			search();
		}
	});

	replace(mine, skeleton(5, 34));
	loadOwn();
	if (params && params.search) setTimeout(() => field.focus(), 0);

	return {
		title: 'Friends',
		refresh: () => after(),
		focusSearch() { field.focus(); field.select(); },
		destroy() {
			gone = true;
			clearTimeout(searchTimer);
			clearInterval(timer);
			document.removeEventListener('visibilitychange', presence);
		}
	};
}
