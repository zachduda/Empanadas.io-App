// Messages: the inbox beside the conversation open in it, from the site's
// /v2/app/messages.php (the conversations and messages screens' data in
// main.js). Friends only, as the site decides. An open conversation asks for
// what's new every few seconds; the inbox every twenty. Everything a player
// wrote goes on the page as text. A conversation can be end-to-end encrypted,
// off until either player turns it on and then on for both: the main process
// seals and opens them (lib/api.js), so text here is already plain. Your own
// messages can be edited for a minute and deleted any time.
//
// { screen: 'messages' } opens the inbox, { screen: 'messages', id } the
// conversation with that player (a profile's Message button,
// empanadas-io://messages/<id>, a notification).

import { h, replace, icon, iconButton, avatar, button } from '../dom.js';
import { load, errorState, skeleton } from '../data.js';
import { presenceOf } from '../components.js';
import { forgetProfiles } from './profile.js';
import { PAIR_LINK, pairCodeFrom, qrCanvas, canScan, startScan } from '../qr.js';

// An open conversation asks every 4 seconds while it's lively, less often the longer it's quiet.
const THREAD_POLL = 4000;
const INBOX_POLL = 20000;
// A gap this long between two messages gets the time written between them.
const GAP = 15 * 60;
// An unsent message older than this (seconds) waits to be sent by hand.
const STALE_UNSENT = 600;

// A message as the site keeps it (dmBody(), lib/dme2ee.js's tidy()), for counting.
function tidy(text) {
	return String(text === undefined || text === null ? '' : text)
		.replace(/\r\n?/g, '\n').replace(/\t/g, ' ').replace(/[\u2028\u2029]/g, '\n')
		.replace(/(\p{M}{4})\p{M}+/gu, '$1')
		.replace(/[\u0000-\u0009\u000B-\u001F\u007F-\u009F\u202A-\u202E\u2066-\u2069\uFEFF\u200B\u2060\u180E]/g, '')
		.replace(/[ \u00A0]+\n/g, '\n').replace(/\n{3,}/g, '\n\n').trim();
}

// Whether a message shows anything once tidied (dmVisible()): not only spaces, marks, format
// characters or the letters that draw nothing, which make an empty bubble.
export function visible(text) {
	return /[^\p{Z}\p{Cc}\p{Cf}\p{M}\u3164\u115F\u1160\uFFA0\u2800]/u.test(String(text || ''));
}

// How long the site counts a message as: code points once tidied, not UTF-16 units.
function typedLength(text) {
	return Array.from(tidy(text)).length;
}

const REPORT_REASONS = [
	{ id: 'spam', label: 'Spam' },
	{ id: 'harassment', label: 'Harassment or Bullying' },
	{ id: 'inappropriate', label: 'Inappropriate Content' },
	{ id: 'other', label: 'Something Else' }
];

// Why the box isn't there, in the site's reasons.
function reasonText(reason, name) {
	const who = name || 'them';
	switch (reason) {
	case 'not_friends': return 'You can only message friends. Add ' + who + ' as a friend to message them.';
	case 'blocked': return 'You blocked ' + who + '. Unblock them to send a message.';
	case 'unavailable': return "You can't message " + who + ' right now.';
	case 'unverified': return 'Verify your email address to send messages.';
	case 'no_keys': return who + ' has no device set up for encrypted messages right now. They need to open Messages on the website or an updated app, or you can turn encryption off.';
	case 'too_long': return 'That message is too long. Keep it under 1,000 characters.';
	case 'empty': return 'Type a message first.';
	case 'invalid': return "That message couldn't be sent.";
	case 'rate_limited': return "You're sending messages too quickly. Wait a minute and try again.";
	case 'too_late': return "Messages can only be edited for a minute after they're sent.";
	case 'keys_changed': return 'Their devices changed. Try again.';
	case 'encryption_required': return 'This conversation is end-to-end encrypted now. Try again.';
	case 'self': return "You can't message yourself.";
	case 'not_found': return "That message couldn't be found.";
	case 'deleted': return 'That message was deleted.';
	case 'csrf': return 'Your session needs refreshing. Try again.';
	case 'network': return "Couldn't reach Empanadas.io. Check your connection.";
	case 'server_error': return 'Something went wrong on our end. Try again in a moment.';
	default: return 'Something went wrong. Try again.';
	}
}

// A player's id however it came (dashed or not, any case), for comparing.
function key(id) {
	return String(id || '').toLowerCase().replace(/-/g, '');
}

// Messages not sent yet, kept on this computer by account and conversation until
// the site has them or they're deleted, so closing the app doesn't lose them, and
// one account's never go out as another's. Cleared at sign-out (main.js).
export const UNSENT_KEY = 'dm-unsent';
// What was typed and not sent yet, the same way.
export const DRAFTS_KEY = 'dm-drafts';

// The account signed in, as the site's answers say (me). Until then (a site that
// doesn't say) they are kept as before, and move to the account once it is known.
let owner = null;

function noteOwner(data) {
	const me = data && typeof data.me === 'string' && /^[0-9a-f]{32}$/.test(data.me) ? data.me : null;
	if (!me || me === owner) return;
	owner = me;
	// From before they were kept by account: the account signed in then, as sign-out clears them.
	for (const base of [UNSENT_KEY, DRAFTS_KEY]) {
		const old = getKept(base);
		if (old !== null && getKept(base + ':' + me) === null) setKept(base + ':' + me, old, true);
		setKept(base, null, true);
	}
}

function keyed(base) {
	return owner ? base + ':' + owner : base;
}

const isKeptKey = (k) => k === UNSENT_KEY || k === DRAFTS_KEY || k.startsWith(UNSENT_KEY + ':') || k.startsWith(DRAFTS_KEY + ':');

// Where they're kept: the main process's file, locked by the keychain (lib/dmcache.js kept()),
// read once into memory. localStorage only for an app whose main process can't.
const store = { data: {}, native: false, ready: null, timer: null };

function keptReady() {
	if (!store.ready) {
		store.ready = (async () => {
			const result = await window.native.data.act('keptRead', {}).catch(() => null);
			if (!result || !result.ok) return;
			store.native = true;
			store.data = result.data && typeof result.data === 'object' ? Object.assign({}, result.data) : {};
			// From before: what localStorage held, moved over once and taken out of it.
			let moved = false;
			try {
				for (const k of Object.keys(localStorage)) {
					if (!isKeptKey(k)) continue;
					if (!(k in store.data)) store.data[k] = localStorage.getItem(k);
					localStorage.removeItem(k);
					moved = true;
				}
			} catch (err) { /* nothing there */ }
			if (moved) saveKept(true);
		})();
	}
	return store.ready;
}

// now: at once (a message on its way); else a moment later, so typing isn't a write per key.
function saveKept(now) {
	clearTimeout(store.timer);
	const write = () => window.native.data.act('keptWrite', { data: store.data }).catch(() => {});
	if (now) write();
	else store.timer = setTimeout(write, 400);
}

function getKept(k) {
	if (store.native) return k in store.data ? store.data[k] : null;
	try { return localStorage.getItem(k); } catch (err) { return null; }
}

function setKept(k, value, now) {
	if (store.native) {
		if (value === null) delete store.data[k];
		else store.data[k] = value;
		saveKept(now);
		return;
	}
	try {
		if (value === null) localStorage.removeItem(k);
		else localStorage.setItem(k, value);
	} catch (err) { /* this session only */ }
}

function readKept(base) {
	try { return JSON.parse(getKept(keyed(base)) || '{}') || {}; } catch (err) { return {}; }
}

function writeKept(base, all, now) {
	setKept(keyed(base), Object.keys(all).length ? JSON.stringify(all) : null, now);
}

// Every account's, at sign-out (the main process empties its file then too).
export function forgetKept() {
	owner = null;
	clearTimeout(store.timer);
	store.data = {};
	store.native = false;
	store.ready = null;
	try {
		for (const k of Object.keys(localStorage)) if (isKeptKey(k)) localStorage.removeItem(k);
	} catch (err) { /* nothing kept */ }
}

function unsentAll() {
	return readKept(UNSENT_KEY);
}

function unsentFor(id) {
	const list = unsentAll()[id];
	return Array.isArray(list) ? list.filter((m) => m && typeof m.text === 'string' && typeof m.nonce === 'string') : [];
}

function setUnsent(id, list) {
	const all = unsentAll();
	if (list.length) all[id] = list.map((m) => ({ nonce: m.nonce, text: m.text, sent: m.sent, reply_to: m.reply_to || 0, refused: m.refused || undefined }));
	else delete all[id];
	writeKept(UNSENT_KEY, all, true);
}

function keepUnsent(id, m) {
	setUnsent(id, unsentFor(id).filter((x) => x.nonce !== m.nonce).concat([m]));
}

function dropUnsent(id, m) {
	setUnsent(id, unsentFor(id).filter((x) => x.nonce !== m.nonce));
}

function draftsAll() {
	return readKept(DRAFTS_KEY);
}

function draftFor(id) {
	const text = draftsAll()[id];
	return typeof text === 'string' ? text : '';
}

function setDraft(id, text) {
	const all = draftsAll();
	if (String(text).trim()) all[id] = Array.from(String(text)).slice(0, 1200).join('');
	else delete all[id];
	writeKept(DRAFTS_KEY, all);
}

const oneLine = (text) => String(text || '').replace(/\s+/g, ' ').trim();

// "Seen" with when: just now, the time today, yesterday, or the date.
function seenWhen(seconds) {
	if (!seconds) return '';
	const d = new Date(seconds * 1000);
	const now = new Date();
	if (now - d < 60000) return ' just now';
	if (d.toDateString() === now.toDateString()) return ' ' + d.toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' });
	const yesterday = new Date(now);
	yesterday.setDate(now.getDate() - 1);
	if (d.toDateString() === yesterday.toDateString()) return ' yesterday';
	return ' ' + d.toLocaleDateString(undefined, { month: 'short', day: 'numeric' });
}

const TYPING_EVERY = 3000;

// A note that one of them turned encryption on or off.
function eventText(m, name) {
	const who = m.from_me ? 'You' : (name || 'They');
	return m.kind === 'e2ee_on' ? who + ' turned on end-to-end encryption. New messages are encrypted.'
		: who + " turned off end-to-end encryption. New messages aren't encrypted.";
}

function nonce() {
	return crypto.randomUUID().replace(/-/g, '');
}

// One to three emoji and nothing else: shown large, without a bubble, as other messaging apps
// do. Spaces between them are fine; what only can be emoji ("1", "#", "©") is not.
const graphemes = typeof Intl !== 'undefined' && Intl.Segmenter ? new Intl.Segmenter(undefined, { granularity: 'grapheme' }) : null;
export function isEmojiOnly(text) {
	if (!graphemes || typeof text !== 'string') return false;
	const marks = [...graphemes.segment(text)].map((g) => g.segment).filter((g) => g.trim());
	return marks.length >= 1 && marks.length <= 3 && marks.every((g) =>
		/^\p{Emoji_Presentation}/u.test(g) || (/^\p{Emoji}/u.test(g) && /[\u{FE0F}\u{20E3}\u{200D}\p{Emoji_Modifier}]/u.test(g.slice(1))));
}

function mkey(m) {
	return m.id ? 'i' + m.id : 'n' + m.nonce;
}

function version(m) {
	return (m.edited || 0) + (m.deleted ? 'd' : '') + (m.sealed ? 's' : '');
}

const calm = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;

// The part of a name that matches what was typed, marked.
function highlight(name, q) {
	const text = String(name || '');
	const at = q ? text.toLowerCase().indexOf(q) : -1;
	if (at < 0) return text;
	return [text.slice(0, at), h('mark', null, text.slice(at, at + q.length)), text.slice(at + q.length)];
}

// As the site's search compares: no case, no accents.
const fold = (text) => String(text || '').normalize('NFKD').replace(/\p{M}+/gu, '').toLowerCase();

// A search result's words: around the first match, every match marked.
function marked(text, terms) {
	const chars = Array.from(String(text || '').replace(/\s+/g, ' ').trim());
	let folded = '';
	const at = [];
	chars.forEach((ch, i) => {
		const f = fold(ch);
		for (let k = 0; k < f.length; k++) at.push(i);
		folded += f;
	});
	const hit = new Array(chars.length).fill(false);
	for (const t of terms || []) {
		for (let from = 0, k; t && (k = folded.indexOf(t, from)) >= 0; from = k + t.length) {
			for (let j = k; j < k + t.length; j++) hit[at[j]] = true;
		}
	}
	const first = hit.indexOf(true);
	const start = first > 40 ? first - 30 : 0;
	const out = start ? ['\u2026'] : [];
	for (let i = start; i < chars.length;) {
		let j = i;
		while (j < chars.length && hit[j] === hit[i]) j++;
		const part = chars.slice(i, j).join('');
		out.push(hit[i] ? h('mark', null, part) : part);
		i = j;
	}
	return out;
}

// Rows that come in one after another.
function stagger(rows, step = 28, max = 12) {
	rows.forEach((row, i) => {
		if (!row || !row.classList) return;
		row.classList.add('dm-enter');
		row.style.setProperty('--d', Math.min(i, max) * step + 'ms');
	});
	return rows;
}

function bubbles() {
	return h('div', { class: 'dm-bubbles', 'aria-hidden': 'true' }, [0, 1, 2, 3, 4].map((i) => h('span', { class: 'bubble b' + i })));
}

function stamp(seconds) {
	return seconds ? new Date(seconds * 1000).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : '';
}

function clockTime(seconds) {
	return seconds ? new Date(seconds * 1000).toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' }) : '';
}

const sameDay = (a, b) => new Date(a * 1000).toDateString() === new Date(b * 1000).toDateString();

// How long a conversation can be muted for, as the site takes it (for=).
const MUTES = [['For 1 Hour', 3600], ['For 8 Hours', 8 * 3600], ['For 1 Week', 7 * 86400], ['Until I Turn It Back On', 'forever']];

// A mute as words: until when, or just muted.
export function mutedText(muted, now = Math.floor(Date.now() / 1000)) {
	if (!muted) return '';
	if (!muted.until) return 'Muted';
	return 'Muted until ' + (sameDay(muted.until, now) ? clockTime(muted.until) : stamp(muted.until));
}

function mutedIcon(muted) {
	if (!muted) return null;
	const at = h('span', { class: 'dm-muted', title: mutedText(muted), role: 'img', 'aria-label': mutedText(muted) }, icon('bellOff'));
	return at;
}

// Between two days of a conversation: Today, Yesterday, or the date.
export function dayLabel(seconds, now = new Date()) {
	const d = new Date(seconds * 1000);
	if (d.toDateString() === now.toDateString()) return 'Today';
	const yesterday = new Date(now);
	yesterday.setDate(now.getDate() - 1);
	if (d.toDateString() === yesterday.toDateString()) return 'Yesterday';
	return d.toLocaleDateString(undefined, { weekday: 'long', month: 'long', day: 'numeric', year: d.getFullYear() === now.getFullYear() ? undefined : 'numeric' });
}

// Web addresses in a message as links (http, https and www., as the website and the iPhone),
// opened in the browser; the rest stays text.
const LINK = /\b(?:https?:\/\/|www\.)[^\s<>"]+/gi;
export function linked(text) {
	const words = String(text || '');
	const out = [];
	let at = 0;
	for (const match of words.matchAll(LINK)) {
		let url = match[0].replace(/[.,!?;:'"]+$/, '');
		if (url.endsWith(')') && !url.includes('(')) url = url.slice(0, -1);
		let href = null;
		let host = '';
		try {
			const u = new URL(/^www\./i.test(url) ? 'https://' + url : url);
			// Not one with a name before an @ (https://good.com@evil.com), which reads as another site.
			if ((u.protocol === 'https:' || u.protocol === 'http:') && !u.username && !u.password) { href = u.href; host = u.host; }
		} catch (err) { href = null; }
		if (!href) continue;
		out.push(words.slice(at, match.index), h('a', { href, target: '_blank', rel: 'noopener noreferrer', title: 'Opens ' + host }, url));
		at = match.index + url.length;
	}
	out.push(words.slice(at));
	return out;
}

// The inbox's, as the website and the iOS app write it: Now, the time today, Yesterday, the
// weekday this week, then the date (with the year when it isn't this one).
export function shortStamp(seconds, now = new Date()) {
	if (!seconds) return '';
	const d = new Date(seconds * 1000);
	if (now - d < 60000) return 'Now';
	if (d.toDateString() === now.toDateString()) return d.toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' });
	const yesterday = new Date(now);
	yesterday.setDate(now.getDate() - 1);
	if (d.toDateString() === yesterday.toDateString()) return 'Yesterday';
	if (now - d < 6 * 86400000) return d.toLocaleDateString(undefined, { weekday: 'short' });
	return d.toLocaleDateString(undefined, { month: 'short', day: 'numeric', year: d.getFullYear() === now.getFullYear() ? undefined : 'numeric' });
}

// Your newest message, for Seen: not a note, and not one deleted (the site doesn't count those).
function newestOwnCandidate(messages) {
	return [...messages].reverse().find((m) => !m.kind && !m.deleted);
}

export function mount(container, { app, params, onClose }) {
	// Message search: the site's answer for what it can read, with the encrypted conversations this
	// computer opened (main.js searchMessages). null while nothing is typed.
	let searching = null;
	let searchField = null;
	const list = h('div', { class: 'dm-list' });
	const newButton = iconButton('pencil', 'New Message', () => startPicking(), { class: 'dm-new' });
	const settingsButton = iconButton('sliders', 'Message Settings', () => settingsMenu(), { class: 'dm-new dm-settings' });
	const side = h('aside', { class: 'dm-side', 'aria-label': 'Conversations' },
		h('div', { class: 'dm-side-head' },
			h('h1', null, 'Messages'),
			settingsButton,
			newButton,
			onClose ? iconButton('close', 'Close Messages', onClose, { class: 'dm-close' }) : null),
		searchWrap(),
		list);
	// Not live: every redraw read the conversation out again. What happens is said in sayBox.
	const main = h('section', { class: 'dm-main', 'aria-label': 'Conversation' });
	const sayBox = h('div', { class: 'sr-only', role: 'status', 'aria-live': 'polite', 'aria-atomic': 'true' });
	const root = h('div', { class: 'dm' }, side, main, sayBox);
	replace(container, root);

	// --- Search -----------------------------------------------------------------

	function searchWrap() {
		searchField = h('input', { class: 'field', type: 'search', placeholder: 'Search messages', 'aria-label': 'Search messages', spellcheck: 'false', autocomplete: 'off' });
		const wrap = h('div', { class: 'search-field dm-search' }, icon('search'), searchField);
		searchField.addEventListener('input', () => {
			const q = searchField.value.trim();
			if (!q) return stopSearching();
			if (!searching) searching = { q: '', terms: [], results: [], seq: 0, timer: null, retry: null, rounds: 0, wrap };
			clearTimeout(searching.timer);
			searching.timer = setTimeout(() => runSearch(q), 300);
		});
		searchField.addEventListener('keydown', (e) => {
			if (e.key === 'Escape' && searchField.value) { e.stopPropagation(); searchField.value = ''; stopSearching(); }
		});
		return wrap;
	}

	// refresh: asked again while encrypted conversations are walked: the site's answer is reused.
	async function runSearch(q, more = false, refresh = false) {
		const s = searching;
		if (!s || destroyed) return;
		clearTimeout(s.retry);
		const seq = ++s.seq;
		if (!more) { s.q = q; s.terms = q.split(/\s+/).map(fold).filter(Boolean); s.busy = true; }
		s.loadingMore = more;
		s.wrap.classList.add('busy');
		if (!more && !s.results.length) drawSearch();
		const result = await window.native.data.load('messageSearch', more ? { q: s.q, before: s.next } : refresh ? { q, refresh: true } : { q });
		if (searching !== s || seq !== s.seq || destroyed) return;
		s.wrap.classList.remove('busy');
		s.busy = false;
		s.loadingMore = false;
		if (!result.ok && !result.data) {
			s.error = result.error && result.error.message === 'Unknown screen.' ? 'update' : (result.error && result.error.message) || "Couldn't search your messages.";
			if (!more) s.results = [];
			drawSearch();
			return;
		}
		const d = result.data || {};
		s.error = null;
		const fresh = Array.isArray(d.results) ? d.results : [];
		const seen = new Set(more ? s.results.map((r) => r.message.id) : []);
		s.results = (more ? s.results : []).concat(fresh.filter((r) => r && r.message && !seen.has(r.message.id)));
		Object.assign(s, { next: d.next, hasMore: !!d.has_more, tooShort: !!d.too_short, offline: !!d.offline, indexing: !!d.indexing, unsearchable: Number(d.unsearchable) || 0 });
		drawSearch();
		// Still walking encrypted conversations back on this computer: asked again for what turned up.
		if (s.indexing && !more && s.rounds++ < 30) s.retry = setTimeout(() => { if (searching === s) runSearch(s.q, false, true); }, 4000);
	}

	function personOf(r) {
		const p = Object.assign({}, r.with || {});
		const known = shownConversations().find((c) => key(c.with && c.with.id) === key(p.id));
		if (known && (!p.username || !p.pfp)) Object.assign(p, { username: p.username || known.with.username, pfp: p.pfp || known.with.pfp });
		return p;
	}

	function resultRow(r) {
		const p = personOf(r);
		const m = r.message;
		const row = h('button', { type: 'button', class: 'dm-conv dm-hit', 'data-fk': 'hit-' + m.id },
			avatar(p.pfp, 'md'),
			h('div', { class: 'main' },
				h('div', { class: 'top' },
					h('span', { class: 'name' }, p.username || 'Player'),
					h('span', { class: 'when', title: stamp(m.sent), 'data-sent': m.sent || null }, shortStamp(m.sent))),
				h('div', { class: 'preview' },
					m.encrypted ? h('span', { class: 'dm-hit-lock', title: 'Encrypted: found on this computer' }, icon('lock')) : null,
					m.from_me ? 'You: ' : '', marked(m.text, searching.terms))));
		row.addEventListener('click', () => openAt(p, m.id));
		return row;
	}

	function drawSearch() {
		const s = searching;
		if (!s) return;
		const fk = focusKeyIn(list);
		const notes = [];
		if (s.error === 'update') notes.push('Update Empanadas.io to search your messages.');
		else if (s.error) notes.push(s.error);
		if (s.offline) notes.push("Couldn't reach Empanadas.io. Showing encrypted messages found on this computer.");
		if (s.tooShort) notes.push('Type a longer word to search every conversation.');
		if (s.indexing) notes.push('Still looking through encrypted conversations on this computer\u2026');
		if (s.unsearchable) notes.push(s.unsearchable === 1 ? "1 encrypted message from before this computer had a key can't be searched here."
			: s.unsearchable.toLocaleString() + " encrypted messages from before this computer had a key can't be searched here.");
		const rows = s.results.map(resultRow);
		replace(list,
			rows.length ? rows
				: s.busy
					? h('div', { class: 'list-empty dm-searching' }, h('span', { class: 'dm-dots', 'aria-hidden': 'true' }, h('i'), h('i'), h('i')), h('div', null, 'Searching'))
					: s.error ? null : h('div', { class: 'list-empty dm-nobody' }, icon('search'), h('div', null, 'No messages found.')),
			s.hasMore ? withKey(button(s.loadingMore ? 'Loading\u2026' : 'More Results', () => runSearch(s.q, true),
				{ kind: 'quiet small dm-older-inbox', disabled: s.loadingMore }), 'more-hits') : null,
			notes.map((n) => h('p', { class: 'dm-search-note' }, n)));
		refocus(list, fk);
		const told = s.results.length ? s.results.length + (s.hasMore ? '+' : '') + ' messages found.' : 'No messages found.';
		if (!s.busy && told !== s.told) { s.told = told; say(told); }
	}

	function stopSearching() {
		if (!searching) return;
		clearTimeout(searching.timer);
		clearTimeout(searching.retry);
		searching.wrap.classList.remove('busy');
		searching = null;
		inboxFresh = true;
		drawInbox();
	}

	// A result: its conversation, opened at the message.
	async function openAt(person, id) {
		if (!current || current.id !== key(person.id)) await open(person.id, person);
		if (current && current.id === key(person.id) && !destroyed) goTo(id);
	}

	let inbox = null;
	let inboxSig = '';
	// Conversations from the pages after the first (Show Older Conversations), kept across the first
	// page's refreshes, and where the next page starts.
	const older = { list: [], next: null, more: false, busy: false };
	function shownConversations() {
		const first = Array.isArray(inbox && inbox.conversations) ? inbox.conversations : [];
		const ids = new Set();
		return first.concat(older.list).filter((c) => {
			const id = key(c.with && c.with.id);
			if (!id) return true;
			if (ids.has(id)) return false;
			ids.add(id);
			return true;
		});
	}
	async function loadOlderInbox() {
		const from = older.list.length ? older.next : inbox && inbox.next;
		if (older.busy || !from) return;
		older.busy = true;
		drawInbox();
		const result = await window.native.data.load('conversations', { before: from });
		older.busy = false;
		if (destroyed) return;
		if (result.ok && result.fresh !== false && result.data) {
			const known = new Set(shownConversations().map((c) => key(c.with && c.with.id)));
			const fresh = (Array.isArray(result.data.conversations) ? result.data.conversations : []).filter((c) => !known.has(key(c.with && c.with.id)));
			older.list = older.list.concat(fresh);
			older.next = result.data.next || null;
			// An app from before pages answers the first page again: nothing new, so no more.
			older.more = !!result.data.has_more && fresh.length > 0;
		} else {
			app.toast((result.error && result.error.message) || "Couldn't load older conversations.", 'error');
		}
		if (!picking) drawInbox();
	}
	let inboxError = null;
	let sayTimer = null;

	// A message that came in, one that didn't go, a new device: told to a screen reader.
	function say(text) {
		clearTimeout(sayTimer);
		sayBox.textContent = '';
		sayTimer = setTimeout(() => { sayBox.textContent = text; }, 60);
	}

	// Redraws rebuild a list: the control that had the focus gets it back by its data-fk.
	function focusKeyIn(box) {
		const at = document.activeElement;
		return at && box.contains(at) ? at.getAttribute('data-fk') : null;
	}
	function refocus(box, fk) {
		if (!fk) return;
		const again = box.querySelector('[data-fk="' + CSS.escape(fk) + '"]');
		if (again) again.focus({ preventScroll: true });
	}
	function withKey(el, fk) {
		if (el) el.setAttribute('data-fk', fk);
		return el;
	}
	let picking = null;
	let current = null;
	let threadTimer = null;
	let pollGen = 0;
	let pollWait = THREAD_POLL;
	let activeAt = Date.now();
	let editTimer = null;
	let destroyed = false;
	let reactions = ['\u{1F44D}', '\u{2764}\u{FE0F}', '\u{1F602}', '\u{1F62E}', '\u{1F622}', '\u{1F525}'];
	let popover = null;
	// What the inbox showed last: each conversation's newest message and unread count.
	const inboxSeen = new Map();
	let inboxFresh = true;
	// Server time minus this computer's, from the last conversation answer.
	let skew = 0;
	const serverNow = () => Date.now() / 1000 + skew;
	const canEdit = (m) => !!(m && m.from_me && m.id && !m.deleted && !m.sealed && m.editable_until && serverNow() < m.editable_until);

	// --- The inbox ----------------------------------------------------------

	function renderInbox(result) {
		if (destroyed || !result) return;
		const was = inboxSig;
		const hadError = !!inboxError;
		if (result.data) {
			noteOwner(result.data);
			inbox = result.data;
			inboxError = result.ok ? null : result;
			inboxSig = JSON.stringify([inbox.conversations, inbox.blocked]);
			if (Number.isInteger(inbox.unread)) app.setUnreadMessages(inbox.unread);
		} else if (!inbox) {
			inboxError = result;
		}
		// Only when something in it changed: a rebuild every 20 seconds took the focus out of it.
		if (!picking && !searching && (inboxSig !== was || !!inboxError !== hadError || !inbox)) drawInbox();
	}

	function loadInbox(cached = false) {
		return load('conversations', {}, renderInbox, { cached });
	}

	function drawInbox() {
		if (searching) return drawSearch();
		if (!inbox) {
			replace(list, inboxError ? errorState(inboxError, () => loadInbox()) : skeleton(6, 40));
			return;
		}
		const fk = focusKeyIn(list);
		const conversations = shownConversations();
		const blocked = Array.isArray(inbox.blocked) ? inbox.blocked : [];
		const rows = conversations.map((c) => {
			const p = c.with || {};
			const was = inboxSeen.get(key(p.id));
			const sent = (c.last && c.last.sent) || 0;
			const unread = Number(c.unread) || 0;
			inboxSeen.set(key(p.id), { sent, unread });
			const fresh = !inboxFresh && (!was || sent > was.sent);
			const draft = current && current.id === key(p.id) ? '' : draftFor(key(p.id));
			const row = h('button', {
				type: 'button',
				class: 'dm-conv' + (current && current.id === key(p.id) ? ' active' : '') + (c.unread ? ' unread' : '') + (fresh ? ' bump' : ''),
				'data-fk': 'conv-' + key(p.id), 'aria-current': current && current.id === key(p.id) ? 'true' : null
			},
			avatar(p.pfp, 'md', p.state ? presenceOf(p.state) : null),
			h('div', { class: 'main' },
				h('div', { class: 'top' },
					h('span', { class: 'name' }, p.username || 'Player'),
					mutedIcon(c.muted),
					p.label ? h('span', { class: 'sr-only' }, ', ' + p.label + '.') : null,
					h('span', { class: 'when', title: stamp(sent), 'data-sent': sent || null }, shortStamp(sent))),
				draft
					? h('div', { class: 'preview' }, h('span', { class: 'dm-draft' }, 'Draft: '), oneLine(draft))
					: h('div', { class: 'preview' }, (c.last && c.last.from_me ? 'You: ' : '') + ((c.last && c.last.preview) || ''))),
			c.unread ? h('span', { class: 'count' + (!inboxFresh && (!was || unread > was.unread) ? ' pop' : '') + (c.muted ? ' muted' : ''), 'aria-hidden': 'true' }, String(c.unread)) : null,
			c.unread ? h('span', { class: 'sr-only' }, ', ' + c.unread + ' unread') : null);
			row.addEventListener('click', () => open(p.id, p));
			// Delete asks first; Backspace, easy to press by mistake, does nothing here.
			row.addEventListener('keydown', (e) => {
				if (e.key === 'Delete') { e.preventDefault(); deleteConversation(p); }
				else if (e.key === 'ContextMenu' || (e.shiftKey && e.key === 'F10')) { e.preventDefault(); convMenu(c); }
			});
			const wrap = h('div', { class: 'dm-conv-wrap' }, row,
				withKey(iconButton('trash', 'Delete conversation with ' + (p.username || 'Player'), () => deleteConversation(p), { class: 'dm-conv-del' }), 'del-' + key(p.id)));
			wrap.addEventListener('contextmenu', (e) => {
				e.preventDefault();
				convMenu(c);
			});
			return wrap;
		});
		if (inboxFresh) stagger(rows, 32);
		inboxFresh = false;
		replace(list,
			inboxError ? h('div', { class: 'banner warn small' }, icon(inboxError.error && inboxError.error.code === 'network' ? 'offline' : 'alert'),
				h('span', null, "Couldn't check for new messages.")) : null,
			rows.length ? rows : h('div', { class: 'list-empty' },
				h('p', null, 'No messages yet.'),
				button('Message a Friend', () => startPicking(), { kind: 'primary small', icon: 'pencil' })),
			(older.list.length ? older.more : inbox.has_more) ? withKey(button(older.busy ? 'Loading…' : 'Show Older Conversations', () => loadOlderInbox(),
				{ kind: 'quiet small dm-older-inbox', disabled: older.busy }), 'older-inbox') : null,
			blocked.length ? h('div', { class: 'dm-section' }, 'Blocked') : null,
			blocked.map((p) => h('div', { class: 'dm-conv blocked' },
				avatar(p.pfp, 'md'),
				h('div', { class: 'main' }, h('div', { class: 'name' }, p.username || 'Player')),
				withKey(button('Unblock', (e) => setBlocked(p, false, e.currentTarget), { kind: 'small' }), 'unblock-' + key(p.id)))));
		refocus(list, fk);
	}

	// An inbox row's menu: open it, mark it read, mute it, or delete it (asked first).
	function convMenu(c) {
		const p = c.with || {};
		app.contextMenu([
			{ id: 'open', label: 'Open' },
			...(Number(c.unread) > 0 ? [{ id: 'read', label: 'Mark as Read' }] : []),
			{ type: 'separator' },
			...(c.muted ? [{ id: 'mute:0', label: 'Unmute' }]
				: MUTES.map(([label, length]) => ({ id: 'mute:' + length, label: 'Mute ' + label.charAt(0).toLowerCase() + label.slice(1) }))),
			{ type: 'separator' },
			{ id: 'delete', label: 'Delete Conversation…' }
		], (choice) => {
			if (choice === 'open') open(p.id, p);
			if (choice === 'read') markConversationRead(c);
			if (choice === 'delete') deleteConversation(p);
			if (String(choice).startsWith('mute:')) muteConversation(p, String(choice).slice(5));
		});
	}

	// Everything they sent marked read, from the inbox.
	async function markConversationRead(c) {
		const p = c.with || {};
		const result = await window.native.data.act('readMessages', { id: p.id });
		if (destroyed) return;
		if (!result.ok) {
			app.toast((result.error && result.error.message) || "Couldn't mark that read.", 'error');
			return;
		}
		c.unread = 0;
		if (current && current.id === key(p.id)) for (const m of current.messages) if (!m.from_me) m.read = true;
		if (result.data && Number.isInteger(result.data.unread)) {
			if (inbox) inbox.unread = result.data.unread;
			app.setUnreadMessages(result.data.unread);
		}
		if (!picking && !searching) drawInbox();
	}

	// What this player shares while messaging: Seen (read receipts) and the typing dots. Turned off,
	// nobody sees that from them, and they don't see it from others.
	function settingsMenu() {
		const now = (inbox && inbox.settings) || { read_receipts: true, typing: true };
		const receipts = now.read_receipts !== false;
		const typing = now.typing !== false;
		app.contextMenu([
			{ id: 'receipts', label: 'Read Receipts: ' + (receipts ? 'On (Turn Off)' : 'Off (Turn On)') },
			{ id: 'typing', label: 'Typing Indicator: ' + (typing ? 'On (Turn Off)' : 'Off (Turn On)') },
			{ type: 'separator' },
			{ id: 'recovery', label: 'Message Recovery…' },
			{ id: 'history', label: 'Get History on This Computer…' },
			{ id: 'send', label: 'Send History to a New Device…' }
		], async (choice) => {
			if (choice === 'recovery') return recoverySettings();
			if (choice === 'history') return getHistory();
			if (choice === 'send') return sendHistory();
			const fields = choice === 'receipts' ? { readReceipts: !receipts } : choice === 'typing' ? { typing: !typing } : null;
			if (!fields) return;
			const result = await window.native.data.act('messageSettings', fields);
			if (destroyed) return;
			if (!result.ok || !result.data || !result.data.settings) {
				app.toast(result.error && result.error.message === 'Unknown action.' ? 'Update Empanadas.io to change message settings.'
					: (result.error && result.error.message) || "Couldn't change that.", 'error');
				return;
			}
			if (inbox) inbox.settings = result.data.settings;
			app.toast(choice === 'receipts'
				? (result.data.settings.read_receipts ? 'Read receipts are on.' : 'Read receipts are off. Nobody sees when you\'ve read theirs, and you don\'t see when they\'ve read yours.')
				: (result.data.settings.typing ? 'The typing indicator is on.' : 'The typing indicator is off. Nobody sees when you\'re typing, and you don\'t see when they are.'), 'success');
		});
	}

	// --- Encrypted history on a new device ------------------------------------------------
	// A device of this player's that can open a message seals its key again for another of theirs
	// (lib/api.js historyStep): another device sends it, once the player types the code this one
	// shows, or the Message Recovery key does, unlocked with their PIN. The main process does the
	// sealing; this only asks and shows how far it has got.

	const RECOVERY_TRIES = 10;
	const PIN_MIN = 4;
	const PIN_SUGGESTED = 6;
	let historyBusy = false;
	let historyHintSeen = false;
	const errorText = (result, fallback) => (result && result.error && result.error.message === 'Unknown action.'
		? 'Update Empanadas.io to move your message history.' : (result && result.error && result.error.message) || fallback);
	const countText = (n) => (n === 1 ? '1 message' : n.toLocaleString() + ' messages');
	const digits = (text) => String(text || '').replace(/[\s-]/g, '');

	// A sheet that says how far something has got, with a way out while it waits.
	function sheet(title, message, { cancel = null, code = null, qr = null, body = null } = {}) {
		const root = document.getElementById('modal-root');
		const text = h('p', null, message);
		let onCancel = null;
		const onKey = (e) => { if (e.key === 'Escape' && cancel) { e.preventDefault(); e.stopPropagation(); if (onCancel) onCancel(); } };
		document.addEventListener('keydown', onKey, true);
		replace(root, h('div', { class: 'modal-backdrop' },
			h('div', { class: 'modal', role: 'dialog', 'aria-modal': 'true', 'aria-label': title },
				h('h2', null, title),
				qr ? h('div', { class: 'dm-pair-qr' }, qr) : null,
				body,
				code ? h('p', { class: 'dm-pair-code' }, code) : null,
				h('p', { role: 'status' }, text),
				cancel ? h('div', { class: 'actions' }, button(cancel, () => { if (onCancel) onCancel(); })) : null)));
		return {
			set(more) { text.textContent = more; },
			onCancel(fn) { onCancel = fn; },
			close() { document.removeEventListener('keydown', onKey, true); replace(root); }
		};
	}

	// Asks the main process for batches until the job is done.
	async function runHistory(title, verb) {
		const s = sheet(title, 'Starting…');
		try {
			for (let i = 0; i < 2000; i++) {
				const result = await window.native.data.act('historyStep', {});
				if (!result.ok) {
					if (result.error && result.error.code === 'rate_limited') { s.set('Waiting a moment…'); await new Promise((r) => setTimeout(r, 20000)); continue; }
					s.close();
					app.toast(errorText(result, "Couldn't finish that. Try again."), 'error');
					return null;
				}
				const step = result.data || {};
				s.set(verb + ' ' + countText(step.granted || 0) + '…');
				if (step.done) { s.close(); return step; }
			}
		} catch (err) { /* below */ }
		s.close();
		return null;
	}

	async function askNewPin(changing) {
		const pin = await app.confirm({
			title: changing ? 'Change Recovery PIN' : 'Turn on Message Recovery',
			message: changing ? "This makes a new backup from the messages this computer can read. Anything only your other devices could read isn't in it."
				: 'Your encrypted messages are backed up, locked with a PIN only you know, so a new device can read them. After ' + RECOVERY_TRIES + ' wrong PINs the backup is deleted.',
			confirm: 'Next', input: { placeholder: 'New PIN (' + PIN_MIN + ' or more digits)', type: 'password', inputmode: 'numeric' }
		});
		if (pin === null) return null;
		if (!new RegExp('^[0-9]{' + PIN_MIN + ',32}$').test(digits(pin))) { app.toast('Use ' + PIN_MIN + ' or more digits.', 'error'); return null; }
		const again = await app.confirm({ title: 'Confirm your PIN', message: 'Type it once more.', confirm: changing ? 'Change PIN' : 'Turn On',
			input: { placeholder: 'Confirm PIN', type: 'password', inputmode: 'numeric' } });
		if (again === null) return null;
		if (digits(again) !== digits(pin)) { app.toast("The PINs don't match.", 'error'); return null; }
		if (digits(pin).length < PIN_SUGGESTED && !(await app.confirm({ title: 'Use a ' + digits(pin).length + '-digit PIN?',
			message: 'Short PINs are easier to guess. Your PIN only gets ' + RECOVERY_TRIES + ' tries, but if our servers were ever broken into, a PIN under ' + PIN_SUGGESTED + ' digits could be guessed. Longer is safer.',
			confirm: 'Use It Anyway', danger: true }))) return null;
		return digits(pin);
	}

	async function recoverySettings() {
		if (historyBusy) return;
		const state = await window.native.data.act('recoveryState', {});
		if (destroyed) return;
		if (!state.ok || !state.data) { app.toast(errorText(state, "Couldn't check Message Recovery."), 'error'); return; }
		if (!state.data.available) { app.toast("Message Recovery isn't available right now.", 'error'); return; }
		let changing = false;
		if (state.data.set) {
			const choice = await app.confirm({ title: 'Message Recovery is on',
				message: 'Your encrypted messages are backed up under your Recovery PIN, so a new device can read them. After ' + RECOVERY_TRIES + ' wrong PINs the backup is deleted.',
				confirm: 'Change PIN', cancel: 'Close', other: 'Turn Off', otherDanger: true });
			if (choice === 'other') {
				if (!(await app.confirm({ title: 'Turn off Message Recovery?', message: 'The backup is deleted. A new device will only be able to get your history from a device you still have.', confirm: 'Turn Off', danger: true }))) return;
				const off = await window.native.data.act('recoveryOff', {});
				app.toast(off.ok ? 'Message Recovery is off.' : errorText(off, "Couldn't turn it off."), off.ok ? 'success' : 'error');
				return;
			}
			if (choice !== true) return;
			changing = true;
		}
		const pin = await askNewPin(changing);
		if (!pin || destroyed) return;
		historyBusy = true;
		try {
			const s = sheet('Backing up…', 'Locking the backup with your PIN…');
			const made = await window.native.data.act('setUpRecovery', { pin });
			s.close();
			if (!made.ok) { app.toast(errorText(made, "Couldn't turn on Message Recovery."), 'error'); return; }
			const done = await runHistory('Backing up…', 'Backed up');
			if (done) await app.confirm({ title: 'Message Recovery is on', cancel: 'Close', confirm: 'OK',
				message: (done.granted ? countText(done.granted) + ' backed up. ' : '') + "New messages are backed up as they arrive. Keep your PIN somewhere safe: we can't reset it." });
		} finally {
			historyBusy = false;
		}
	}

	// This computer can read more now: what it kept sealed goes, and everything is fetched again.
	async function afterReceived(done) {
		if (!done) await window.native.data.act('historyReceived', {});
		await app.confirm({ title: 'History unlocked', cancel: 'Close', confirm: 'OK',
			message: done ? countText(done.granted) + ' can be read here now.' + (done.unopenable ? ' ' + countText(done.unopenable) + " were sent before your backup had them, and can't be." : '')
				: 'Your other device sent this computer your message history.' });
		if (destroyed) return;
		historyHintSeen = true;
		loadInbox();
		if (current) open(current.raw, current.with);
	}

	async function getHistory() {
		if (historyBusy) return;
		const state = await window.native.data.act('recoveryState', {});
		if (destroyed) return;
		if (!state.ok) { app.toast(errorText(state, "Couldn't check your message history."), 'error'); return; }
		const pinOk = !!(state.data && state.data.available && state.data.set);
		const choice = await app.confirm({ title: 'Get your message history',
			message: 'Encrypted messages sent before this computer had a key can be sealed again for it, ' + (pinOk ? 'with your Recovery PIN or ' : '') + 'from another device of yours that can read them.',
			confirm: 'Use Another Device', other: pinOk ? 'Use Recovery PIN' : null });
		if (choice === 'other') return restoreWithPin(state.data);
		if (choice === true) return pairThisComputer();
	}

	async function restoreWithPin(state) {
		let left = state.attempts_left;
		for (;;) {
			const pin = await app.confirm({ title: 'Enter your Recovery PIN', confirm: 'Unlock',
				message: Number.isInteger(left) && left < RECOVERY_TRIES ? (left === 1 ? '1 try' : left + ' tries') + ' left before the backup is deleted.' : 'The PIN you chose when you turned on Message Recovery.',
				input: { placeholder: 'Recovery PIN', type: 'password', inputmode: 'numeric' } });
			if (pin === null || destroyed) return;
			historyBusy = true;
			const s = sheet('Unlocking…', 'Checking your PIN…');
			const opened = await window.native.data.act('openRecovery', { pin: digits(pin) });
			s.close();
			historyBusy = false;
			if (opened.ok) break;
			const code = opened.error && opened.error.code;
			if (code === 'locked') {
				await app.confirm({ title: 'Backup deleted', cancel: 'Close', confirm: 'OK',
					message: 'That was the last try, so the backup is gone. You can still get your history from another device of yours, and turn Message Recovery on again.' });
				return;
			}
			if (code === 'wrong_pin') { left = opened.error.attemptsLeft; app.toast("That's not your Recovery PIN.", 'error'); continue; }
			app.toast(errorText(opened, "Couldn't unlock your messages."), 'error');
			return;
		}
		historyBusy = true;
		try {
			const done = await runHistory('Recovering…', 'Unlocked');
			if (done) await afterReceived(done);
		} finally {
			historyBusy = false;
		}
	}

	async function pairThisComputer() {
		const asked = await window.native.data.act('pairRequest', {});
		if (destroyed) return;
		if (!asked.ok || !asked.data) { app.toast(errorText(asked, "Couldn't ask for your history."), 'error'); return; }
		const until = Date.now() + (asked.data.seconds || 900) * 1000;
		let qr = null;
		try { qr = qrCanvas(asked.data.link || PAIR_LINK + digits(asked.data.code), 180); } catch (err) { /* the code is enough */ }
		const s = sheet(qr ? 'Scan or type this code on your other device' : 'Type this code on your other device',
			'On a device that can read your messages, open Messages, then Message Settings, then Send History to a New Device.', { cancel: 'Cancel', code: asked.data.code, qr });
		let stopped = false;
		s.onCancel(() => { stopped = true; });
		let state = 'waiting';
		while (!stopped && !destroyed && Date.now() < until) {
			await new Promise((r) => setTimeout(r, 3000));
			if (stopped || destroyed) break;
			const now = await window.native.data.act('pairState', {});
			if (now.ok && now.data && now.data.state !== 'waiting') { state = now.data.state; break; }
		}
		s.close();
		window.native.data.act('pairCancel', {});
		if (state === 'done') {
			await afterReceived(null);
			return;
		}
		if (!stopped && !destroyed) app.toast('That code expired. Try again.', 'error');
	}

	// The camera, until it sees a pairing QR code: the code, or null.
	async function scanPairCode() {
		let stream;
		try {
			stream = await navigator.mediaDevices.getUserMedia({ video: true, audio: false });
		} catch (err) {
			app.toast(err && err.name === 'NotAllowedError' ? 'Allow Empanadas.io to use the camera to scan the code, or type it instead.' : "Couldn't use the camera. Type the code instead.", 'error');
			return null;
		}
		const video = h('video', { class: 'dm-scan-video', autoplay: true, playsinline: true, 'aria-label': 'Camera' });
		video.muted = true;
		video.srcObject = stream;
		return new Promise((resolve) => {
			let scanner = null, done = false;
			const s = sheet('Scan the QR code', 'Point your camera at the QR code your new device shows.', { cancel: 'Cancel', body: video });
			const finish = (text) => {
				if (done) return;
				done = true;
				if (scanner) scanner.stop();
				for (const track of stream.getTracks()) track.stop();
				s.close();
				resolve(text ? pairCodeFrom(text) : null);
			};
			s.onCancel(() => finish(null));
			video.play().catch(() => {});
			startScan(video, (text) => !!pairCodeFrom(text), finish).then((started) => {
				scanner = started;
				if (done) started.stop();
			}, () => { finish(null); app.toast("Couldn't scan here. Type the code instead.", 'error'); });
		});
	}

	async function sendHistory() {
		if (historyBusy) return;
		const scan = await canScan();
		if (destroyed) return;
		let code = await app.confirm({ title: 'Send history to a new device', confirm: 'Next',
			message: 'On your new device, choose Get History, then Use Another Device. ' + (scan ? 'Scan the QR code it shows, or type its code.' : 'Type the code it shows.'),
			input: { placeholder: 'XXXXX-XXXXX' }, other: scan ? 'Scan QR Code' : null });
		if (code === 'other') code = await scanPairCode();
		if (code === null || destroyed) return;
		const found = await window.native.data.act('pairFind', { code });
		if (destroyed) return;
		if (!found.ok || !found.data) { app.toast(errorText(found, "Couldn't find that device."), 'error'); return; }
		const label = found.data.label || 'this device';
		if (!(await app.confirm({ title: 'Send your history to ' + label + '?', confirm: 'Send History',
			message: "It will be able to read every encrypted message this computer can. Only do this for a device that's yours." }))) {
			window.native.data.act('cancelHistory', {});
			return;
		}
		historyBusy = true;
		try {
			const done = await runHistory('Sending…', 'Sent');
			if (done) app.toast(countText(done.granted) + ' can be read on ' + label + ' now.', 'success');
		} finally {
			historyBusy = false;
		}
	}


	// --- New message: one of your friends ---------------------------------------

	async function startPicking() {
		const field = h('input', { class: 'field', type: 'search', placeholder: 'Search friends and players', 'aria-label': 'Search friends and players', spellcheck: 'false', autocomplete: 'off' });
		const results = h('div', { class: 'dm-results' }, skeleton(4, 36));
		const wrap = h('div', { class: 'search-field' }, icon('search'), field);
		if (searchField) { searchField.value = ''; searchField.parentNode.hidden = true; }
		if (searching) { clearTimeout(searching.timer); clearTimeout(searching.retry); searching.wrap.classList.remove('busy'); searching = null; }
		picking = { friends: null, field, wrap, results, others: [], searched: '', timer: null, seq: 0, shown: '' };
		newButton.hidden = true;
		replace(list, h('div', { class: 'dm-picker' }, wrap,
			button('Cancel', () => stopPicking(), { kind: 'quiet small' })), results);
		field.addEventListener('input', () => {
			drawFriends();
			clearTimeout(picking.timer);
			picking.timer = setTimeout(searchPlayers, 300);
		});
		field.addEventListener('keydown', (e) => {
			if (e.key === 'Escape') { e.stopPropagation(); stopPicking(); }
		});
		field.focus();
		await load('profile', {}, (result) => {
			if (!picking || !result || !result.data) {
				if (picking && result && !result.data) replace(results, errorState(result, () => startPicking()));
				return;
			}
			const all = result.data.friends && Array.isArray(result.data.friends.list) ? result.data.friends.list : [];
			picking.friends = all.filter((f) => f.relation === 'friends')
				.sort((a, b) => String(a.username).localeCompare(String(b.username)));
			drawFriends();
		});
	}

	// Players with a public profile who aren't friends, after the friends.
	// Only friends can be messaged, so they open the profile.
	async function searchPlayers() {
		if (!picking) return;
		const p = picking;
		const q = p.field.value.trim();
		const seq = ++p.seq;
		if (q.length < 2) {
			p.others = [];
			p.failed = false;
			p.searched = q.toLowerCase();
			p.wrap.classList.remove('busy');
			drawFriends();
			return;
		}
		p.wrap.classList.add('busy');
		const result = await window.native.data.load('search', { q });
		if (picking !== p || seq !== p.seq) return;
		p.wrap.classList.remove('busy');
		const ids = new Set((p.friends || []).map((f) => key(f.id)));
		p.failed = !result.ok;
		p.others = (result.ok && Array.isArray(result.data.results) ? result.data.results : [])
			.filter((r) => !r.private && r.relation !== 'self' && r.relation !== 'friends' && !ids.has(key(r.id)));
		p.searched = q.toLowerCase();
		drawFriends();
	}

	function friendRow(f, q) {
		const row = h('button', { type: 'button', class: 'dm-conv' },
			avatar(f.pfp, 'md', f.state ? presenceOf(f.state) : null),
			h('div', { class: 'main' }, h('div', { class: 'name' }, highlight(f.username, q)), f.label ? h('div', { class: 'preview' }, f.label) : null));
		row.addEventListener('click', () => { stopPicking(); open(f.id, f); });
		return row;
	}

	function otherRow(p, q) {
		const note = p.relation === 'outgoing' ? 'Friend request sent' : p.relation === 'incoming' ? 'Wants to be friends' : 'Not a friend yet · View profile';
		const row = h('button', { type: 'button', class: 'dm-conv' },
			avatar(p.pfp, 'md'),
			h('div', { class: 'main' }, h('div', { class: 'name' }, highlight(p.username, q)), h('div', { class: 'preview' }, note)));
		row.addEventListener('click', () => { stopPicking(); app.navigate({ screen: 'profile', id: p.id }); });
		return row;
	}

	function drawFriends() {
		if (!picking || !picking.friends) return;
		const q = picking.field.value.trim().toLowerCase();
		const shown = picking.friends.filter((f) => !q || String(f.username).toLowerCase().includes(q));
		const others = picking.searched === q ? picking.others : [];
		// Rows come in again only when what they are changes, not on every key.
		const sig = shown.map((f) => f.id).concat(['|'], others.map((o) => o.id)).join(',');
		const again = sig !== picking.shown;
		picking.shown = sig;
		const rows = (list) => again ? stagger(list, 22, 8) : list;
		if (others.length) {
			replace(picking.results, rows([...shown.map((f) => friendRow(f, q)), h('div', { class: 'dm-section' }, 'Other Players'), ...others.map((o) => otherRow(o, q))]));
			return;
		}
		if (!picking.friends.length && !q) {
			replace(picking.results, h('div', { class: 'list-empty' },
				h('p', null, 'Once you have friends, you can message them here.'),
				button('Find Friends', () => app.navigate({ screen: 'friends', search: true }), { kind: 'primary small', icon: 'search' })));
			return;
		}
		replace(picking.results, shown.length ? rows(shown.map((f) => friendRow(f, q)))
			: picking.searched === q
				? picking.failed
					? h('div', { class: 'list-empty dm-nobody' }, icon('offline'), h('div', null, "Couldn't search for players. Check your connection and try again."))
					: h('div', { class: 'list-empty dm-nobody' }, icon('search'), h('div', null, 'Nobody by that name.'))
				: h('div', { class: 'list-empty dm-searching' }, h('span', { class: 'dm-dots', 'aria-hidden': 'true' }, h('i'), h('i'), h('i')), h('div', null, 'Searching')));
	}

	function stopPicking() {
		if (picking) clearTimeout(picking.timer);
		if (picking) inboxFresh = true;
		picking = null;
		newButton.hidden = false;
		if (searchField) searchField.parentNode.hidden = false;
		drawInbox();
	}

	// --- A conversation -------------------------------------------------------

	function placeholder() {
		replace(main, bubbles(), h('div', { class: 'empty-state dm-empty' },
			h('div', { class: 'dm-empty-icon' }, icon('message')),
			h('h2', null, 'Your Messages'),
			h('p', null, 'Pick a conversation, or start one with a friend.'),
			h('div', { class: 'actions' }, button('New Message', () => startPicking(), { kind: 'primary', icon: 'pencil' }))));
	}

	async function open(id, preview) {
		stopThreadPoll();
		stopTyping(current);
		const convo = {
			id: key(id), raw: String(id), with: preview || null, messages: [], pending: [], hasMore: false, hasNewer: false, seenUpTo: 0,
			canMessage: false, reason: null, blocked: false, loaded: false, error: null, since: 0, editing: null,
			e2ee: { on: false, by: null }, drawn: new Map(), seenShown: 0, landed: new Set(), sending: Promise.resolve(), newDevices: null,
			replying: null, typing: false, typingSent: 0, seenAt: null, reacted: new Map()
		};
		current = convo;
		popover = null;
		const head = h('header', { class: 'dm-head' });
		const scroller = h('div', { class: 'dm-scroll selectable' });
		const footer = h('div', { class: 'dm-foot' });
		const pillText = h('span', null, 'New Message');
		const pill = h('button', { type: 'button', class: 'dm-pill', hidden: true }, pillText, icon('back'));
		const hidePill = () => { pill.hidden = true; convo.pillCount = 0; };
		pill.addEventListener('click', () => { hidePill(); scroller.scrollTo({ top: scroller.scrollHeight, behavior: calm() ? 'auto' : 'smooth' }); });
		scroller.addEventListener('scroll', () => {
			if (scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight < 60 && !pill.hidden) hidePill();
			closePopover();
		}, { passive: true });
		const offline = h('div', { class: 'banner warn small dm-offline', role: 'status', hidden: true }, icon('offline'),
			h('span', null, "Couldn't reach Empanadas.io. Showing what's saved on this computer."));
		Object.assign(convo, { head, scroller, footer, pill, pillText, offline, footerMode: null, field: null });
		const thread = h('div', { class: 'dm-thread' }, head, offline, scroller, h('div', { class: 'dm-dock' }, pill, footer));
		replace(main, thread);
		drawThread(true);
		if (!picking) drawInbox();
		await keptReady();
		if (destroyed || current !== convo) return;

		// What this computer kept of it first, at once and offline; the site's newest page then replaces it.
		const kept = await window.native.data.cached('messages', { id: convo.raw });
		if (destroyed || current !== convo) return;
		if (kept && kept.ok && kept.data) {
			convo.loaded = true;
			convo.cached = true;
			apply(kept.data, false);
			for (const m of convo.messages) convo.drawn.set(mkey(m), version(m));
			drawThread(true);
			startThreadPoll();
		}
		await fetchThread(convo, () => open(id, preview));
	}

	// The newest page from the site. Showing what was kept, a failure leaves it up and the
	// next poll asks again.
	async function fetchThread(convo, retry) {
		if (convo.fetching) return;
		convo.fetching = true;
		const result = await window.native.data.load('messages', { id: convo.raw });
		convo.fetching = false;
		if (destroyed || current !== convo) return;
		if (!result.ok) {
			if (convo.cached) {
				setOffline(convo, true);
				return;
			}
			convo.error = result;
			replace(main, errorState(result, retry));
			return;
		}
		convo.loaded = true;
		const kept = convo.cached ? convo.messages : null;
		const keptMore = convo.hasMore;
		convo.cached = false;
		setOffline(convo, false);
		apply(result.data, false);
		// Earlier ones read from this computer while offline stay, when the newest page meets them.
		const fresh = convo.messages;
		if (kept && kept.length && fresh.length && kept[0].id < fresh[0].id && fresh[0].id <= kept[kept.length - 1].id) {
			convo.messages = kept.filter((m) => m.id < fresh[0].id).concat(fresh);
			convo.hasMore = keptMore;
		}
		// What didn't go last time is tried again, in order and under the same nonce (so the site
		// keeps it once); one written more than STALE_UNSENT ago waits to be sent by hand.
		const stale = Date.now() / 1000 - STALE_UNSENT;
		const waiting = unsentFor(convo.id).filter((m) => !convo.pending.some((p) => p.nonce === m.nonce))
			.map((m) => m.refused
				? { id: 0, nonce: m.nonce, from_me: true, text: m.text, sent: m.sent, state: 'failed', error: reasonText(m.refused, convo.with && convo.with.username), stale: true, refused: m.refused, reply_to: m.reply_to || null }
				: (m.sent || 0) < stale
				? { id: 0, nonce: m.nonce, from_me: true, text: m.text, sent: m.sent, state: 'failed', error: 'Not sent yet.', stale: true, reply_to: m.reply_to || null }
				: { id: 0, nonce: m.nonce, from_me: true, text: m.text, sent: m.sent, state: 'pending', reply_to: m.reply_to || null });
		convo.pending = convo.pending.concat(waiting);
		// Where what they sent since you last looked starts, marked until you leave.
		if (convo.unreadFrom === undefined) {
			const firstUnread = convo.messages.find((m) => !m.from_me && !m.read && !m.kind && !m.deleted);
			convo.unreadFrom = firstUnread ? firstUnread.id : 0;
		}
		// Opening: to the newest. Caught up later by a poll (back online): where the reader is.
		drawThread(!!retry);
		if (retry) revealUnread(convo);
		markRead();
		startThreadPoll();
		if (convo.e2ee.on && convo.plainLeft > 0) sealHistory(convo);
		for (const m of waiting) if (m.state === 'pending') deliver(m);
		if (retry && convo.field) convo.field.focus();
	}

	// Opened with more unread than fit: from the first of them.
	function revealUnread(convo) {
		const box = convo.scroller;
		const line = box.querySelector('.dm-unread-line');
		if (!line) return;
		const top = line.getBoundingClientRect().top - box.getBoundingClientRect().top + box.scrollTop;
		if (top < box.scrollTop) box.scrollTop = Math.max(0, top - 12);
	}

	function apply(data, appendOnly) {
		noteOwner(data);
		current.with = data.with || current.with;
		current.canMessage = !!data.can_message;
		current.reason = data.reason || null;
		current.blocked = !!data.blocked;
		current.seenUpTo = Number(data.seen_up_to) || 0;
		current.seenAt = Number(data.seen_at) || null;
		current.typing = !!data.typing;
		if (Array.isArray(data.reactions) && data.reactions.length) reactions = data.reactions;
		if (data.e2ee) current.e2ee = data.e2ee;
		if ('muted' in data) current.muted = data.muted || null;
		if (typeof data.plain_left === 'number') current.plainLeft = data.plain_left;
		if (data.new_devices) {
			if (!current.newDevices) say('A new device can read new messages in this conversation. Check the note at the top.');
			current.newDevices = data.new_devices;
		}
		if (data.known_devices && Array.isArray(data.known_devices.mine) && Array.isArray(data.known_devices.theirs)) current.known = data.known_devices;
		if (typeof data.now === 'number') {
			current.since = data.now;
			skew = data.now - Date.now() / 1000;
		}
		for (const m of Array.isArray(data.changed) ? data.changed : []) replaceMessage(m);
		const incoming = Array.isArray(data.messages) ? data.messages : [];
		if (appendOnly) {
			const have = new Set(current.messages.map((m) => m.id));
			for (const m of incoming) if (!have.has(m.id)) current.messages.push(m);
			// A poll and a send can cross: by id, as the site stored them.
			current.messages.sort((a, b) => a.id - b.id);
		} else {
			current.messages = incoming;
			current.hasMore = !!data.has_more;
		}
		// Newer ones the site has that aren't here: below a jump back (around=), or a poll past its most.
		if (!appendOnly || data.has_newer !== undefined) current.hasNewer = !!data.has_newer;
	}

	// An edit or delete, from here or the other side.
	function replaceMessage(m) {
		const at = current.messages.findIndex((x) => x.id === m.id);
		if (at >= 0) current.messages[at] = m;
		if (m.deleted && current.editing && current.editing.id === m.id) stopEditing();
	}

	function drawThread(toEnd) {
		drawHead();
		drawFooter();
		drawMessages(toEnd);
	}

	function drawHead() {
		const p = current.with || {};
		const openProfile = () => app.navigate({ screen: 'profile', id: p.id || current.raw });
		const who = h('button', { type: 'button', class: 'dm-who', title: 'View profile' },
			p.pfp ? avatar(p.pfp, null, p.state ? presenceOf(p.state) : null) : null,
			h('div', { class: 'main' },
				h('div', { class: 'name' }, p.username || '…', mutedIcon(current.muted)),
				current.typing ? h('div', { class: 'sub' }, 'typing\u2026') : p.label ? h('div', { class: 'sub' }, p.label) : null));
		who.addEventListener('click', openProfile);
		// Only while they can message each other: neither changes it for the other after that.
		const lock = current.loaded && current.canMessage ? button(current.e2ee.on ? 'Encrypted' : 'Encrypt', () => setEncrypted(!current.e2ee.on),
			{ kind: 'small' + (current.e2ee.on ? ' primary' : ''), icon: current.e2ee.on ? 'lock' : 'unlock',
				title: current.e2ee.on ? 'End-to-end encryption is on. Turn it off' : 'Turn on end-to-end encryption' }) : null;
		const more = current.loaded ? iconButton('more', 'More', () => app.contextMenu([
			{ id: 'profile', label: 'View Profile' },
			...(current.canMessage ? [{ id: 'e2ee', label: current.e2ee.on ? 'Turn Off End-to-End Encryption…' : 'Turn On End-to-End Encryption…' }] : []),
			{ type: 'separator' },
			...(current.muted ? [{ id: 'mute:0', label: 'Unmute' }]
				: MUTES.map(([label, length]) => ({ id: 'mute:' + length, label: 'Mute ' + label.charAt(0).toLowerCase() + label.slice(1) }))),
			{ type: 'separator' },
			{ id: 'delete', label: 'Delete Conversation…' },
			{ id: 'block', label: current.blocked ? 'Unblock ' + p.username : 'Block ' + p.username + '…' }
		], (choice) => {
			if (choice === 'delete') deleteConversation(current.with || { id: current.raw, username: p.username });
			if (choice === 'profile') openProfile();
			if (choice === 'e2ee') setEncrypted(!current.e2ee.on);
			if (choice === 'block') setBlocked(current.with, !current.blocked);
			if (String(choice).startsWith('mute:')) muteConversation(current.with || { id: current.raw }, String(choice).slice(5));
		})) : null;
		replace(current.head, who, h('div', { class: 'spacer' }), lock, more);
	}

	function drawMessages(toEnd) {
		const box = current.scroller;
		const fk = focusKeyIn(box);
		const nearEnd = box.scrollHeight - box.scrollTop - box.clientHeight < 80;
		const kept = box.scrollTop;
		const rows = [];
		if (current.hasMore) rows.push(h('div', { class: 'dm-older' }, withKey(button('Load Earlier Messages', loadOlder, { kind: 'small' }), 'older')));
		let previous = null;
		const all = current.messages.concat(current.pending);
		if (current.loaded && current.e2ee.on) {
			const name = (current.with && current.with.username) || 'they';
			rows.push(h('div', { class: 'dm-lock' }, icon('lock'), 'End-to-end encryption is on'
				+ (current.e2ee.by === 'me' ? ' (you turned it on)' : current.e2ee.by === 'them' ? ' (' + name + ' turned it on)' : '')
				+ '. New messages can only be read by you and ' + name + '.'
				+ (current.plainLeft > 0 ? ' Encrypting earlier messages (' + current.plainLeft.toLocaleString() + ' left)\u2026' : '')));
			// The site hands out the keys: a device that appears is said, not taken without a word.
			if (current.newDevices) {
				const n = current.newDevices;
				const mine = n.mine ? (n.mine === 1 ? 'a new device of yours' : n.mine + ' new devices of yours') + ' can read new messages here' : '';
				const said = n.theirs ? name + (n.theirs === 1 ? ' has a new device' : ' has ' + n.theirs + ' new devices') + (mine ? ', and ' + mine : '')
					: mine.charAt(0).toUpperCase() + mine.slice(1);
				const recovery = [n.theirsRecovery ? name + ' turned on Message Recovery' : '', n.mineRecovery ? 'Message Recovery was turned on for your account' : ''].filter(Boolean).join(', and ');
				const count = (n.theirs || 0) + (n.mine || 0);
				const gotIt = h('button', { type: 'button', class: 'link', 'data-fk': 'devices-ok' }, 'Got It');
				gotIt.addEventListener('click', () => { current.newDevices = null; drawMessages(false); });
				rows.push(h('div', { class: 'dm-devices' }, icon('lock'),
					(count ? said + '. New messages are encrypted for ' + (count === 1 ? 'it' : 'them') + ' too. ' : '')
					+ (recovery ? recovery + ': new messages are also backed up, locked with a PIN. ' : '')
					+ "If that's unexpected, check with " + name + ' before sending anything private. ', gotIt));
			}
			if (!historyHintSeen && all.some((m) => m.sealed && !m.deleted)) {
				const get = h('button', { type: 'button', class: 'link', 'data-fk': 'history-get' }, 'Get History');
				get.addEventListener('click', () => getHistory());
				const later = h('button', { type: 'button', class: 'link', 'data-fk': 'history-later' }, 'Not Now');
				later.addEventListener('click', () => { historyHintSeen = true; drawMessages(false); });
				rows.push(h('div', { class: 'dm-devices' }, icon('lock'),
					'Some messages were sent before this computer could read them. Another device of yours, or your Recovery PIN, can unlock them. ', get, ' ', later));
			}
		}
		let nextExpiry = Infinity;
		const first = !current.primed;
		const cascadeFrom = all.length - 14;
		let arrivedTheirs = false;
		let arrivedMine = false;
		let arrivedCount = 0;
		const drawn = new Map();
		const motion = (m, i, el) => {
			const k = mkey(m);
			const was = current.drawn.get(k);
			drawn.set(k, version(m));
			if (first) {
				if (i >= cascadeFrom) {
					el.classList.add('dm-enter');
					el.style.setProperty('--d', (i - Math.max(0, cascadeFrom)) * 24 + 'ms');
				}
			} else if (was === undefined) {
				el.classList.add(m.from_me ? 'arrive-me' : 'arrive-them');
				if (m.from_me) arrivedMine = true;
				else {
					arrivedTheirs = true;
					if (!m.kind) arrivedCount++;
				}
			} else if (was !== version(m)) {
				el.classList.add(m.deleted ? 'poof' : 'changed');
			}
		};
		// Messages from the same player close together are drawn as one group.
		const joins = (a, b) => !!(a && b && !a.kind && !b.kind && !!a.from_me === !!b.from_me && a.sent && b.sent && b.sent - a.sent < 120
			&& sameDay(a.sent, b.sent) && !a.edited && !a.deleted && !b.deleted && a.state !== 'failed' && !b.reply_to
			&& !(a.reactions && (a.reactions.mine || a.reactions.theirs)) && !(b.id && b.id === current.unreadFrom));
		let i = -1;
		for (const m of all) {
			i++;
			if (m.sent && (!previous || !previous.sent || !sameDay(previous.sent, m.sent))) {
				rows.push(h('div', { class: 'dm-day', role: 'separator', title: stamp(m.sent) }, h('span', null, dayLabel(m.sent))));
			} else if (m.sent && previous && previous.sent && m.sent - previous.sent > GAP) {
				rows.push(h('div', { class: 'dm-gap', title: stamp(m.sent) }, clockTime(m.sent)));
			}
			if (m.id && m.id === current.unreadFrom) rows.push(h('div', { class: 'dm-unread-line', role: 'separator' }, h('span', null, 'New Messages')));
			if (m.kind) {
				const note = h('div', { class: 'dm-event', title: stamp(m.sent) }, icon(m.kind === 'e2ee_off' ? 'unlock' : 'lock'), eventText(m, current.with && current.with.username));
				motion(m, i, note);
				rows.push(note);
				previous = m;
				continue;
			}
			if (canEdit(m)) nextExpiry = Math.min(nextExpiry, m.editable_until);
			const big = !m.deleted && !m.sealed && isEmojiOnly(m.text);
			const bubble = h('div', { class: 'dm-bubble' + (big ? ' emoji' : ''), title: stamp(m.sent) }, m.deleted || m.sealed ? m.text : linked(m.text));
			const classes = 'dm-row' + (m.from_me ? ' me' : '') + (m.state ? ' ' + m.state : '') + (m.deleted ? ' deleted' : '')
				+ (m.sealed ? ' sealed' : '') + (current.editing && current.editing.id === m.id ? ' editing' : '')
				+ (joins(all[i - 1], m) ? ' cont' : '') + (joins(m, all[i + 1]) ? ' cont-next' : '');
			const live = m.id && !m.deleted && current.canMessage;
			// Theirs can be reported even once deleted: the site kept it a while for that. A
			// double-click selects a word, as anywhere else (React and the menu react).
			const reportable = !!(!m.from_me && m.id && m.deleted);
			const row = h('div', { class: classes, 'data-id': m.id || null },
				h('div', { class: 'dm-stack' }, quoteOf(m), bubble, reactionsOf(m)),
				live ? withKey(iconButton('smile', 'React', (e) => pickReaction(m, e.currentTarget), { class: 'dm-more' }), 'react-' + m.id) : null,
				live ? withKey(iconButton('reply', 'Reply', () => startReplying(m), { class: 'dm-more' }), 'reply-' + m.id) : null,
				m.id && (!m.deleted || reportable) ? withKey(iconButton('more', 'Message options', () => messageMenu(m), { class: 'dm-more' }), 'more-' + m.id)
					: !m.id ? withKey(iconButton('more', 'Message options', () => unsentMenu(m), { class: 'dm-more' }), 'more-' + mkey(m)) : null);
			motion(m, i, row);
			if (m.id && current.landed.has(mkey(m))) {
				row.classList.add('landed');
				current.landed.delete(mkey(m));
			}
			if (m.id && (!m.deleted || reportable)) row.addEventListener('contextmenu', (e) => { e.preventDefault(); messageMenu(m); });
			else if (!m.id) row.addEventListener('contextmenu', (e) => { e.preventDefault(); unsentMenu(m); });
			rows.push(row);
			if (untraced(m)) {
				const who = (current.with && current.with.username) || 'them';
				rows.push(h('div', { class: 'dm-untraced' + (m.from_me ? ' me' : '') }, icon('alert'),
					m.from_me ? "Can't be traced to one of your devices." : "Can't be traced to one of " + who + "'s devices. If that's unexpected, check with " + who + '.'));
			}
			if (m.edited && !m.deleted) rows.push(h('div', { class: 'dm-edited' + (m.from_me ? ' me' : ''), title: stamp(m.edited) }, 'Edited'));
			if (m.state === 'failed') {
				const retryButton = h('button', { type: 'button', class: 'link', 'data-fk': 'retry-' + mkey(m) }, m.stale ? 'Send' : 'Try Again');
				retryButton.addEventListener('click', () => retry(m));
				const discardButton = h('button', { type: 'button', class: 'link', 'data-fk': 'discard-' + mkey(m) }, 'Delete');
				discardButton.addEventListener('click', () => discard(m));
				rows.push(h('div', { class: 'dm-status ' + (m.waiting ? 'waiting' : 'error') }, (m.error || 'Not sent.') + ' ', retryButton, ' · ', discardButton));
			}
			previous = m;
		}
		if (current.hasNewer) {
			const convo = current;
			rows.push(h('div', { class: 'dm-older' }, withKey(button('Show Latest Messages', () => showLatest(convo), { kind: 'small' }), 'newer')));
		}
		const newest = newestOwnCandidate(current.messages);
		if (newest && newest.from_me && current.seenUpTo >= newest.id && !current.pending.length && !current.hasNewer) {
			const fresh = current.seenShown !== newest.id && !first;
			current.seenShown = newest.id;
			rows.push(h('div', { class: 'dm-status dm-seen' + (fresh ? ' fresh' : ''), title: current.seenAt ? stamp(current.seenAt) : null },
				icon('check'), h('span', { 'data-seen': current.seenAt || null }, 'Seen' + seenWhen(current.seenAt))));
		}
		if (current.typing && !current.hasNewer) {
			const who = (current.with && current.with.username) || 'They';
			rows.push(h('div', { class: 'dm-row dm-typing dm-enter', role: 'img', 'aria-label': who + ' is typing' },
				h('div', { class: 'dm-stack' }, h('div', { class: 'dm-bubble' }, h('span', { class: 'dm-dots', 'aria-hidden': 'true' }, h('i'), h('i'), h('i'))))));
		}
		if (!all.length && current.loaded) {
			rows.push(h('div', { class: 'dm-hello muted' }, current.canMessage ? 'Say hi to ' + (current.with && current.with.username) + '!' : 'No messages yet.'));
		}
		replace(box, rows);
		refocus(box, fk);
		if (current.loaded) {
			current.drawn = drawn;
			current.primed = true;
		}
		// Filling in below a jump back: the reader stays where they are.
		const follow = !current.holdScroll && (toEnd || nearEnd || arrivedMine);
		current.holdScroll = false;
		if (follow && !first && (arrivedMine || arrivedTheirs) && !calm()) {
			box.scrollTop = kept;
			box.scrollTo({ top: box.scrollHeight, behavior: 'smooth' });
		} else {
			box.scrollTop = follow ? box.scrollHeight : kept;
		}
		if (arrivedTheirs && !follow) {
			current.pillCount = (current.pillCount || 0) + Math.max(1, arrivedCount);
			current.pillText.textContent = current.pillCount === 1 ? 'New Message' : current.pillCount + ' New Messages';
			current.pill.hidden = false;
		}
		clearTimeout(editTimer);
		if (nextExpiry !== Infinity) {
			editTimer = setTimeout(() => { if (!destroyed && current) drawMessages(false); }, Math.max(500, (nextExpiry - serverNow()) * 1000 + 250));
		}
	}

	// Opened, but sealed on a device that isn't one of the sender's (lib/api.js knownDevices()):
	// the site could have made it. An app whose main process doesn't say (no sealer) is not judged.
	function untraced(m) {
		if (!current.known || !m.encrypted || m.sealed || m.deleted || m.kind || typeof m.sealer !== 'string') return false;
		// Opened through a grant: only one of this player's own devices (or recovery key) gives one.
		if (m.granter && !current.known.mine.includes(m.granter)) return true;
		// Sealed later (sent before encryption was on): by a device of either of them, and the site
		// checked it holds the words it had.
		if (m.resealed) return !m.sealer || !(current.known.mine.includes(m.sealer) || current.known.theirs.includes(m.sealer));
		return !m.sealer || !(m.from_me ? current.known.mine : current.known.theirs).includes(m.sealer);
	}

	// --- Replies, reactions and typing -----------------------------------------------

	// The message one answers, above its bubble.
	function quoteOf(m) {
		if (!m.reply_to || m.deleted) return null;
		const target = current.messages.find((x) => x.id === m.reply_to);
		const name = (current.with && current.with.username) || 'Them';
		const quote = h('button', { type: 'button', class: 'dm-quote', title: 'Show the message this answers', 'data-fk': 'quote-' + m.id },
			h('b', null, icon('reply'), target ? (target.from_me ? 'You' : name) : 'Reply'),
			h('span', null, target ? oneLine(target.text) : 'An earlier message'));
		quote.addEventListener('click', () => goTo(m.reply_to));
		return quote;
	}

	// A message scrolled to and flashed: when it isn't loaded, its page first (around=), however far
	// back it is.
	async function goTo(id) {
		const convo = current;
		if (!convo) return;
		const find = () => convo.scroller.querySelector('.dm-row[data-id="' + Number(id) + '"]');
		if (!find() && convo.hasMore) await showAround(convo, id);
		if (current !== convo || destroyed) return;
		const row = find();
		if (!row) {
			app.toast("That message isn't here any more.", 'info');
			return;
		}
		row.scrollIntoView({ block: 'center', behavior: calm() ? 'auto' : 'smooth' });
		row.classList.remove('flash');
		void row.offsetWidth;
		row.classList.add('flash');
	}

	// Each player's reaction, under the bubble. Yours takes it off; theirs adds the same.
	function reactionsOf(m) {
		if (!m.id) return null;
		const k = mkey(m);
		const r = m.reactions || {};
		if (m.deleted || (!r.mine && !r.theirs)) {
			current.reacted.delete(k);
			return null;
		}
		const sig = (r.mine || '') + '|' + (r.theirs || '');
		const pop = current.primed && current.reacted.get(k) !== sig;
		current.reacted.set(k, sig);
		const name = (current.with && current.with.username) || 'They';
		const pill = (emoji, mine, both) => {
			const who = both ? 'You and ' + name : mine ? 'You' : name;
			const b = h('button', { type: 'button', class: 'dm-react' + (mine ? ' mine' : '') + (pop ? ' pop' : ''), 'data-fk': 'pill-' + m.id + (mine ? '-mine' : '-theirs'),
				title: who + ' reacted ' + emoji + (mine ? '. Click to take it off.' : ''), 'aria-label': who + ' reacted ' + emoji },
			emoji, both ? h('small', null, '2') : null);
			b.addEventListener('click', () => react(m, mine ? '' : emoji));
			return b;
		};
		return h('div', { class: 'dm-reacts' }, r.mine && r.mine === r.theirs ? pill(r.mine, true, true)
			: [r.theirs ? pill(r.theirs, false, false) : null, r.mine ? pill(r.mine, true, false) : null]);
	}

	// restore: give the focus back to the React button it opened from (Escape, Tab, a choice).
	function closePopover(restore) {
		const anchor = popover && popover.dataset.anchor;
		if (popover) popover.remove();
		popover = null;
		if (restore && anchor && current && current.scroller) refocus(current.scroller, anchor);
	}

	function pickReaction(m, anchor) {
		const again = popover && popover.dataset.id === String(m.id);
		closePopover();
		if (again) return;
		const mine = m.reactions && m.reactions.mine;
		const pop = h('div', { class: 'dm-pop', role: 'menu', 'aria-label': 'React', 'data-id': m.id, 'data-anchor': anchor.getAttribute('data-fk') || '' }, reactions.map((emoji) => {
			const b = h('button', { type: 'button', role: 'menuitem', tabindex: '-1', class: emoji === mine ? 'mine' : null, 'aria-label': emoji === mine ? 'Take off ' + emoji : 'React ' + emoji }, emoji);
			b.addEventListener('click', () => { closePopover(true); react(m, emoji === mine ? '' : emoji); });
			return b;
		}));
		// A menu: the arrows go along it, Home and End to either end, Tab leaves it.
		pop.addEventListener('keydown', (e) => {
			const items = Array.from(pop.querySelectorAll('button'));
			const at = items.indexOf(document.activeElement);
			const to = e.key === 'ArrowRight' || e.key === 'ArrowDown' ? (at + 1) % items.length
				: e.key === 'ArrowLeft' || e.key === 'ArrowUp' ? (at - 1 + items.length) % items.length
				: e.key === 'Home' ? 0 : e.key === 'End' ? items.length - 1 : -1;
			if (to >= 0) { e.preventDefault(); items[to].focus(); }
			else if (e.key === 'Tab') closePopover(true);
		});
		main.appendChild(pop);
		const box = main.getBoundingClientRect();
		const at = anchor.getBoundingClientRect();
		const left = Math.min(Math.max(8, at.left - box.left + at.width / 2 - pop.offsetWidth / 2), box.width - pop.offsetWidth - 8);
		let top = at.top - box.top - pop.offsetHeight - 6;
		if (top < 8) top = at.bottom - box.top + 6;
		pop.style.left = left + 'px';
		pop.style.top = top + 'px';
		popover = pop;
		pop.querySelector('button').focus();
	}

	const onPointer = (e) => { if (popover && !popover.contains(e.target) && !e.target.closest('.dm-more')) closePopover(); };
	const onKey = (e) => { if (e.key === 'Escape' && popover) { e.preventDefault(); e.stopPropagation(); closePopover(true); } };
	document.addEventListener('mousedown', onPointer);
	document.addEventListener('keydown', onKey, true);

	async function react(m, emoji) {
		const convo = current;
		const before = m.reactions || { mine: null, theirs: null };
		m.reactions = Object.assign({}, before, { mine: emoji || null });
		drawMessages(false);
		const result = await window.native.data.act('reactMessage', { id: convo.raw, message: m.id, emoji });
		if (destroyed || current !== convo) return;
		if (result.ok && result.data && result.data.message) {
			replaceMessage(result.data.message);
		} else {
			m.reactions = before;
			app.toast((result.error && result.error.message) || "Couldn't react to that.", 'error');
		}
		drawMessages(false);
	}

	function startReplying(m) {
		if (!current.field) return;
		if (current.editing) stopEditing();
		current.replying = m;
		drawReplying();
		current.field.focus();
	}

	function stopReplying() {
		if (!current || !current.replying) return;
		current.replying = null;
		drawReplying();
	}

	function drawReplying() {
		if (!current || !current.replyBar) return;
		const m = current.replying;
		const name = (current.with && current.with.username) || 'them';
		const cancel = h('button', { type: 'button', class: 'link' }, 'Cancel');
		cancel.addEventListener('click', stopReplying);
		replace(current.replyBar, m ? [icon('reply'), h('span', { class: 'text' }, h('b', null, 'Replying to ' + (m.from_me ? 'yourself' : name) + ': '), oneLine(m.text)), cancel] : []);
		current.replyBar.hidden = !m;
	}

	// That this player is typing, at most every few seconds, and that they stopped once the box is empty.
	function noteTyping(text) {
		const convo = current;
		if (!convo || !convo.canMessage) return;
		noteActivity();
		// Not shared (Message Settings): the site would drop it anyway.
		if (inbox && inbox.settings && inbox.settings.typing === false) return;
		if (text.trim()) {
			if (Date.now() - convo.typingSent < TYPING_EVERY) return;
			convo.typingSent = Date.now();
			window.native.data.act('typingMessage', { id: convo.raw, on: true });
		} else if (convo.typingSent) {
			convo.typingSent = 0;
			window.native.data.act('typingMessage', { id: convo.raw, on: false });
		}
	}

	// Leaving a conversation (another, closing, signing out) with words in the box: the other
	// player's three dots go now, not 6 seconds later.
	function stopTyping(convo) {
		if (!convo || !convo.typingSent) return;
		convo.typingSent = 0;
		Promise.resolve(window.native.data.act('typingMessage', { id: convo.raw, on: false })).catch(() => {});
	}

	// --- End-to-end encryption, for both -------------------------------------------

	async function setEncrypted(on) {
		const convo = current;
		const name = (convo.with && convo.with.username) || 'them';
		const ok = await app.confirm({
			title: on ? 'Turn on end-to-end encryption?' : 'Turn off end-to-end encryption?',
			message: on
				? 'Messages between you and ' + name + ' can only be read on your devices, not by Empanadas.io. Earlier messages are encrypted too, so a device either of you adds later can\'t read them. It\'s turned on for ' + name + ' too, and either of you can turn it off.'
				: 'New messages between you and ' + name + ' will be sent as plain text, for both of you. Everything already encrypted, earlier messages included, stays encrypted.',
			confirm: on ? 'Turn On' : 'Turn Off',
			danger: !on
		});
		if (!ok) return;
		const result = await window.native.data.act('setEncrypted', { id: convo.raw, on });
		if (destroyed || current !== convo) return;
		if (!result.ok) {
			app.toast(result.error.code === 'no_keys' ? reasonText('no_keys', name)
				: result.error.code === 'rate_limited' ? 'Wait a little before changing encryption again.' : result.error.message, 'error');
			return;
		}
		if (result.data && result.data.e2ee) convo.e2ee = result.data.e2ee;
		if (result.data && typeof result.data.plain_left === 'number') convo.plainLeft = result.data.plain_left;
		app.toast(on ? 'End-to-end encryption is on.' : 'End-to-end encryption is off.', 'success');
		drawThread(false);
		if (on && convo.plainLeft > 0) sealHistory(convo);
		// The note it left in the conversation.
		poll();
	}

	// Once it's encrypted, what was sent before as plain text is sealed too, by whichever device of
	// either of them opens it next (lib/api.js sealHistory), a batch at a time.
	async function sealHistory(convo) {
		if (convo.sealingHistory) return;
		convo.sealingHistory = true;
		let after = 0;
		try {
			for (let i = 0; i < 200 && !destroyed && current === convo && convo.e2ee.on; i++) {
				const result = await window.native.data.act('sealHistory', { id: convo.raw, after });
				if (!result.ok || !result.data) break;
				convo.plainLeft = result.data.plain_left;
				after = result.data.after;
				if (!destroyed && current === convo) drawMessages(false);
				if (result.data.done) break;
			}
		} finally {
			convo.sealingHistory = false;
			if (!destroyed && current === convo && convo.plainLeft === 0) say('Earlier messages in this conversation are encrypted too.');
		}
	}

	// --- Editing and deleting your own --------------------------------------------

	function startEditing(m) {
		if (!canEdit(m) || !current.field) {
			app.toast("Messages can only be edited for a minute after they're sent.", 'error');
			return;
		}
		stopReplying();
		if (!current.editing) current.draftBeforeEdit = current.field.value;
		current.editing = m;
		current.field.value = m.text;
		current.sync();
		drawEditing();
		drawMessages(false);
		current.field.focus();
	}

	function stopEditing() {
		if (!current || !current.editing) return;
		current.editing = null;
		if (current.field) {
			current.field.value = current.draftBeforeEdit || '';
			current.draftBeforeEdit = '';
			current.sync();
		}
		drawEditing();
		drawMessages(false);
	}

	function drawEditing() {
		if (!current || !current.editBar) return;
		const cancel = h('button', { type: 'button', class: 'link' }, 'Cancel');
		cancel.addEventListener('click', stopEditing);
		replace(current.editBar, current.editing ? [icon('pencil'), h('span', null, 'Editing Message'), cancel] : []);
		current.editBar.hidden = !current.editing;
	}

	async function saveEdit(m, text) {
		const convo = current;
		stopEditing();
		if (text === m.text) return;
		const before = m.text;
		m.text = text;
		drawMessages(false);
		const result = await window.native.data.act('editMessage', { id: convo.raw, message: m.id, text, encrypted: !!m.encrypted, nonce: m.nonce || '' });
		if (destroyed || current !== convo) return;
		if (result.ok && result.data && result.data.message) {
			replaceMessage(result.data.message);
		} else {
			m.text = before;
			app.toast((result.error && result.error.message) || 'Not edited.', 'error');
			// Not lost: back in the box, to edit again while it still can be, or send as a new one.
			if (current.field && !current.field.value.trim()) {
				const fresh = current.messages.find((x) => x.id === m.id);
				if (canEdit(fresh)) startEditing(fresh);
				current.field.value = text;
				current.sync();
			}
		}
		drawMessages(false);
		loadInbox();
	}

	async function deleteMessage(m) {
		const ok = await app.confirm({
			title: 'Delete this message?',
			message: 'It will be deleted for you and ' + ((current.with && current.with.username) || 'them') + '.',
			confirm: 'Delete',
			danger: true
		});
		if (!ok) return;
		const convo = current;
		const result = await window.native.data.act('deleteMessage', { message: m.id, id: convo.raw });
		if (destroyed || current !== convo) return;
		if (!result.ok) {
			app.toast(result.error.message, 'error');
			return;
		}
		replaceMessage(result.data.message);
		drawMessages(false);
		loadInbox();
	}

	function drawFooter() {
		const mode = !current.loaded ? 'loading' : current.canMessage ? 'compose' : 'notice:' + current.reason;
		if (mode === current.footerMode) return;
		current.footerMode = mode;
		current.field = null;
		if (mode === 'loading') {
			replace(current.footer);
			return;
		}
		if (!current.canMessage) {
			replace(current.footer, h('div', { class: 'dm-notice' }, reasonText(current.reason, current.with && current.with.username)));
			return;
		}
		const limit = Number(inbox && inbox.max_length) || 1000;
		const field = h('textarea', { class: 'field dm-field', rows: '1', placeholder: 'Message ' + current.with.username, 'aria-label': 'Message ' + current.with.username, spellcheck: 'true' });
		const count = h('span', { class: 'dm-count', 'aria-live': 'polite' });
		const send = iconButton('send', 'Send', () => sendNow(), { class: 'dm-send' });
		const editBar = h('div', { class: 'dm-editing', hidden: true });
		const replyBar = h('div', { class: 'dm-replying', hidden: true });
		const sync = () => {
			const box = current.scroller;
			const atEnd = box.scrollHeight - box.scrollTop - box.clientHeight < 40;
			field.style.height = 'auto';
			field.style.height = Math.min(160, field.scrollHeight + 2) + 'px';
			if (atEnd) box.scrollTop = box.scrollHeight;
			const left = limit - typedLength(field.value);
			count.textContent = left < 100 ? String(left) : '';
			count.classList.toggle('over', left < 0);
			send.disabled = !visible(tidy(field.value)) || left < 0;
		};
		field.addEventListener('input', sync);
		field.addEventListener('input', () => {
			if (current.editing) return;
			setDraft(current.id, field.value);
			noteTyping(field.value);
		});
		field.value = draftFor(current.id);
		// Return sends, Shift+Return is a new line; not while an input method is composing.
		field.addEventListener('keydown', (e) => {
			if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); sendNow(); }
			if (e.key === 'Escape' && current.editing) { e.preventDefault(); e.stopPropagation(); stopEditing(); }
			else if (e.key === 'Escape' && current.replying) { e.preventDefault(); e.stopPropagation(); stopReplying(); }
			// Up in an empty box edits your last message, while it still can be.
			if (e.key === 'ArrowUp' && !field.value && !current.editing) {
				const last = [...current.messages].reverse().find((m) => m.from_me && !m.deleted && !m.kind);
				if (canEdit(last)) { e.preventDefault(); startEditing(last); }
			}
		});
		field.addEventListener('focus', () => field.parentNode.classList.add('focused'));
		field.addEventListener('blur', () => field.parentNode.classList.remove('focused'));
		current.field = field;
		current.send = send;
		current.sync = sync;
		current.limit = limit;
		current.editBar = editBar;
		current.replyBar = replyBar;
		replace(current.footer, replyBar, editBar, h('div', { class: 'dm-compose' }, field, count, send));
		sync();
		drawEditing();
		drawReplying();
	}

	function sendNow() {
		const field = current && current.field;
		if (!field) return;
		// Tidied as the site will keep it, so the bubble doesn't change when the stored copy lands.
		const text = tidy(field.value);
		if (!text || !visible(text) || typedLength(text) > current.limit) return;
		if (current.editing) {
			saveEdit(current.editing, text);
			return;
		}
		field.value = '';
		current.sync();
		const pending = { id: 0, nonce: nonce(), from_me: true, text, sent: Math.floor(Date.now() / 1000), state: 'pending',
			reply_to: current.replying ? current.replying.id : null };
		stopReplying();
		setDraft(current.id, '');
		current.typingSent = 0;
		current.unreadFrom = 0;
		noteActivity();
		current.pending.push(pending);
		keepUnsent(current.id, pending);
		const send = current.send;
		if (send) {
			send.classList.remove('launch');
			void send.offsetWidth;
			send.classList.add('launch');
		}
		drawMessages(true);
		field.focus();
		const convo = current;
		// After a jump back, the newest page first, so it lands after what came before it.
		if (convo.hasNewer) showLatest(convo).then(() => deliver(pending, convo));
		else deliver(pending, convo);
	}

	// One conversation's messages go one after another, so the site stores them in the order they
	// were written (each waits for the one before, sent or not).
	function deliver(pending, convo = current) {
		convo.sending = convo.sending.then(() => deliverNow(convo, pending)).catch(() => {});
		return convo.sending;
	}

	async function deliverNow(convo, pending) {
		if (pending.state !== 'pending') return;
		const result = await window.native.data.act('sendMessage', { id: convo.raw, text: pending.text, nonce: pending.nonce, replyTo: pending.reply_to || undefined });
		// Kept until the site has it or it is deleted; network trouble keeps it to send again. One the site
		// refuses for good (a 400, or a 403 that closes the box) is kept to read or delete, but isn't
		// sent again by itself next time.
		if (result.ok && result.data && result.data.message) dropUnsent(convo.id, pending);
		else {
			const error = (result && result.error) || {};
			const final = error.status === 400 || (error.status === 403 && ['not_friends', 'blocked', 'unavailable', 'unverified'].includes(error.code));
			pending.refused = final ? error.code : undefined;
			keepUnsent(convo.id, pending);
		}
		if (destroyed) return;
		if (result.ok && result.data && result.data.message) {
			convo.pending = convo.pending.filter((m) => m !== pending);
			// The same bubble, now sent: it doesn't come in again.
			const k = mkey(result.data.message);
			if (!convo.drawn.has(k)) {
				convo.drawn.set(k, version(result.data.message));
				convo.landed.add(k);
			}
			if (!convo.messages.some((m) => m.id === result.data.message.id)) convo.messages.push(result.data.message);
			convo.messages.sort((a, b) => a.id - b.id);
		} else {
			const error = (result && result.error) || {};
			pending.state = 'failed';
			// No connection: it goes by itself once there is one (sendWaiting).
			pending.waiting = error.code === 'network';
			pending.error = pending.waiting ? "Waiting for a connection. It sends once you're back online." : (error.message || 'Not sent.');
			say(pending.waiting ? pending.error : 'Not sent. ' + pending.error);
			// Only the site saying no (403) closes the box; its own trouble is a retry away.
			if (error.status === 403 && ['not_friends', 'blocked', 'unavailable', 'unverified'].includes(error.code)) {
				convo.canMessage = false;
				convo.reason = error.code;
			}
		}
		// Where the reader is: at the end it follows, further up it stays.
		if (current === convo) drawThread(false);
		loadInbox();
	}

	// A message that didn't go, taken back off the screen and this computer.
	function discard(m) {
		current.pending = current.pending.filter((x) => x !== m);
		dropUnsent(current.id, m);
		drawMessages(false);
	}

	function retry(m) {
		m.state = 'pending';
		m.stale = false;
		m.waiting = false;
		drawMessages(true);
		deliver(m);
	}

	// The page with message `id` in the middle (around=), in place of what shows: the rest of the
	// conversation is still above it and, unless it reaches the newest, below it (hasNewer).
	async function showAround(convo, id) {
		const result = await window.native.data.load('messages', { id: convo.raw, around: id });
		if (destroyed || current !== convo || !result.ok) return false;
		const list = Array.isArray(result.data.messages) ? result.data.messages : [];
		if (!list.some((m) => m.id === id)) {
			// An app from before around= hands back the newest page: earlier ones until it's there.
			for (let pages = 0; current === convo && !destroyed && pages < 40 && convo.hasMore && !convo.messages.some((m) => m.id === id); pages++) {
				if (!(await olderPage(convo))) break;
			}
			return current === convo;
		}
		for (const m of list) convo.drawn.set(mkey(m), version(m));
		apply(result.data, false);
		drawThread(false);
		return true;
	}

	// Back to the newest page after a jump back, so what is sent or comes next follows on from it.
	async function showLatest(convo) {
		const result = await window.native.data.load('messages', { id: convo.raw });
		if (destroyed || current !== convo) return false;
		if (!result.ok) {
			app.toast((result.error && result.error.message) || "Couldn't load the latest messages.", 'error');
			return false;
		}
		for (const m of Array.isArray(result.data.messages) ? result.data.messages : []) convo.drawn.set(mkey(m), version(m));
		apply(result.data, false);
		drawThread(true);
		markRead();
		return true;
	}

	async function loadOlder(e) {
		const btn = e.currentTarget;
		btn.disabled = true;
		const convo = current;
		if (!(await olderPage(convo)) && current === convo && !destroyed) btn.disabled = false;
	}

	// The page before the oldest shown, kept in place on screen. Whether it came.
	async function olderPage(convo) {
		const first = convo.messages.length ? convo.messages[0].id : 0;
		const result = await window.native.data.load('messages', { id: convo.raw, before: first });
		if (destroyed || current !== convo) return false;
		if (!result.ok) {
			app.toast(result.error.message, 'error');
			return false;
		}
		const box = convo.scroller;
		const fromEnd = box.scrollHeight - box.scrollTop;
		const older = result.data.messages || [];
		for (const m of older) convo.drawn.set(mkey(m), version(m));
		convo.messages = older.concat(convo.messages);
		convo.hasMore = !!result.data.has_more;
		drawMessages(false);
		box.scrollTop = box.scrollHeight - fromEnd;
		return true;
	}

	// Only while the window has the focus: visible behind another window isn't read, and its
	// notification stays (§18 M17).
	async function markRead() {
		if (!current || document.hidden || !document.hasFocus()) return;
		const theirs = current.messages.filter((m) => !m.from_me && !m.read);
		if (!theirs.length) return;
		const convo = current;
		const result = await window.native.data.act('readMessages', { id: convo.raw, upTo: theirs[theirs.length - 1].id });
		if (destroyed || !result.ok) return;
		for (const m of theirs) m.read = true;
		const row = inbox && Array.isArray(inbox.conversations) && inbox.conversations.find((c) => key(c.with && c.with.id) === convo.id);
		if (row) row.unread = 0;
		if (Number.isInteger(result.data && result.data.unread)) {
			if (inbox) inbox.unread = result.data.unread;
			app.setUnreadMessages(result.data.unread);
		}
		if (!picking) drawInbox();
	}

	async function poll() {
		if (destroyed || !current || !current.loaded || document.hidden) return;
		const convo = current;
		if (convo.cached) return fetchThread(convo, null);
		const last = convo.messages.reduce((most, m) => Math.max(most, m.id || 0), 0);
		const result = await window.native.data.load('messages', { id: convo.raw, after: last, since: convo.since || undefined });
		if (destroyed || current !== convo) return;
		if (!result.ok) {
			if (result.error && result.error.code === 'network') setOffline(convo, true);
			return;
		}
		setOffline(convo, false);
		sendWaiting(convo);
		const state = () => [convo.messages.length, convo.hasNewer, convo.seenUpTo, convo.seenAt, convo.typing, convo.canMessage, convo.blocked,
			convo.with && convo.with.label, convo.e2ee.on, convo.newDevices, JSON.stringify(convo.muted || null)];
		const before = state();
		const changed = (Array.isArray(result.data.changed) ? result.data.changed : []).some((m) => {
			const had = convo.messages.find((x) => x.id === m.id);
			return had && (had.deleted !== m.deleted || had.edited !== m.edited || JSON.stringify(had.reactions || null) !== JSON.stringify(m.reactions || null));
		});
		const had = new Set(convo.messages.map((m) => m.id));
		const wasOn = convo.e2ee.on;
		// Below a jump back, a poll fills in what is between (up to its most at a time): not news.
		const catchingUp = !!convo.hasNewer;
		apply(result.data, true);
		// They turned it on: what was sent before gets sealed from here too.
		if (!wasOn && convo.e2ee.on) sealHistory(convo);
		const after = state();
		const arrived = convo.messages.filter((m) => !had.has(m.id) && !m.from_me && !m.kind);
		if (catchingUp) {
			for (const m of convo.messages) if (!had.has(m.id)) convo.drawn.set(mkey(m), version(m));
			convo.holdScroll = true;
		}
		if (arrived.length || changed || convo.typing) noteActivity();
		if (arrived.length && !catchingUp) {
			const who = (convo.with && convo.with.username) || 'They';
			say(arrived.length === 1 ? who + ': ' + oneLine(arrived[0].text).slice(0, 200) : arrived.length + ' new messages from ' + who + '.');
		}
		if (changed || before.some((v, i) => v !== after[i])) {
			// Words being selected (to copy) stay put: the redraw waits until they're let go of.
			if (selectingIn(convo.scroller)) convo.redrawLater = true;
			else drawThread(false);
			markRead();
		}
	}

	// Back online: what waited for a connection goes, in order.
	function sendWaiting(convo) {
		if (!convo || convo !== current) return;
		for (const m of convo.pending) if (m.state === 'failed' && m.waiting) retry(m);
	}
	const onOnline = () => sendWaiting(current);
	window.addEventListener('online', onOnline);

	function setOffline(convo, on) {
		if (convo.offline && convo.offline.hidden === on) convo.offline.hidden = !on;
	}

	function selectingIn(box) {
		const sel = window.getSelection && window.getSelection();
		return !!(box && sel && !sel.isCollapsed && sel.rangeCount && box.contains(sel.getRangeAt(0).commonAncestorContainer));
	}
	const onSelection = () => {
		if (current && current.redrawLater && !selectingIn(current.scroller)) {
			current.redrawLater = false;
			drawThread(false);
		}
	};
	document.addEventListener('selectionchange', onSelection);

	function pollDelay() {
		const quiet = (Date.now() - activeAt) / 1000;
		return quiet < 30 ? THREAD_POLL : quiet < 120 ? 8000 : 15000;
	}

	function schedulePoll(wait) {
		clearTimeout(threadTimer);
		const gen = pollGen;
		pollWait = wait;
		threadTimer = setTimeout(async () => {
			await poll();
			if (gen === pollGen && !destroyed) schedulePoll(pollDelay());
		}, wait);
	}

	function startThreadPoll() {
		stopThreadPoll();
		activeAt = Date.now();
		schedulePoll(THREAD_POLL);
	}

	function stopThreadPoll() {
		pollGen++;
		clearTimeout(threadTimer);
		threadTimer = null;
	}

	// Something happened here: back to asking often.
	function noteActivity() {
		activeAt = Date.now();
		if (threadTimer && pollWait > THREAD_POLL) schedulePoll(THREAD_POLL);
	}

	// --- Copy, report and block -----------------------------------------------

	function messageMenu(m) {
		const items = m.sealed || m.deleted ? [] : [{ id: 'copy', label: 'Copy' }];
		if (m.id && !m.deleted && current.canMessage) items.unshift({ id: 'reply', label: 'Reply' });
		if (m.from_me && m.id && !m.deleted) {
			if (canEdit(m)) items.push({ id: 'edit', label: 'Edit' });
			items.push({ id: 'delete', label: 'Delete…' });
		}
		if (!m.from_me && m.id && (m.deleted || !m.sealed)) {
			if (items.length) items.push({ type: 'separator' });
			for (const r of REPORT_REASONS) items.push({ id: 'report:' + r.id, label: 'Report as ' + r.label + '…' });
		}
		app.contextMenu(items, (choice) => {
			if (choice === 'reply') startReplying(m);
			else if (choice === 'edit') startEditing(m);
			else if (choice === 'delete') deleteMessage(m);
			else if (choice === 'copy') {
				navigator.clipboard.writeText(m.text).then(() => app.toast('Copied.', 'success')).catch(() => {});
			} else if (String(choice).startsWith('report:')) {
				report(m, String(choice).slice(7));
			}
		});
	}

	// One on its way or not sent: copy it, and once it didn't go, send or delete it.
	function unsentMenu(m) {
		const items = [{ id: 'copy', label: 'Copy' }];
		if (m.state === 'failed') items.push({ id: 'retry', label: m.stale ? 'Send' : 'Try Again' }, { type: 'separator' }, { id: 'discard', label: 'Delete' });
		app.contextMenu(items, (choice) => {
			if (choice === 'copy') navigator.clipboard.writeText(m.text).then(() => app.toast('Copied.', 'success')).catch(() => {});
			else if (choice === 'retry') retry(m);
			else if (choice === 'discard') discard(m);
		});
	}

	async function report(m, reason) {
		const name = (current && current.with && current.with.username) || 'They';
		const note = await app.confirm({
			title: 'Report this message?',
			message: "We'll take a look. " + name + " won't know who reported it.",
			confirm: 'Report',
			danger: true,
			input: { placeholder: 'Anything to add? (optional)' }
		});
		if (note === null) return;
		// The site can't read it: the report carries it as this computer opened it.
		const result = await window.native.data.act('reportMessage', { message: m.id, reason, note, text: m.encrypted && !m.sealed && !m.deleted ? m.text : '' });
		if (!result.ok) {
			app.toast(result.error.code === 'rate_limited' ? "You've reported a lot today. Try again tomorrow, or write to us from Feedback." : result.error.message, 'error');
			return;
		}
		app.toast('Thanks for telling us. We’ll take a look.', 'success');
		if (current && current.with && !current.blocked) {
			const block = await app.confirm({ title: 'Block ' + current.with.username + ' too?', message: "You won't be able to message each other, and you'll no longer be friends.", confirm: 'Block', cancel: 'Not Now', danger: true });
			if (block) setBlocked(current.with, true, null, true);
		}
	}

	// A conversation's notifications, from the inbox or the conversation, for this player only: for
	// seconds, 'forever', or 0 to unmute. Its messages still count as unread.
	async function muteConversation(person, length) {
		const id = key(person && person.id);
		if (!id) return;
		const result = await window.native.data.act('muteConversation', { id: person.id, for: length === 'forever' ? 'forever' : Number(length) });
		if (destroyed) return;
		if (!result.ok) {
			app.toast(result.error && result.error.message === 'Unknown action.' ? 'Update Empanadas.io to mute conversations.'
				: (result.error && result.error.message) || "Couldn't change that.", 'error');
			return;
		}
		const muted = (result.data && result.data.muted) || null;
		const row = shownConversations().find((c) => key(c.with && c.with.id) === id);
		if (row) row.muted = muted;
		app.toast(muted ? mutedText(muted) + '.' : 'Unmuted.', 'success');
		if (current && current.id === id) { current.muted = muted; drawHead(); }
		if (!picking && !searching) drawInbox();
	}

	// Either only out of this player's inbox (back when they open it again or a message arrives), or
	// that and everything they sent in it deleted for both of them.
	async function deleteConversation(person) {
		if (!person || !person.id) return;
		const name = person.username || 'them';
		// The choice that can be undone is the main button; deleting for both is the red one beside it.
		const choice = await app.confirm({
			title: 'Delete conversation with ' + name + '?',
			message: 'Remove from My Messages hides it for you only; it comes back if you message ' + name + ' again or they message you. '
				+ "Delete My Messages Too also deletes everything you sent, for both of you. This can't be undone.",
			other: 'Delete My Messages Too',
			otherDanger: true,
			confirm: 'Remove from My Messages'
		});
		if (!choice || destroyed) return;
		const mine = choice === 'other';
		const result = await window.native.data.act('hideConversation', { id: person.id, delete: mine });
		if (destroyed) return;
		if (!result.ok) {
			app.toast(result.error && result.error.message === 'Unknown action.' ? 'Update Empanadas.io to delete conversations.'
				: (result.error && result.error.message) || "Couldn't delete that.", 'error');
			return;
		}
		const id = key(person.id);
		const gone = (c) => key(c.with && c.with.id) !== id;
		if (inbox && Array.isArray(inbox.conversations)) inbox.conversations = inbox.conversations.filter(gone);
		older.list = older.list.filter(gone);
		if (result.data && Number.isInteger(result.data.unread)) app.setUnreadMessages(result.data.unread);
		app.toast(mine ? 'Conversation and your messages deleted.' : 'Conversation removed.', 'success');
		if (current && current.id === id) {
			stopThreadPoll();
			stopTyping(current);
			current = null;
			placeholder();
		}
		if (!picking && !searching) drawInbox();
		loadInbox();
	}

	async function setBlocked(person, block, btn = null, sure = false) {
		if (!person) return;
		if (block && !sure) {
			const ok = await app.confirm({
				title: 'Block ' + person.username + '?',
				message: "You won't be able to message each other or send friend requests, and you'll no longer be friends. They won't be told.",
				confirm: 'Block',
				danger: true
			});
			if (!ok) return;
		}
		if (btn) btn.disabled = true;
		const result = await window.native.data.act('blockPlayer', { id: person.id, block });
		if (btn) btn.disabled = false;
		if (!result.ok) {
			app.toast(result.error.message, 'error');
			return;
		}
		app.toast(person.username + (block ? ' is blocked.' : ' is unblocked.'), 'success');
		// A block unfriends them: profiles kept for the session are out of date.
		forgetProfiles();
		await loadInbox();
		if (current && current.id === key(person.id)) open(current.raw, current.with);
	}

	// --- Start -----------------------------------------------------------------

	const onVisible = () => { if (!document.hidden) { noteActivity(); poll(); loadInbox(); } };
	document.addEventListener('visibilitychange', onVisible);
	const onFocus = () => { if (current && current.loaded) markRead(); };
	window.addEventListener('focus', onFocus);
	const inboxTimer = setInterval(() => { if (!document.hidden) loadInbox(); }, INBOX_POLL);
	// The main process's own check (every minute, for the badge) lands here too.
	// Times written relative to now (Now, Yesterday, Seen just now) kept true without a redraw.
	const clockTimer = setInterval(() => {
		for (const el of list.querySelectorAll('.when[data-sent]')) {
			const text = shortStamp(Number(el.dataset.sent));
			if (el.textContent !== text) el.textContent = text;
		}
		const seen = current && current.scroller && current.scroller.querySelector('[data-seen]');
		if (seen) {
			const text = 'Seen' + seenWhen(Number(seen.dataset.seen));
			if (seen.textContent !== text) seen.textContent = text;
		}
	}, 30000);
	const offConversations = app.on('conversations', (result) => { if (result && result.ok && !picking) renderInbox(result); });

	drawInbox();
	loadInbox(true);
	// Drafts show in the inbox once what's kept has been read.
	keptReady().then(() => { if (!destroyed && inbox && !picking) drawInbox(); });
	if (params && params.id) open(params.id);
	else placeholder();

	return {
		title: 'Messages',
		openConversation(id) {
			if (picking) stopPicking();
			if (!current || current.id !== key(id)) open(id);
		},
		refresh() {
			if (current && current.loaded) poll();
			return loadInbox();
		},
		destroy() {
			destroyed = true;
			if (searching) { clearTimeout(searching.timer); clearTimeout(searching.retry); }
			stopThreadPoll();
			clearTimeout(editTimer);
			clearInterval(inboxTimer);
			clearInterval(clockTimer);
			stopTyping(current);
			document.removeEventListener('visibilitychange', onVisible);
			window.removeEventListener('focus', onFocus);
			window.removeEventListener('online', onOnline);
			document.removeEventListener('mousedown', onPointer);
			document.removeEventListener('keydown', onKey, true);
			document.removeEventListener('selectionchange', onSelection);
			clearTimeout(sayTimer);
			offConversations();
		}
	};
}
