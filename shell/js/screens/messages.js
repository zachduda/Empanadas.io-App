// Messages: the inbox beside the open conversation, from /v2/app/messages.php. Friends only. An open conversation polls every few seconds, the inbox every twenty. Player text goes on the page as text. Encryption is on for both players once either turns it on; the main process seals and opens (lib/api.js), so text here is plain. Own messages can be edited for a minute and deleted any time.
// { screen: 'messages' } opens the inbox, { screen: 'messages', id } the conversation with that player.

import { h, replace, icon, iconButton, avatar, button, copyText } from '../dom.js';
import { act, get, load, errorState, skeleton } from '../data.js';
import { plural } from '../format.js';
import { presenceOf } from '../components.js';
import { forgetProfiles } from './profile.js';
import { PAIR_LINK, pairCodeFrom, verifyCodeFrom, qrCanvas, canScan, startScan } from '../qr.js';
import { CONSENT, createOutbox } from '../outbox.js';
import { covers, noteText, notesOf } from '../messagechecks.js';
import { openAboutMessages } from '../aboutmessages.js';
import { createPhotos, photoName, photoWidth, pngOf, viewPhoto } from '../photos.js';
import { PICTURES, attach, attachedTo, detach, drawAttached, forgetAttached, onAttached, picturesIn, takeAttached } from '../attachments.js';

// Slower the longer a conversation is quiet.
const THREAD_POLL = 4000;
const INBOX_POLL = 20000;
// A gap this long between two messages gets the time written between them.
const GAP = 15 * 60;

function tidy(text) {
	return String(text === undefined || text === null ? '' : text)
		.replace(/\r\n?/g, '\n').replace(/\t/g, ' ').replace(/[\u2028\u2029]/g, '\n')
		.replace(/[\u0000-\u0009\u000B-\u001F\u007F-\u009F\u202A-\u202E\u2066-\u2069\uFEFF\u200B\u2060\u180E]/g, '')
		.replace(/(\p{M}{4})\p{M}+/gu, '$1')
		.replace(/[ \u00A0]+\n/g, '\n').replace(/\n{3,}/g, '\n\n').trim();
}

// dmVisible(): not only spaces, marks, format characters or letters that draw nothing.
export function visible(text) {
	return /[^\p{Z}\p{Cc}\p{Cf}\p{M}\u3164\u115F\u1160\uFFA0\u2800]/u.test(String(text || ''));
}

// Code points once tidied, not UTF-16 units.
function typedLength(text) {
	return Array.from(tidy(text)).length;
}

const REPORT_REASONS = [
	{ id: 'spam', label: 'Spam' },
	{ id: 'harassment', label: 'Harassment or Bullying' },
	{ id: 'inappropriate', label: 'Inappropriate Content' },
	{ id: 'harmful', label: 'Harmful or Abusive Content' },
	{ id: 'other', label: 'Something Else' }
];

// As reasonText(), of a group or a change to one (group: 'change'). name: who the site named, if anyone.
function groupReason(reason, name, group) {
	const several = !!name && name.includes(' and ');
	switch (reason) {
	case 'left': return 'You left this group.';
	case 'removed': return 'You were removed from this group.';
	case 'alone': return 'Nobody else is in this group. Add someone to write here.';
	case 'no_keys': return 'Nobody else in this group has a device set up for encrypted messages yet. They need to open Messages on the website or an updated app.';
	case 'keys_changed': return "Someone's devices changed. Try again.";
	case 'not_found': return "That couldn't be found. Someone may have changed this group just now.";
	case 'not_owner': return "Only the group's owner can remove people.";
	case 'too_few': return 'Pick two or more friends.';
	case 'group_full': return 'A group can have at most ' + groupLimits.max + ' people.';
	case 'not_friends': return 'You can only add friends' + (name ? ', and ' + name + (several ? " aren't" : " isn't") + ' one of yours now' : '') + '.';
	case 'groups_full': return (name || 'You or someone you picked') + (several ? ' are' : ' is') + ' in as many groups as anyone can be.';
	case 'left_recently': return (name || 'They') + ' left this group less than a day ago. Try again tomorrow.';
	case 'was_removed': return "Only the group's owner can add " + (name || 'someone they removed') + ' back.';
	case 'unverified': return 'Verify your email address to use groups.';
	case 'rate_limited': return group === 'change' ? "That's a lot of changes at once. Wait a minute and try again." : null;
	default: return null;
	}
}

function reasonText(reason, name, group) {
	const ofGroup = group ? groupReason(reason, name, group) : null;
	if (ofGroup) return ofGroup;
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
	case 'no_keys_photo': return 'Photos are always encrypted, and ' + who + ' has no device set up for that yet. They need to open Messages on the website or an updated app.';
	case 'photo_lost': return "This photo isn't on this computer any more. Pick it again.";
	case 'not_found': return "That message couldn't be found.";
	case 'deleted': return 'That message was deleted.';
	case 'csrf': return 'Your session needs refreshing. Try again.';
	case 'network': return "Couldn't reach Empanadas.io. Check your connection.";
	case 'server_error': return 'Something went wrong on our end. Try again in a moment.';
	case 'encryption_off': return 'Not sent: encryption was turned off.';
	case 'devices_changed': return 'Not sent: a device was added since you verified ' + who + '.';
	default: return 'Something went wrong. Try again.';
	}
}

// Dashed or not, any case.
function key(id) {
	return String(id || '').toLowerCase().replace(/-/g, '');
}

// Groups: one's id goes where a player's would. By it: everyone named in it so far (people, by id), which outlasts their being in it, and who its picture is of (faces).
const groups = new Map();
// Set once the site says it has them: an app from before groups never asks.
let groupLimits = { max: 20, name_length: 40, here: false };

function noteGroup(person, shape) {
	const id = key(person && person.id);
	if (!id || !shape) return;
	if (!groups.has(id)) groups.set(id, { people: new Map(), faces: [] });
	const g = groups.get(id);
	for (const p of [].concat(shape.members || [], shape.people || [])) g.people.set(key(p.id), p);
	// Nobody is listed once this player is out of it: the picture stays.
	const faces = (shape.members || []).filter((p) => !p.me);
	if (faces.length || shape.count === 1) g.faces = faces;
}

function nameIn(id, who) {
	const g = groups.get(key(id));
	const p = g && g.people.get(key(who));
	return (p && p.username) || 'Someone';
}

// "Ana", "Ana and Ben", "Ana, Ben and 2 others".
function nameList(names, most = 3) {
	const shown = names.length > most ? names.slice(0, most - 1).concat([(names.length - most + 1) + ' others']) : names;
	return shown.length < 2 ? shown[0] || '' : shown.slice(0, -1).join(', ') + ' and ' + shown[shown.length - 1];
}

// A player's picture, or a group's: two of the others in it.
function pictureOf(p, size) {
	const g = groups.get(key(p && p.id));
	if (!g) return avatar(p.pfp, size, p.state ? presenceOf(p.state) : null);
	const faces = g.faces.slice(0, 2);
	return h('span', { class: 'dm-group-av' + (size ? ' ' + size : '') + (faces.length < 2 ? ' one' : '') }, faces.length ? faces.map((f) => avatar(f.pfp)) : icon('usersFill'));
}

// Unsent messages are kept on this computer by account and conversation, so closing the app doesn't lose them and one account's never go out as another's. Cleared at sign-out (main.js).
export const UNSENT_KEY = 'dm-unsent';
export const DRAFTS_KEY = 'dm-drafts';

// From the site's answers (me). Until known they are kept unscoped and move to the account once it is.
let owner = null;

function noteOwner(data) {
	const me = data && typeof data.me === 'string' && /^[0-9a-f]{32}$/.test(data.me) ? data.me : null;
	if (!me || me === owner) return;
	owner = me;
	adopt();
}

// What was kept before the account was known moves to it.
function adopt() {
	if (!owner) return;
	for (const base of [UNSENT_KEY, DRAFTS_KEY]) {
		const loose = getKept(base);
		if (loose === null) continue;
		let merged = null;
		try { merged = Object.assign(JSON.parse(loose), readKept(base)); } catch (err) { /* unreadable: dropped */ }
		if (merged) writeKept(base, merged, true);
		setKept(base, null, true);
	}
}

function keyed(base) {
	return owner ? base + ':' + owner : base;
}

const isKeptKey = (k) => k === UNSENT_KEY || k === DRAFTS_KEY || k.startsWith(UNSENT_KEY + ':') || k.startsWith(DRAFTS_KEY + ':');

// The main process's file, locked by the keychain (lib/dmcache.js kept()); localStorage only for a main process that can't.
const store = { data: {}, native: false, ready: null, timer: null };

function keptReady() {
	if (!store.ready) {
		store.ready = (async () => {
			const result = await act('keptRead', {}).catch(() => null);
			if (!result || !result.ok) return;
			store.native = true;
			store.data = result.data && typeof result.data === 'object' ? Object.assign({}, result.data) : {};
			// What localStorage held, moved over once.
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
			adopt();
		})();
	}
	return store.ready;
}

// now: at once (a message on its way); else a moment later, so typing isn't a write per key.
function saveKept(now) {
	clearTimeout(store.timer);
	const write = () => act('keptWrite', { data: store.data }).catch(() => {});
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

// The main process empties its file too.
export function forgetKept() {
	owner = null;
	groups.clear();
	outbox.clear();
	forgetAttached();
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
	if (list.length) all[id] = list.map((m) => ({ nonce: m.nonce, text: m.text, sent: m.sent, at: m.at, reply_to: m.reply_to || 0, refused: m.refused || undefined,
		photo: m.photo ? { caption: m.photo.caption, width: m.photo.width, height: m.photo.height } : undefined }));
	else delete all[id];
	writeKept(UNSENT_KEY, all, true);
}

// Goes on sending after this screen is left.
const outbox = createOutbox({
	kept: unsentFor,
	keep: setUnsent,
	post: (q, m) => (m.photo ? act('sendPhoto', { id: q.raw, caption: m.photo.caption, nonce: m.nonce, replyTo: m.reply_to || undefined })
		: act('sendMessage', { id: q.raw, text: m.text, nonce: m.nonce, replyTo: m.reply_to || undefined, plainOk: q.plainOk })),
	words: (error, m, name, id) => (error.code === 'no_keys' && m.photo && !groups.has(id) ? reasonText('no_keys_photo', name)
		: CONSENT.includes(error.code) || !error.message ? reasonText(error.code, name, groups.has(id)) : error.message),
	letGo: (m) => act('dropPhoto', { nonce: m.nonce })
});
window.addEventListener('online', () => outbox.resumeWaiting(Infinity));
// The main process checks for new messages with this screen closed too.
export const siteAnswered = () => outbox.resumeWaiting(Date.now());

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

// One written on a notification that didn't send: after anything already typed.
let showDraft = null;
export async function keepReply(playerId, text) {
	const id = key(playerId);
	if (!id || !String(text || '').trim()) return;
	await keptReady();
	const was = draftFor(id);
	setDraft(id, was.trim() ? was + '\n' + text : text);
	if (showDraft) showDraft(id);
}

const oneLine = (text) => String(text || '').replace(/\s+/g, ' ').trim();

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

const NOTE_ICONS = { plain: 'unlock', time: 'clock', order: 'refresh' };
const EVENT_ICONS = { e2ee_on: 'lock', e2ee_off: 'unlock', group_created: 'users', group_added: 'userPlus', group_removed: 'userMinus', group_left: 'logout', group_renamed: 'pencil', group_owner: 'crownFill' };

function eventText(m, name) {
	if (!String(m.kind).startsWith('e2ee_')) return m.text;
	if (m.auto) return 'Messages here are end-to-end encrypted.';
	const who = m.from_me ? 'You' : (name || 'They');
	return m.kind === 'e2ee_on' ? who + ' turned on end-to-end encryption. New messages are encrypted.'
		: who + " turned off end-to-end encryption. New messages aren't encrypted.";
}

function nonce() {
	return crypto.randomUUID().replace(/-/g, '');
}

// One to three emoji and nothing else, shown large without a bubble. Spaces between are fine; characters that merely can be emoji ("1", "#", "©") don't count.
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

function highlight(name, q) {
	const text = String(name || '');
	const at = q ? text.toLowerCase().indexOf(q) : -1;
	if (at < 0) return text;
	return [text.slice(0, at), h('mark', null, text.slice(at, at + q.length)), text.slice(at + q.length)];
}

// As the site's search compares.
const fold = (text) => String(text || '').normalize('NFKD').replace(/\p{M}+/gu, '').toLowerCase();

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

// As the site takes it (for=).
const MUTES = [['For 1 Hour', 3600], ['For 8 Hours', 8 * 3600], ['For 1 Week', 7 * 86400], ['Until I Turn It Back On', 'forever']];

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

export function dayLabel(seconds, now = new Date()) {
	const d = new Date(seconds * 1000);
	if (d.toDateString() === now.toDateString()) return 'Today';
	const yesterday = new Date(now);
	yesterday.setDate(now.getDate() - 1);
	if (d.toDateString() === yesterday.toDateString()) return 'Yesterday';
	return d.toLocaleDateString(undefined, { weekday: 'long', month: 'long', day: 'numeric', year: d.getFullYear() === now.getFullYear() ? undefined : 'numeric' });
}

// http, https and www. as on the website and iPhone; opened in the browser.
const LINK = /\b(?:https?:\/\/|www\.)[^\s<>"]+/gi;
export function linked(text) {
	const words = String(text || '');
	const out = [];
	let at = 0;
	for (const match of words.matchAll(LINK)) {
		let url = match[0].replace(/[.,!?;:'"\u2019\u201D\u2026]+$/, '');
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

// As the website and iOS write it: Now, time today, Yesterday, weekday this week, then the date (with year when not this one).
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

// Not a note, and not one deleted (the site doesn't count those).
function newestOwnCandidate(messages) {
	return [...messages].reverse().find((m) => !m.kind && !m.deleted);
}

// With this player's as `emoji`, or off. all: a group's, { emoji, who } each.
function withMine(reactions, emoji) {
	const r = Object.assign({}, reactions, { mine: emoji || null });
	if (!Array.isArray(r.all)) return r;
	r.all = r.all.map((x) => ({ emoji: x.emoji, who: x.who.filter((id) => key(id) !== owner) }));
	const same = r.all.find((x) => x.emoji === emoji);
	if (same) same.who.push(owner);
	else if (emoji) r.all.push({ emoji, who: [owner] });
	r.all = r.all.filter((x) => x.who.length);
	return r;
}

export function mount(container, { app, params, onClose }) {
	// The site's answer for what it can read, plus encrypted conversations this computer opened (main.js searchMessages). null while nothing is typed.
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
	// Not live: every redraw rereads the conversation; changes are said in sayBox.
	const main = h('section', { class: 'dm-main', 'aria-label': 'Conversation' });
	const sayBox = h('div', { class: 'sr-only', role: 'status', 'aria-live': 'polite', 'aria-atomic': 'true' });
	const root = h('div', { class: 'dm' }, side, main, sayBox);
	replace(container, root);

	function searchWrap() {
		searchField = h('input', { class: 'field', type: 'search', placeholder: 'Search Messages', 'aria-label': 'Search Messages', spellcheck: 'false', autocomplete: 'off' });
		const wrap = h('div', { class: 'search-field dm-search' }, icon('search'), searchField);
		searchField.addEventListener('input', () => {
			const q = searchField.value.trim();
			if (!q) return stopSearching();
			if (!searching) searching = { q: '', terms: [], results: [], seq: 0, timer: null, retry: null, rounds: 0, paged: false, wrap };
			clearTimeout(searching.timer);
			searching.timer = setTimeout(() => runSearch(q), 300);
		});
		searchField.addEventListener('keydown', (e) => {
			if (e.key === 'Escape' && searchField.value) { e.stopPropagation(); searchField.value = ''; stopSearching(); }
		});
		return wrap;
	}

	// refresh: asked again while encrypted conversations are walked; the site's answer is reused.
	async function runSearch(q, more = false, refresh = false) {
		const s = searching;
		if (!s || destroyed) return;
		clearTimeout(s.retry);
		const seq = ++s.seq;
		if (!more) { s.q = q; s.terms = q.split(/\s+/).map(fold).filter(Boolean); s.busy = !refresh; }
		if (!more && !refresh) Object.assign(s, { next: null, hasMore: false, tooShort: false, paged: false, rounds: 0 });
		s.loadingMore = more;
		if (!refresh) s.wrap.classList.add('busy');
		if (!more && !s.results.length) drawSearch();
		const result = await get('messageSearch', more ? { q: s.q, before: s.next } : refresh ? { q, refresh: true } : { q });
		if (searching !== s || seq !== s.seq || destroyed) return;
		s.wrap.classList.remove('busy');
		s.busy = false;
		s.loadingMore = false;
		if (!result.ok && !result.data) {
			s.error = result.error && result.error.message === 'Unknown screen.' ? 'update' : (result.error && result.error.message) || "Couldn't search your messages.";
			if (!more && !refresh) s.results = [];
			drawSearch();
			return;
		}
		const d = result.data || {};
		s.error = null;
		const fresh = Array.isArray(d.results) ? d.results : [];
		for (const r of fresh) if (r && r.with && r.with.relation === 'group') noteGroup(r.with, r.group || {});
		const kept = more || refresh ? s.results : [];
		const seen = new Set(kept.map((r) => r.message.id));
		s.results = kept.concat(fresh.filter((r) => r && r.message && !seen.has(r.message.id))).sort((a, b) => b.message.id - a.message.id);
		if (more) s.paged = true;
		// Asked again, it is only the first page: how far the later ones got stays.
		if (!refresh || !s.paged) Object.assign(s, { next: d.next, hasMore: !!d.has_more });
		Object.assign(s, { tooShort: !!d.too_short, offline: !!d.offline, slowDown: !!d.slow_down, indexing: !!d.indexing, unsearchable: Number(d.unsearchable) || 0 });
		drawSearch();
		// Still walking encrypted conversations back: asked again for what turned up.
		if (s.indexing) s.retry = setTimeout(() => { if (searching === s) runSearch(s.q, false, true); }, s.rounds++ < 30 ? 4000 : 15000);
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
			pictureOf({ id: p.id, pfp: p.pfp }, 'md'),
			h('div', { class: 'main' },
				h('div', { class: 'top' },
					h('span', { class: 'name' }, p.username || 'Player'),
					h('span', { class: 'when', title: stamp(m.sent), 'data-sent': m.sent || null }, shortStamp(m.sent))),
				h('div', { class: 'preview' },
					m.encrypted ? h('span', { class: 'dm-hit-lock', title: 'Encrypted: found on this computer' }, icon('lock')) : null,
					m.from_me ? 'You: ' : groups.has(key(p.id)) ? (m.sender_name || nameIn(p.id, m.sender)) + ': ' : '', marked(m.text, searching.terms))));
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
		if (s.slowDown) notes.push("You're searching too quickly. Wait a minute and try again.");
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

	async function openAt(person, id) {
		if (!current || current.id !== key(person.id)) await open(person.id, person);
		if (current && current.id === key(person.id) && !destroyed) goTo(id);
	}

	function noteGroups(data) {
		if (data.groups) groupLimits = Object.assign({ here: true }, data.groups);
		for (const c of Array.isArray(data.conversations) ? data.conversations : []) if (c && c.group) noteGroup(c.with, c.group);
	}

	let inbox = null;
	let inboxSig = '';
	// Each check's turn, and the last one shown or overtaken by a change made here: an answer from before that isn't shown.
	let inboxTurn = 0;
	let inboxFloor = 0;
	const inboxChanged = () => { inboxFloor = inboxTurn; };
	// Pages after the first (Show Older Conversations), kept across refreshes of the first.
	const older = { list: [], next: null, more: false, busy: false, paged: false };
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
		const from = older.paged ? older.next : inbox && inbox.next;
		if (older.busy || !from) return;
		older.busy = true;
		drawInbox();
		const result = await get('conversations', { before: from });
		older.busy = false;
		if (destroyed) return;
		if (result.ok && result.fresh !== false && result.data) {
			noteGroups(result.data);
			const known = new Set(shownConversations().map((c) => key(c.with && c.with.id)));
			const fresh = (Array.isArray(result.data.conversations) ? result.data.conversations : []).filter((c) => !known.has(key(c.with && c.with.id)));
			older.list = older.list.concat(fresh);
			// A page can be all ones already shown (they moved up since). An app from before pages answers the first page again, which goes no further back.
			older.more = !!result.data.has_more && !!result.data.next && Number(result.data.next) < Number(from);
			older.next = result.data.next || null;
			older.paged = true;
		} else {
			app.toast((result.error && result.error.message) || "Couldn't load older conversations.", 'error');
		}
		if (!picking) drawInbox();
	}
	let inboxError = null;
	let sayTimer = null;

	// For a screen reader.
	function say(text) {
		clearTimeout(sayTimer);
		sayBox.textContent = '';
		sayTimer = setTimeout(() => { sayBox.textContent = text; }, 60);
	}

	// A redraw rebuilds the list; the focused control is found again by data-fk.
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
	const inboxSeen = new Map();
	let inboxFresh = true;
	let skew = 0;
	const serverNow = () => Date.now() / 1000 + skew;
	const canEdit = (m) => !!(m && m.from_me && m.id && !m.deleted && !m.sealed && !m.photo && m.editable_until && serverNow() < m.editable_until);

	// Off the first page because of newer ones: they join the older pages, or they'd be in neither.
	function keepPushedOff(data) {
		const idOf = (c) => key(c.with && c.with.id);
		const fresh = Array.isArray(data.conversations) ? data.conversations : [];
		if (!inbox || !Array.isArray(inbox.conversations) || !(older.paged || older.busy) || !data.has_more || !fresh.length) return;
		const still = new Set(fresh.map(idOf));
		const edge = Number(fresh[fresh.length - 1].last && fresh[fresh.length - 1].last.id) || 0;
		const pushed = inbox.conversations.filter((c) => !still.has(idOf(c)) && c.last && Number(c.last.id) < edge);
		const moved = new Set(pushed.map(idOf));
		older.list = pushed.concat(older.list.filter((c) => !moved.has(idOf(c))));
	}

	function renderInbox(result) {
		if (destroyed || !result) return;
		const was = inboxSig;
		const hadError = !!inboxError;
		if (result.ok && result.fresh !== false) outbox.resumeWaiting(Date.now());
		if (result.data) {
			noteOwner(result.data);
			noteGroups(result.data);
			keepPushedOff(result.data);
			inbox = result.data;
			inboxError = result.ok ? null : result;
			inboxSig = JSON.stringify([inbox.conversations, inbox.blocked, inbox.restore_asks]);
			if (Number.isInteger(inbox.unread)) app.setUnreadMessages(inbox.unread);
			if (inbox.pairing_waiting > 0) checkApprovals(inbox.pairing_waiting);
		} else if (!inbox) {
			inboxError = result;
		}
		// A rebuild every 20 seconds took the focus out of it.
		if (!picking && !searching && (inboxSig !== was || !!inboxError !== hadError || !inbox)) drawInbox();
	}

	function loadInbox(cached = false) {
		const turn = ++inboxTurn;
		return load('conversations', {}, (result) => {
			if (turn <= inboxFloor) return;
			if (result && result.fresh !== false) inboxFloor = turn;
			renderInbox(result);
		}, { cached });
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
			pictureOf(p, 'md'),
			h('div', { class: 'main' },
				h('div', { class: 'top' },
					h('span', { class: 'name' }, p.username || 'Player'),
					mutedIcon(c.muted),
					p.label ? h('span', { class: 'sr-only' }, ', ' + p.label + '.') : null,
					h('span', { class: 'when', title: stamp(sent), 'data-sent': sent || null }, shortStamp(sent))),
				Array.isArray(inbox.restore_asks) && inbox.restore_asks.some((a) => key(a) === key(p.id))
					? h('div', { class: 'preview' }, h('span', { class: 'dm-draft' }, 'Asked for your copy of your messages'))
					: draft
					? h('div', { class: 'preview' }, h('span', { class: 'dm-draft' }, 'Draft: '), oneLine(draft))
					: h('div', { class: 'preview' }, (!c.last || c.last.kind || c.last.blocked ? '' : c.last.from_me ? 'You: ' : c.group ? (c.last.sender_name || 'Someone') + ': ' : '') + ((c.last && c.last.preview) || ''))),
			c.unread ? h('span', { class: 'count' + (c.marked_unread ? ' dot' : '') + (!inboxFresh && (!was || unread > was.unread) ? ' pop' : '') + (c.muted ? ' muted' : ''), 'aria-hidden': 'true' },
				c.marked_unread ? '' : String(c.unread)) : null,
			c.unread ? h('span', { class: 'sr-only' }, c.marked_unread ? ', marked unread' : ', ' + c.unread + ' unread') : null);
			row.addEventListener('click', () => open(p.id, p));
			// Backspace is easy to press by mistake.
			row.addEventListener('keydown', (e) => {
				if (e.key === 'Delete') { e.preventDefault(); deleteConversation(p); }
				else if (e.key === 'ContextMenu' || (e.shiftKey && e.key === 'F10')) { e.preventDefault(); convMenu(c); }
			});
			const wrap = h('div', { class: 'dm-conv-wrap' }, row,
				withKey(iconButton('more', 'Options for conversation with ' + (p.username || 'Player'), () => convMenu(c), { class: 'dm-conv-more' }), 'more-' + key(p.id)));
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
			(older.paged ? older.more : inbox.has_more) ? withKey(button(older.busy ? 'Loading…' : 'Show Older Conversations', () => loadOlderInbox(),
				{ kind: 'quiet small dm-older-inbox', disabled: older.busy }), 'older-inbox') : null,
			blocked.length ? h('div', { class: 'dm-section' }, 'Blocked') : null,
			blocked.map((p) => h('div', { class: 'dm-conv blocked' },
				avatar(p.pfp, 'md'),
				h('div', { class: 'main' }, h('div', { class: 'name' }, p.username || 'Player')),
				withKey(button('Unblock', (e) => setBlocked(p, false, e.currentTarget), { kind: 'small' }), 'unblock-' + key(p.id)))));
		refocus(list, fk);
	}

	function convMenu(c) {
		const p = c.with || {};
		app.contextMenu([
			{ id: 'open', label: 'Open' },
			Number(c.unread) > 0 ? { id: 'read', label: 'Mark as Read' } : { id: 'unread', label: 'Mark as Unread' },
			{ type: 'separator' },
			...(c.muted ? [{ id: 'mute:0', label: 'Unmute' }]
				: MUTES.map(([label, length]) => ({ id: 'mute:' + length, label: 'Mute ' + label.charAt(0).toLowerCase() + label.slice(1) }))),
			{ type: 'separator' },
			...(c.group && c.group.state === 'member' ? [{ id: 'leave', label: 'Leave Group…' }] : []),
			{ id: 'delete', label: 'Delete Conversation…' }
		], (choice) => {
			if (choice === 'open') open(p.id, p);
			if (choice === 'leave') leaveGroup(p);
			if (choice === 'read') markConversationRead(c);
			if (choice === 'unread') markConversationUnread(c);
			if (choice === 'delete') deleteConversation(p);
			if (String(choice).startsWith('mute:')) muteConversation(p, String(choice).slice(5));
		});
	}

	async function markConversationRead(c) {
		const p = c.with || {};
		const result = await act('readMessages', { id: p.id });
		if (destroyed) return;
		if (!result.ok) {
			app.toast((result.error && result.error.message) || "Couldn't mark that read.", 'error');
			return;
		}
		inboxChanged();
		c.unread = 0;
		if (current && current.id === key(p.id)) for (const m of current.messages) if (!m.from_me) m.read = true;
		if (result.data && Number.isInteger(result.data.unread)) {
			if (inbox) inbox.unread = result.data.unread;
			app.setUnreadMessages(result.data.unread);
		}
		if (!picking && !searching) drawInbox();
	}

	// Only for this player: the other's Seen stays. An open one closes, as opening it reads it.
	async function markConversationUnread(c) {
		const p = c.with || {};
		const id = key(p.id);
		const result = await act('unreadMessages', { id: p.id });
		if (destroyed) return;
		if (!result.ok) {
			app.toast(result.error && result.error.message === 'Unknown action.' ? 'Update Empanadas.io to mark conversations unread.'
				: (result.error && result.error.message) || "Couldn't mark that unread.", 'error');
			return;
		}
		inboxChanged();
		const row = shownConversations().find((x) => key(x.with && x.with.id) === id);
		if (row) Object.assign(row, { unread: 1, marked_unread: true });
		if (result.data && Number.isInteger(result.data.unread)) {
			if (inbox) inbox.unread = result.data.unread;
			app.setUnreadMessages(result.data.unread);
		}
		if (current && current.id === id) {
			stopThreadPoll();
			stopTyping(current);
			current.photos.close();
			current = null;
			placeholder();
		}
		if (!picking && !searching) drawInbox();
	}

	// Read receipts and typing: turned off, nobody sees that from them and they don't see it from others. The rest is in Encrypted Messages.
	function settingsMenu() {
		const now = (inbox && inbox.settings) || { read_receipts: true, typing: true, encrypt: true };
		const receipts = now.read_receipts !== false;
		const typing = now.typing !== false;
		const checks = !!(app.state.info && app.state.info.menuChecks);
		const toggle = (id, label, on) => (checks ? { id, label, checked: on } : { id, label: label + ': ' + (on ? 'On' : 'Off') });
		app.contextMenu([
			toggle('receipts', 'Read Receipts', receipts),
			toggle('typing', 'Typing Indicator', typing),
			{ type: 'separator' },
			{ id: 'encrypted', label: 'Encrypted Messages…' },
			{ id: 'about', label: 'About Messages' }
		], async (choice) => {
			if (choice === 'about') return openAboutMessages();
			if (choice === 'encrypted') return encryptedMessages();
			const fields = choice === 'receipts' ? { readReceipts: !receipts } : choice === 'typing' ? { typing: !typing } : null;
			const settings = fields && await changeSettings(fields);
			if (!settings) return;
			app.toast(choice === 'receipts'
				? (settings.read_receipts ? 'Read receipts are on.' : 'Read receipts are off. Nobody sees when you\'ve read theirs, and you don\'t see when they\'ve read yours.')
				: (settings.typing ? 'The typing indicator is on.' : 'The typing indicator is off. Nobody sees when you\'re typing, and you don\'t see when they are.'), 'success');
		});
	}
	async function changeSettings(fields) {
		const result = await act('messageSettings', fields);
		if (destroyed) return null;
		if (!result.ok || !result.data || !result.data.settings) {
			app.toast(result.error && result.error.message === 'Unknown action.' ? 'Update Empanadas.io to change message settings.'
				: (result.error && result.error.message) || "Couldn't change that.", 'error');
			return null;
		}
		if (inbox) inbox.settings = result.data.settings;
		return result.data.settings;
	}

	// A device that can open a message seals its key again for another of the player's (lib/api.js historyStep): another device after the player types the code this one shows, or the Message Backup key unlocked with their Backup PIN. The main process seals; this only asks and shows progress.

	const RECOVERY_TRIES = 10;
	// A new Backup PIN; older ones of 4 or 5 digits still open.
	const NEW_PIN_MIN = 6;
	let historyBusy = false;
	let historyHintSeen = false;
	const unknownAction = (result) => !!(result && result.error && result.error.message === 'Unknown action.');
	const errorText = (result, fallback) => (unknownAction(result)
		? 'Update Empanadas.io to restore your messages.' : (result && result.error && result.error.message) || fallback);
	const countText = (n) => (n === 1 ? '1 message' : n.toLocaleString() + ' messages');
	// Newest first, as a share of every message walked when the app says how many (an app from before says only how many it sealed).
	const progressText = (verb, step) => (step.total
		? verb + ' ' + Math.min(100, Math.round((step.walked || step.done || 0) * 100 / step.total)) + '% of ' + countText(step.total) + ', newest first…'
		: verb + ' ' + countText(step.walked || step.granted || step.done || 0) + '…');
	const digits = (text) => String(text || '').replace(/[\s-]/g, '');
	// Also sealed under a passkey or iCloud Keychain: then too many wrong PINs only lock the PIN out.
	const otherCopies = (state) => !!(state && (state.cloud || (Array.isArray(state.passkeys) && state.passkeys.length)));
	const triesText = (left, state) => (left === 1 ? '1 try' : left + ' tries') + ' left before '
		+ (otherCopies(state) ? 'the PIN stops working. Your passkey or iCloud Keychain copy would still open the backup.' : 'the backup is deleted.');
	const PIN_INPUT = { placeholder: 'Backup PIN', type: 'password', inputmode: 'numeric' };

	function sheet(title, message, { cancel = null, code = null, qr = null, body = null, intro = null, foot = null } = {}) {
		const root = document.getElementById('modal-root');
		const text = h('p', null, message);
		let onCancel = null;
		const returnFocus = document.activeElement;
		const onKey = (e) => { if (e.key === 'Escape' && cancel) { e.preventDefault(); e.stopPropagation(); if (onCancel) onCancel(); } };
		document.addEventListener('keydown', onKey, true);
		replace(root, h('div', { class: 'modal-backdrop' },
			h('div', { class: 'modal', role: 'dialog', 'aria-modal': 'true', 'aria-label': title, tabindex: '-1' },
				h('h2', null, title),
				intro,
				qr ? h('div', { class: 'dm-pair-qr' }, qr) : null,
				body,
				code ? h('p', { class: 'dm-pair-code' }, code) : null,
				h('p', { role: 'status' }, text),
				foot,
				cancel ? h('div', { class: 'actions' }, button(cancel, () => { if (onCancel) onCancel(); })) : null)));
		(root.querySelector('.modal > .actions .btn') || root.querySelector('.modal')).focus();
		return {
			set(more) { text.textContent = more; },
			onCancel(fn) { onCancel = fn; },
			close() {
				document.removeEventListener('keydown', onKey, true);
				replace(root);
				document.getElementById('app').inert = false;
				if (returnFocus && returnFocus.isConnected) returnFocus.focus({ preventScroll: true });
			}
		};
	}

	async function runHistory(title, verb) {
		const s = sheet(title, 'Starting…');
		const failed = "Couldn't finish that. Try again.";
		for (let i = 0; i < 2000 && !destroyed; i++) {
			const result = await act('historyStep', {});
			if (!result.ok) {
				if (result.error && result.error.code === 'rate_limited') { s.set('Waiting a moment…'); await new Promise((r) => setTimeout(r, 20000)); continue; }
				s.close();
				app.toast(errorText(result, failed), 'error');
				return null;
			}
			const step = result.data || {};
			s.set(progressText(verb, step));
			if (step.done) { s.close(); return step; }
		}
		s.close();
		if (!destroyed) app.toast(failed, 'error');
		return null;
	}

	// A new PIN, typed twice in one dialog. null: cancelled.
	async function askNewPin(title, message, confirm) {
		for (;;) {
			const attrs = { class: 'field', type: 'password', inputmode: 'numeric', autocomplete: 'off', spellcheck: 'false' };
			const first = h('input', Object.assign({ placeholder: 'New PIN (' + NEW_PIN_MIN + '+ digits)', 'aria-label': 'New Backup PIN' }, attrs));
			const second = h('input', Object.assign({ placeholder: 'Confirm PIN', 'aria-label': 'Confirm Backup PIN' }, attrs));
			const asked = app.confirm({ title, confirm, body: h('div', { class: 'dm-pin-pair' }, message ? h('p', null, message) : null, first, second) });
			first.focus();
			if (!(await asked) || destroyed) return null;
			const pin = digits(first.value);
			if (!new RegExp('^[0-9]{' + NEW_PIN_MIN + ',32}$').test(pin)) { app.toast('Use ' + NEW_PIN_MIN + ' or more digits.', 'error'); continue; }
			if (digits(second.value) !== pin) { app.toast("The PINs don't match.", 'error'); continue; }
			return pin;
		}
	}

	// What opens the backup there is now, to put under a new PIN: the current PIN, or a passkey when the PIN is off, locked or forgotten. null: cancelled; {pin} or {passkey: true}; 'new': a new backup.
	async function currentBackup(state) {
		const old = state.pin === false ? 'other' : await app.confirm({ title: 'Change Backup PIN', confirm: 'Next', other: 'I Forgot It',
			message: 'Enter your current Backup PIN.' + (Number.isInteger(state.attempts_left) && state.attempts_left < RECOVERY_TRIES ? ' ' + triesText(state.attempts_left, state) : ''),
			input: PIN_INPUT });
		if (old === null || destroyed) return null;
		if (old !== 'other') return { pin: digits(old) };
		if (Array.isArray(state.passkeys) && state.passkeys.length) {
			const how = await app.confirm({ title: state.pin_off ? 'Turn On Backup PIN' : 'Use a Passkey Instead', confirm: 'Use Passkey',
				message: state.pin_off ? 'Use your passkey to unlock your backup, then choose a PIN.'
					: (state.pin === false ? 'Your PIN is locked after too many wrong tries. ' : '') + 'Unlock your backup with its passkey to keep it as it is.' });
			if (!how || destroyed) return null;
			return { passkey: true };
		}
		const lose = otherCopies(state) ? ' Passkeys you added stop restoring it and need to be added again, and the iCloud Keychain copy is removed.' : '';
		return (await app.confirm({ title: 'Make a new backup?', confirm: 'Make a New Backup', danger: true,
			message: "Without your current PIN, this makes a new backup from the messages this computer can read. Anything only your other devices could read isn't in it." + lose })) ? 'new' : null;
	}

	const backedUpText = (done) => (done.granted ? countText(done.granted) + ' backed up. ' : '')
		+ (done.unopenable ? countText(done.unopenable) + " older ones couldn't be, because this computer can't read them. Turn backup on from a device that can to include them. " : '')
		+ 'New messages are backed up as they arrive.';

	async function backupDone(title, extra) {
		historyBusy = true;
		try {
			const done = await runHistory('Backing up…', 'Backed up');
			if (done) await app.confirm({ title, cancel: null, confirm: 'OK', message: backedUpText(done) + ' ' + extra });
		} finally {
			historyBusy = false;
		}
	}

	// Turn On: a passkey when the account has one that syncs (nothing to remember, and stronger than a PIN), else a Backup PIN.
	async function turnOnBackup() {
		if (historyBusy) return;
		const found = await act('recoveryState', {});
		if (destroyed) return;
		if (!found.ok || !found.data || !found.data.available) { app.toast(errorText(found, "Message Backup isn't available right now."), 'error'); return; }
		if (!(found.data.account_passkeys || []).length) return backupWithPin();
		const how = await app.confirm({ title: 'Back up your messages', confirm: 'Use Passkey', other: 'Use a PIN Instead',
			message: "Use your passkey, and a new phone or computer can restore your encrypted messages with it. There's nothing else to remember." });
		if (how === 'other') return backupWithPin();
		if (!how || destroyed) return;
		historyBusy = true;
		let made;
		try {
			made = await withPasskey('setUpPasskeyRecovery', {}, 'Back up your messages');
		} finally {
			historyBusy = false;
		}
		if (destroyed) return;
		if (!made.ok) {
			if (unknownAction(made)) return backupWithPin();
			if (made.error && made.error.code === 'not_synced') {
				return (await app.confirm({ title: 'Use a PIN instead', message: made.error.message, confirm: 'Choose a PIN' })) ? backupWithPin() : undefined;
			}
			return passkeyFailed(made, "Couldn't turn on Message Backup.");
		}
		backupState = (made.data && made.data.recovery) || { available: true, set: true };
		return backupDone('Message Backup is on', 'Your passkey restores them on a new phone or computer.');
	}

	async function finishBackup() {
		if (historyBusy) return;
		const ready = await act('finishBackup', {});
		if (destroyed) return;
		if (!ready.ok) { app.toast(errorText(ready, "Couldn't finish that. Try again."), 'error'); return; }
		return backupDone('Message Backup is finished', '');
	}

	async function backupWithPin() {
		const pin = await askNewPin('Set a Backup PIN',
			'Choose a PIN of ' + NEW_PIN_MIN + " or more digits. You'll need it to restore your messages on a new device. We can't see it or reset it.", 'Turn On');
		if (!pin || destroyed || historyBusy) return;
		historyBusy = true;
		let made;
		try {
			const s = sheet('Backing up…', 'Locking the backup with your PIN…');
			made = await act('setUpRecovery', { pin });
			s.close();
		} finally {
			historyBusy = false;
		}
		if (!made.ok) { app.toast(errorText(made, "Couldn't turn on Message Backup."), 'error'); return; }
		backupState = { available: true, set: true };
		return backupDone('Message Backup is on', "Keep your PIN somewhere safe: we can't reset it.");
	}

	// Advanced: a new PIN for the same backup (or the first one, when it has only passkeys), so its passkeys and iCloud Keychain copy stay.
	async function changePin() {
		if (historyBusy) return;
		const found = await act('recoveryState', {});
		if (destroyed) return;
		if (!found.ok || !found.data) { app.toast(errorText(found, "Couldn't check your message backup."), 'error'); return; }
		const state = found.data;
		if (!state.set) return backupWithPin();
		const by = await currentBackup(state);
		if (!by || destroyed) return advancedPanel();
		if (by === 'new') return backupWithPin();
		const pin = await askNewPin(state.pin_off ? 'Turn On Backup PIN' : 'New Backup PIN', 'Choose a PIN of ' + NEW_PIN_MIN + ' or more digits.',
			state.pin_off ? 'Turn On' : 'Change PIN');
		if (!pin || destroyed) return advancedPanel();
		historyBusy = true;
		let changed;
		try {
			const payload = Object.assign({ pin }, by.passkey ? { passkey: true } : { old: by.pin });
			if (by.passkey) changed = await withPasskey('changeRecoveryPin', payload, state.pin_off ? 'Turn On Backup PIN' : 'Change Backup PIN');
			else {
				const s = sheet('Changing your PIN…', 'Checking your current PIN…');
				changed = await act('changeRecoveryPin', payload);
				s.close();
			}
		} finally {
			historyBusy = false;
		}
		if (destroyed) return;
		const code = changed.error && changed.error.code;
		if (changed.ok) app.toast(state.pin_off ? "Your Backup PIN is on. Keep it somewhere safe: we can't reset it." : "Backup PIN changed. Keep it somewhere safe: we can't reset it.", 'success');
		else if (code === 'wrong_pin') app.toast('Wrong PIN. ' + triesText(changed.error.attemptsLeft, state), 'error');
		else passkeyFailed(changed, unknownAction(changed) ? 'Update Empanadas.io to change your PIN.' : "Couldn't change your PIN.");
		return advancedPanel();
	}

	async function turnPinOff() {
		if (!(await app.confirm({ title: 'Turn off your Backup PIN?', confirm: 'Turn Off', danger: true,
			message: 'Your passkey will be the only way to restore your messages on a new device. You can turn the PIN on again here.' }))) return advancedPanel();
		const off = await act('recoveryPinOff', {});
		app.toast(off.ok ? 'Your Backup PIN is off. Your passkey restores your messages.' : errorText(off, "Couldn't turn it off."), off.ok ? 'success' : 'error');
		return advancedPanel();
	}

	async function turnOffBackup() {
		if (!(await app.confirm({ title: 'Turn off Message Backup?', message: 'The backup is deleted, with its passkeys and iCloud Keychain copy. A new device will only be able to restore your messages from a device you still have.', confirm: 'Turn Off', danger: true }))) return advancedPanel();
		const off = await act('recoveryOff', {});
		app.toast(off.ok ? 'Message Backup is off.' : errorText(off, "Couldn't turn it off."), off.ok ? 'success' : 'error');
		if (off.ok) backupState = { available: true, set: false };
		return off.ok ? encryptedMessages() : advancedPanel();
	}

	// The Mac's passkey sheet, or the player's browser when this computer can't ask itself (lib/api.js passkeyAnswer()).
	async function withPasskey(action, payload, title, message) {
		const s = sheet(title, (message ? message + ' ' : '') + 'Use your passkey to continue. If your browser opens, finish there and come back.', { cancel: 'Cancel' });
		s.onCancel(() => act('passkeyCancel', {}));
		const result = await act(action, payload);
		s.close();
		return result;
	}
	const passkeyFailed = (result, fallback) => {
		if (result.error && result.error.code === 'cancelled') return;
		app.toast(errorText(result, fallback), 'error');
	};

	// The backup's first passkey turns the PIN off when it syncs; one kept on a single device leaves the PIN on.
	async function addBackupPasskey(state, back) {
		back = back || advancedPanel;
		if (historyBusy) return;
		if (!(state.account_passkeys || []).length) { app.toast('Your account has no passkeys yet. Add one on your account page first.', 'error'); return back(); }
		const has = (state.passkeys || []).length;
		let by;
		if (state.pin !== false) {
			const pin = await app.confirm({ title: has ? 'Add a Passkey' : 'Use a Passkey Instead', confirm: 'Next', input: PIN_INPUT,
				message: has ? 'Enter your Backup PIN first. A wrong PIN uses one of your tries.'
					: 'Enter your Backup PIN, then choose your passkey. After that your passkey restores your messages and your PIN is turned off.' });
			if (pin === null || destroyed) return back();
			by = { pin: digits(pin) };
		} else if (has) {
			if (!(await app.confirm({ title: 'Add a Passkey', message: 'First, use a passkey your backup already has. Then choose the one to add.', confirm: 'Next' }))) return back();
			by = { passkey: true };
		} else {
			app.toast('Your PIN is locked after too many wrong tries. Set a new one first.', 'error');
			return back();
		}
		historyBusy = true;
		let added;
		try {
			added = await withPasskey('addBackupPasskey', by, 'Choose a passkey',
				'Anyone who can use this passkey, for example in a shared password manager, can restore your messages too.');
		} finally {
			historyBusy = false;
		}
		if (destroyed) return;
		const d = added.data || {};
		if (added.ok) {
			app.toast(d.pinOff ? 'Your passkey restores your messages now, so your Backup PIN is turned off.'
				: d.synced === false && state.pin !== false ? "That passkey can restore your messages on this device. Your Backup PIN stays on, since this passkey doesn't sync to your other devices."
				: 'That passkey can restore your messages now.', 'success');
		} else if (added.error && added.error.code === 'wrong_pin') app.toast('Wrong PIN. ' + triesText(added.error.attemptsLeft, state), 'error');
		else passkeyFailed(added, "Couldn't add the passkey.");
		return back();
	}

	async function removeBackupPasskey(p) {
		if (!(await app.confirm({ title: 'Stop using ' + (p.name || 'this passkey') + ' for Message Backup?', danger: true, confirm: 'Stop Using',
			message: "It won't restore your messages any more. It still signs you in." }))) return advancedPanel();
		const gone = await act('removeBackupPasskey', { credential: p.credential });
		app.toast(gone.ok ? 'That passkey no longer restores your messages.' : errorText(gone, "Couldn't remove it."), gone.ok ? 'success' : 'error');
		return advancedPanel();
	}

	async function removeCloudCopy() {
		if (!(await app.confirm({ title: 'Remove the iCloud Keychain copy?', danger: true, confirm: 'Remove',
			message: 'Your Apple devices will need your Backup PIN or a passkey to restore your messages. The backup itself stays on.' }))) return advancedPanel();
		const gone = await act('recoveryCloudOff', {});
		app.toast(gone.ok ? 'The iCloud Keychain copy was removed.' : errorText(gone, "Couldn't remove it."), gone.ok ? 'success' : 'error');
		return advancedPanel();
	}

	// kind: 'passkey' or 'cloud' (the iOS app's copy in iCloud Keychain). Neither uses a PIN try.
	async function restoreWithKey(kind, convo) {
		historyBusy = true;
		let opened;
		try {
			if (kind === 'passkey') opened = await withPasskey('openPasskeyRecovery', {}, 'Restore your messages');
			else {
				const s = sheet('Restoring…', 'Reading your iCloud Keychain…');
				opened = await act('openCloudRecovery', {});
				s.close();
			}
		} finally {
			historyBusy = false;
		}
		if (destroyed) return;
		if (!opened.ok) {
			if (opened.error && opened.error.code === 'cancelled') return;
			return pairThisComputer({ convo, said: errorText(opened, "Your backup couldn't be opened.") });
		}
		historyBusy = true;
		try {
			const done = await runHistory('Restoring…', 'Unlocked');
			if (done) await afterReceived(done);
		} finally {
			historyBusy = false;
		}
	}

	const seenText = (sec) => {
		if (!sec) return '';
		const d = new Date(sec * 1000), now = new Date();
		if (d.toDateString() === now.toDateString()) return 'Used today';
		const yesterday = new Date(now); yesterday.setDate(now.getDate() - 1);
		if (d.toDateString() === yesterday.toDateString()) return 'Used yesterday';
		return 'Last used ' + d.toLocaleDateString([], { month: 'short', day: 'numeric', year: d.getFullYear() === now.getFullYear() ? undefined : 'numeric' });
	};

	// What restores the backup now, in a sentence. Nothing at all: its only passkey was taken off the account.
	function backupText(state) {
		const passkeys = !!(state.passkeys && state.passkeys.length), pin = state.pin !== false;
		if (passkeys && pin) return 'Your passkey or Backup PIN restores your messages on a new device.';
		if (passkeys) return 'Your passkey restores your messages on a new device.';
		if (pin) return 'Your Backup PIN restores your messages on a new device.';
		if (state.cloud) return 'iCloud Keychain restores your messages on your Apple devices.';
		return '';
	}

	// The panels' shared pieces: a row is a title, a line under it and at most a couple of buttons.
	function panelKit() {
		const kit = { next: null };
		kit.go = (run) => () => {
			kit.next = run;
			const close = document.querySelector('#modal-root .modal .actions .btn');
			if (close) close.click();
		};
		kit.button = (label, run, kind) => button(label, kit.go(run), { kind: 'small' + (kind ? ' ' + kind : '') });
		kit.row = (title, detail, ...actions) => h('div', { class: 'dm-enc-row' },
			h('div', { class: 'dm-enc-text' }, h('strong', null, title), detail ? h('span', null, detail) : null),
			actions.filter(Boolean).length ? h('div', { class: 'dm-enc-actions' }, ...actions.filter(Boolean)) : null);
		kit.head = (text) => h('h3', { class: 'dm-enc-head' }, text);
		return kit;
	}
	const PHOTO_DAYS = [[0, 'Never'], [7, '7 Days'], [30, '30 Days'], [90, '90 Days'], [365, '1 Year']];
	const photoCount = (n) => plural(n, 'photo');
	const megabytes = (bytes) => {
		const mb = bytes / 1e6;
		return (mb > 0 && mb < 0.1 ? '0.1' : mb.toLocaleString(undefined, { maximumFractionDigits: mb < 10 ? 1 : 0 })) + ' MB';
	};
	const backupDay = (sec) => new Date(sec * 1000).toLocaleDateString([], { month: 'short', day: 'numeric', year: 'numeric' });

	// Settings > Encrypted Messages: whether the backup is on and how it restores, and this computer. The rest is under Advanced.
	async function encryptedMessages() {
		if (historyBusy) return;
		const found = await act('recoveryState', {});
		if (destroyed) return;
		if (!found.ok || !found.data) { app.toast(errorText(found, "Couldn't check your encrypted messages."), 'error'); return; }
		const state = found.data;
		backupState = state;
		const kit = panelKit();
		const unreadable = !!(current && current.messages && current.messages.some((m) => m.sealed && !m.deleted));
		const rows = [];
		if (state.available) {
			const lost = state.set && !backupText(state);
			const canKey = state.set && !lost && state.pin !== false && !(state.passkeys || []).length && (state.account_passkeys || []).length > 0;
			rows.push(!state.set ? kit.row('Message Backup: Off', 'Turn it on to keep your messages if you get a new phone or computer.',
					kit.button('Turn On', turnOnBackup, 'primary'))
				: lost ? kit.row("Message Backup can't be opened", 'Its passkey was removed from your account. Turn it on again to make a new backup.',
					kit.button('Turn On Again', turnOnBackup, 'primary'))
				: state.unfinished ? kit.row('Message Backup: Not Finished', 'It stopped before all your earlier messages were backed up.', kit.button('Finish', finishBackup, 'primary'))
				: kit.row('Message Backup: On', backupText(state) + (canKey ? ' A passkey is easier and safer.' : ''),
					canKey ? kit.button('Use a Passkey', () => addBackupPasskey(state, encryptedMessages), 'primary') : null));
		}
		rows.push(kit.row('This Computer', unreadable ? "Some messages can't be read here yet." : 'New here? Bring over your earlier messages.',
			kit.button(unreadable ? 'Restore' : 'Restore Messages', () => restoreMessages(current), unreadable ? 'primary' : '')));
		const more = h('button', { type: 'button', class: 'dm-enc-more' }, h('span', null, 'Advanced'), icon('chevron'));
		more.addEventListener('click', kit.go(advancedPanel));
		rows.push(more);
		await app.confirm({ title: 'Encrypted Messages', body: h('div', { class: 'dm-enc' }, ...rows), cancel: null, confirm: 'Done' });
		if (kit.next && !destroyed) await kit.next();
	}

	// Encrypted Messages > Advanced: what few people need. Encrypting new conversations, the backup's PIN, passkeys and iCloud Keychain copy, devices, and forgetting this computer.
	async function advancedPanel() {
		if (historyBusy) return;
		let [found, kept] = await Promise.all([act('messageDevices', {}), act('messageStorage', {})]);
		let devices = null, own = null, state;
		if (found.ok && found.data) {
			devices = Array.isArray(found.data.devices) ? found.data.devices : [];
			own = found.data.own || null;
			state = found.data.recovery || { available: false };
		} else if (unknownAction(found)) {
			found = await act('recoveryState', {});
			if (!found.ok || !found.data) { app.toast(errorText(found, "Couldn't check your encrypted messages."), 'error'); return; }
			state = found.data;
		} else {
			app.toast(errorText(found, "Couldn't check your encrypted messages."), 'error');
			return;
		}
		if (destroyed) return;
		backupState = state;
		const kit = panelKit();
		const settings = (inbox && inbox.settings) || { encrypt: true };
		const encrypt = h('input', { type: 'checkbox', class: 'switch', role: 'switch', 'aria-label': 'Encrypt New Conversations' });
		encrypt.checked = settings.encrypt !== false;
		encrypt.addEventListener('change', async () => {
			const want = encrypt.checked;
			encrypt.disabled = true;
			const saved = await changeSettings({ encrypt: want });
			encrypt.disabled = false;
			if (!saved || saved.encrypt === undefined || saved.encrypt !== want) {
				if (saved && saved.encrypt === undefined) app.toast('Update Empanadas.io to change this.', 'error');
				encrypt.checked = !want;
			}
		});
		const rows = [kit.head('Encryption'),
			h('div', { class: 'dm-enc-row' },
				h('div', { class: 'dm-enc-text' }, h('strong', null, 'Encrypt New Conversations'),
					h('span', null, "Off, new conversations aren't encrypted unless you or your friend turn it on in the conversation's menu.")),
				encrypt)];
		if (state.available && state.set) {
			const passkeys = Array.isArray(state.passkeys) ? state.passkeys : [], account = Array.isArray(state.account_passkeys) ? state.account_passkeys : [];
			rows.push(kit.head('Message Backup'),
				state.pin_off ? kit.row('Backup PIN: Off', 'Your passkey restores your messages instead.', kit.button('Turn On', changePin))
					: state.pin === false ? kit.row('Backup PIN: Locked', 'Too many wrong tries.', kit.button('Set a New PIN', changePin))
					: kit.row('Backup PIN', state.created ? 'Set ' + backupDay(state.created) : '', kit.button('Change', changePin),
						passkeys.length ? kit.button('Turn Off', turnPinOff, 'danger') : null),
				...passkeys.map((p) => kit.row(p.name || 'Passkey', 'Passkey' + (p.created ? ', added ' + backupDay(p.created) : ''),
					kit.button('Remove', () => removeBackupPasskey(p), 'danger'))),
				account.length ? kit.row(passkeys.length ? 'Another Passkey' : 'Passkey', 'Restore with a passkey instead of a PIN.',
					kit.button('Add', () => addBackupPasskey(state, advancedPanel))) : null,
				state.cloud ? kit.row('iCloud Keychain', state.cloudReady ? 'This Mac and your Apple devices restore without the PIN.' : 'Your Apple devices restore without the PIN.',
					kit.button('Remove', removeCloudCopy, 'danger')) : null,
				kit.row('Turn Off Message Backup', 'Deletes the backup. A new device can still restore from one you have.', kit.button('Turn Off', turnOffBackup, 'danger')));
		}
		if (devices) {
			const sorted = devices.slice().sort((a, b) => (b.device === own) - (a.device === own));
			rows.push(kit.head('Your Devices'), ...sorted.map((d) => d.device === own
				? kit.row(d.label || 'This computer', 'This computer')
				: kit.row(d.label || 'Unnamed device', seenText(d.seen), kit.button('Remove', () => removeDevice(d), 'danger'))));
		} else rows.push(kit.head('Your Devices'));
		rows.push(kit.row('Approve a Device', 'When a new device of yours shows a code, enter it here.', kit.button('Enter Code', () => sendHistory())),
			...(kept.ok && kept.data ? storageRows(kit, kept.data) : []),
			kit.head('This Computer'),
			kit.row('Sign Out and Forget', "On a shared computer, so your messages don't stay here.", kit.button('Sign Out', forgetThisComputer, 'danger')));
		const r = await app.confirm({ title: 'Advanced', body: h('div', { class: 'dm-enc' }, ...rows.filter(Boolean)), cancel: null, confirm: 'Back' });
		if (destroyed) return;
		if (kit.next) return kit.next();
		if (r === true) return encryptedMessages();
	}

	// What the player's photos take up on the site, and deleting them, some on their own, or everything they sent.
	function storageRows(kit, storage) {
		const used = megabytes(storage.used) + ' of ' + megabytes(storage.limit) + ' used';
		const part = Math.min(100, storage.limit ? storage.used / storage.limit * 100 : 0);
		const after = h('select', { class: 'field', 'aria-label': 'Delete Photos After' }, PHOTO_DAYS.map(([n, text]) => h('option', { value: String(n) }, text)));
		after.value = String(storage.days);
		after.addEventListener('change', () => kit.go(() => setPhotoDays(Number(after.value), storage.days))());
		return [kit.head('Storage'),
			h('div', { class: 'dm-enc-row' }, h('div', { class: 'dm-enc-text' }, h('strong', null, "Photos You've Sent"),
				h('div', { class: 'meter' + (part >= 90 ? ' is-full' : ''), role: 'progressbar', 'aria-label': 'Photo storage', 'aria-valuemin': '0', 'aria-valuemax': '100',
					'aria-valuenow': String(Math.round(part)), 'aria-valuetext': used }, h('span', { style: { width: part + '%' } })),
				h('span', null, used + ', ' + photoCount(storage.photos) + '.'),
				storage.clearing ? h('span', null, megabytes(storage.clearing) + ' is from deleted photos, and frees up within 30 days.') : null)),
			h('div', { class: 'dm-enc-row' }, h('div', { class: 'dm-enc-text' }, h('strong', null, 'Delete Photos After'),
				h('span', null, "Photos you've sent are deleted for everyone once they're this old.")), after),
			storage.photos ? kit.row('Delete All Photos', "Every photo you've sent, for everyone.", kit.button('Delete', clearPhotos, 'danger')) : null,
			kit.row('Erase All Messages', "Everything you've sent, for everyone, and empties your inbox.", kit.button('Erase', eraseMessages, 'danger'))];
	}

	function photosGone(answer) {
		if (Number.isInteger(answer.unread)) app.setUnreadMessages(answer.unread);
		inboxChanged();
		loadInbox();
	}

	async function setPhotoDays(days, was) {
		const text = PHOTO_DAYS.find(([n]) => n === days)[1].toLowerCase();
		if (days && (!was || days < was) && !(await app.confirm({ title: 'Delete photos after ' + text + '?', danger: true, confirm: 'Turn On',
			message: "Photos you've sent that are already older than that are deleted now, with their captions, for everyone. This can't be undone." }))) return advancedPanel();
		const result = await act('messageSettings', { photoDays: days });
		if (destroyed) return;
		if (result.ok && result.data && result.data.settings) {
			if (inbox) inbox.settings = result.data.settings;
			photosGone(result.data);
			app.toast(!days ? 'Your photos are kept until you delete them.'
				: 'Photos are deleted after ' + text + '.' + (result.data.deleted ? ' ' + photoCount(result.data.deleted) + ' deleted now.' : ''), 'success');
		} else app.toast(errorText(result, "Couldn't change that."), 'error');
		return advancedPanel();
	}

	async function clearPhotos() {
		if (!(await app.confirm({ title: 'Delete all photos?', danger: true, confirm: 'Delete All Photos',
			message: "Every photo you've sent is deleted, with its caption, for everyone. Photos others sent you stay. This can't be undone." }))) return advancedPanel();
		const result = await act('clearPhotos', {});
		if (destroyed) return;
		if (result.ok) photosGone(result.data || {});
		app.toast(result.ok ? photoCount((result.data && result.data.deleted) || 0) + ' deleted.' : errorText(result, "Couldn't delete them."), result.ok ? 'success' : 'error');
		return advancedPanel();
	}

	async function eraseMessages() {
		if (!(await app.confirm({ title: 'Erase all messages?', danger: true, confirm: 'Erase All Messages',
			message: "Everything you've sent, in every conversation, is deleted for everyone, and your inbox is emptied. What others sent you stays with them, and shows again if you open the conversation. This can't be undone." }))) return advancedPanel();
		const result = await act('eraseMessages', {});
		if (destroyed) return;
		if (!result.ok) { app.toast(errorText(result, "Couldn't erase them."), 'error'); return advancedPanel(); }
		inboxChanged();
		for (const id of new Set([...Object.keys(unsentAll()), ...Object.keys(draftsAll()), ...(current ? [current.id] : [])])) {
			for (const p of attachedTo(id)) detach(id, p);
			outbox.empty(id);
			setDraft(id, '');
		}
		if (inbox) inbox.conversations = [];
		older.list = [];
		app.setUnreadMessages(Number((result.data && result.data.unread) || 0));
		app.toast('All your messages are erased.', 'success');
		if (current) {
			stopThreadPoll();
			stopTyping(current);
			current.photos.close();
			current = null;
			placeholder();
		}
		if (!picking && !searching) drawInbox();
		loadInbox();
	}

	async function forgetThisComputer() {
		if (!(await app.confirm({ title: 'Sign out and forget this computer?', danger: true, confirm: 'Sign Out and Forget',
			message: 'It stops getting your encrypted messages, and what it could read is gone from it. Signing in here again needs another device or Message Backup to restore them.' }))) return advancedPanel();
		await act('forgetMessageKey', {}).catch(() => null);
		await window.native.session.signOut();
	}

	async function removeDevice(d) {
		const name = d.label || 'this device';
		if (!(await app.confirm({ title: 'Remove ' + name + '?', danger: true, confirm: 'Remove',
			message: "It's signed out and stops getting your encrypted messages. If you don't recognize it, change your password too." }))) return advancedPanel();
		const gone = await act('forgetDevice', { device: d.device });
		app.toast(gone.ok ? name + (gone.data && gone.data.signed_out ? ' was removed and signed out.' : " was removed. If it's still signed in, sign out on it too.") : errorText(gone, "Couldn't remove it."), gone.ok ? 'success' : 'error');
		return advancedPanel();
	}

	// What a grant run did, and why when it sent nothing: { title, text, warn }. done: { granted, unopenable, walked }; unopenable:
	// messages the granting key couldn't open itself. kind: 'sent' (to name), 'copy' (to name's new device), 'restored' (from the
	// backup), 'received' (another device sent them here; unopenable null when it didn't say).
	function grantResult(kind, done, name) {
		const n = done.granted || 0, missing = done.unopenable || 0;
		const older = missing === 1 ? '1 older message' : missing + ' older messages';
		const ok = (title, text) => ({ title, text, warn: false });
		const none = (title, text) => ({ title, text, warn: true });
		if (kind === 'sent' || kind === 'copy') {
			const where = kind === 'copy' ? name + "'s new device" : name;
			const title = kind === 'copy' ? 'Copy sent' : 'Device approved';
			if (n) return ok(title, countText(n) + ' can be read on ' + where + ' now.'
				+ (missing ? ' ' + countText(missing) + " couldn't be sent, because this computer can't read them either." : ''));
			if (missing) return none('Nothing could be sent', "This computer can't read the " + older + ' either: they were sent before it had its key.'
				+ (kind === 'sent' ? ' Approve ' + name + " from a device you've had longer, or use your Backup PIN." : ''));
			return ok(title, done.walked ? where.charAt(0).toUpperCase() + where.slice(1) + ' can already read everything this computer can.' : 'There were no encrypted messages to send.');
		}
		if (kind === 'restored') {
			if (n) return ok('Messages restored', countText(n) + ' can be read here now.'
				+ (missing ? ' ' + countText(missing) + " weren't in your backup: they were sent before it was set up, and the device that set it up couldn't read them." : ''));
			if (missing) return none('Nothing to restore', "Your backup doesn't have your older messages: " + countText(missing)
				+ " were sent before it was set up, and the device that set it up couldn't read them. Approve this computer from another device of yours instead.");
			return ok('Messages restored', done.walked ? 'This computer can already read everything in your backup.' : "Your backup doesn't have any encrypted messages yet.");
		}
		if (done.unopenable === null || done.unopenable === undefined) {
			if (done.granted === undefined) return ok('Messages restored', 'Your other device approved this computer, so it can read your encrypted messages now.');
			if (!n) return none('Nothing was sent', "Your other device approved this computer but didn't send any messages. It may not be able to read your older messages either.");
		}
		if (n) return ok('Messages restored', countText(n) + ' can be read here now.'
			+ (missing ? ' ' + countText(missing) + " couldn't be sent: your other device can't read them either." : ''));
		if (missing) return none('Nothing was sent', "Your other device can't read your " + older
			+ " either: they were sent before it had its key. Try a device you've had longer, or your Backup PIN.");
		return ok('Messages restored', 'This computer can already read everything your other device can.');
	}

	// This computer can read more now: what it kept sealed goes and everything is fetched again. done: from the backup; else
	// result: what the approving device said (pairState()).
	async function afterReceived(done, result) {
		if (!done) await act('historyReceived', {});
		const said = done ? grantResult('restored', done) : grantResult('received', result ? { granted: result.sent, unopenable: result.unopenable } : {});
		await app.confirm({ title: said.title, cancel: 'Close', confirm: 'OK', message: said.text });
		if (destroyed) return;
		historyHintSeen = true;
		loadInbox();
		if (current) open(current.raw, current.with);
	}

	// One screen: the QR code and code for another device, and the Backup PIN beside it when there's a backup.
	const copyLater = new Set();
	async function askForCopy(convo) {
		if (historyBusy || !convo) return;
		const name = (convo.with && convo.with.username) || 'them';
		if (!(await app.confirm({ title: 'Ask ' + name + ' for their copy?', confirm: 'Ask',
			message: name + ' will be asked to send the messages here that their device can read to this computer. Only the messages between the two of you, and only if they agree.' }))) return;
		const result = await act('restoreAsk', { id: convo.raw });
		if (!result.ok) { app.toast(errorText(result, "Couldn't ask. Try again."), 'error'); return; }
		convo.restore = Object.assign({ theirs: null }, convo.restore || {}, { mine: result.data.restore || null });
		if (current === convo) drawMessages(false);
		app.toast('Asked ' + name + '. Their copy shows up here once they send it.', 'success');
	}
	async function cancelAsk(convo) {
		const result = await act('restoreCancel', { id: convo.raw });
		if (!result.ok) { app.toast(errorText(result, "Couldn't cancel. Try again."), 'error'); return; }
		if (convo.restore) convo.restore.mine = null;
		if (current === convo) drawMessages(false);
	}
	// While their copy arrives the conversation is fetched again (at most every 30 seconds) so what can be read now shows. True when it was.
	function watchCopy(convo) {
		const asked = convo.restore && convo.restore.mine;
		if (!asked) return false;
		const done = asked.progress ? asked.progress.done || 0 : 0;
		const finished = asked.state === 'done';
		const moved = convo.copySeen !== undefined && done !== convo.copySeen;
		convo.copySeen = done;
		if (!finished && !(moved && Date.now() - (convo.copyOpened || 0) > 30000)) return false;
		if (!finished && !convo.messages.some((m) => m.sealed && !m.deleted)) return false;
		convo.restore.mine = null;
		convo.copyOpened = Date.now();
		const cleared = finished ? act('restoreCancel', { id: convo.raw }) : Promise.resolve();
		if (finished) app.toast(((convo.with && convo.with.username) || 'They') + ' sent their copy. Messages they could read are here now.', 'success');
		cleared.then(() => { if (!destroyed && current === convo) fetchThread(convo, null); });
		return true;
	}
	const agoText = (seconds) => {
		if (!seconds) return '';
		const s = Math.max(0, serverNow() - seconds);
		return s < 90 ? 'just now' : s < 5400 ? Math.round(s / 60) + ' minutes ago' : s < 129600 ? Math.round(s / 3600) + ' hours ago' : Math.round(s / 86400) + ' days ago';
	};
	async function sendCopy(convo, ask) {
		if (historyBusy) return;
		const name = (convo.with && convo.with.username) || 'They';
		const choice = await app.confirm({ title: 'Send your copy to ' + name + '?', confirm: 'Send My Copy', cancel: 'Later', other: 'Decline', otherDanger: true,
			message: name + ' asked ' + (agoText(ask.created) ? agoText(ask.created) + ' ' : '') + 'from “' + (ask.label || 'a new device') + '”. It will be able to read every message between you that this computer can. Your other conversations aren\'t included.',
			body: h('div', null,
				h('p', null, h('strong', null, 'Only send it if you know ' + name + " got a new device. Anyone signed in to their account can ask.")),
				h('p', null, 'Call or meet ' + name + ' and have them read you the 16-character code shown where they asked, then type it here.')),
			input: { placeholder: 'XXXX-XXXX-XXXX-XXXX' } });
		if (choice === 'other') {
			const result = await act('restoreDecline', { id: convo.raw, device: ask.device });
			if (!result.ok) { app.toast(errorText(result, "Couldn't decline. Try again."), 'error'); return; }
			if (convo.restore) convo.restore.theirs = null;
			if (current === convo) drawMessages(false);
			app.toast('Declined. ' + name + ' can ask again tomorrow.', 'success');
			loadInbox();
			return;
		}
		if (typeof choice !== 'string') { copyLater.add(convo.id + ':' + ask.device); if (current === convo) drawMessages(false); return; }
		historyBusy = true;
		try {
			const started = await act('restoreStart', { id: convo.raw, device: ask.device, code: choice });
			if (!started.ok) { app.toast(errorText(started, "Couldn't send your copy. Try again."), 'error'); return; }
			const done = await runHistory('Sending your copy…', 'Sent');
			if (done) {
				if (convo.restore) convo.restore.theirs = null;
				const said = grantResult('copy', done, name);
				app.toast(said.text, said.warn ? 'error' : 'success');
				loadInbox();
			}
		} finally {
			historyBusy = false;
		}
		if (!destroyed && current === convo) drawMessages(false);
	}

	/*
	 * Restore Messages picks the way for the player: iCloud Keychain on a Mac that has it, the
	 * backup's passkey, else its PIN, else another device (the code and QR code). convo: the
	 * conversation it was opened from, whose friend can be asked for their copy when nothing else works.
	 */
	async function restoreMessages(convo) {
		if (historyBusy) return;
		const state = await act('recoveryState', {});
		if (destroyed) return;
		if (!state.ok) { app.toast(errorText(state, "Couldn't check your message backup."), 'error'); return; }
		return restoreFrom(state.data && state.data.available && state.data.set ? state.data : null, convo && !convo.group ? convo : null);
	}
	const backupOpens = (backup) => (!backup ? null : backup.cloudReady ? 'cloud'
		: Array.isArray(backup.passkeys) && backup.passkeys.length ? 'passkey' : backup.pin !== false ? 'pin' : null);
	async function restoreFrom(backup, convo, said) {
		const way = backupOpens(backup);
		if (way === 'cloud') return restoreWithKey('cloud', convo);
		if (way === 'passkey') {
			const how = await app.confirm({ title: 'Restore your messages', confirm: 'Use Passkey', other: 'Use Another Device',
				message: (said ? said + ' ' : '') + 'Use your passkey to restore your encrypted messages on this computer.' });
			if (how === 'other') return pairThisComputer({ backup, convo });
			return how && !destroyed ? restoreWithKey('passkey', convo) : undefined;
		}
		if (way === 'pin') return restoreWithPin(backup, convo);
		return pairThisComputer({ convo, said });
	}

	async function restoreWithPin(state, convo) {
		let left = state.attempts_left;
		for (;;) {
			const pin = await app.confirm({ title: 'Restore your messages', confirm: 'Restore', other: 'Use Another Device',
				message: 'Enter your Backup PIN.' + (Number.isInteger(left) && left < RECOVERY_TRIES ? ' ' + triesText(left, state) : ''),
				input: PIN_INPUT });
			if (pin === 'other') return pairThisComputer({ backup: state, convo });
			if (pin === null || destroyed) return;
			historyBusy = true;
			const s = sheet('Restoring…', 'Checking your PIN…');
			const opened = await act('openRecovery', { pin: digits(pin) });
			s.close();
			historyBusy = false;
			if (opened.ok) break;
			const code = opened.error && opened.error.code;
			if (code === 'locked' && opened.error.kept) {
				const fresh = await act('recoveryState', {});
				if (destroyed) return;
				const backup = fresh.ok && fresh.data && fresh.data.set ? Object.assign({}, fresh.data, { pin: false }) : null;
				return restoreFrom(backup, convo, 'Too many wrong PINs, so your PIN no longer opens the backup.');
			}
			if (code === 'locked') {
				if (await app.confirm({ title: 'Backup deleted', confirm: 'Use Another Device',
					message: 'That was the last try, so the backup is gone. You can still restore your messages from another device of yours.' })) return pairThisComputer({ convo });
				return;
			}
			if (code === 'wrong_pin') { left = opened.error.attemptsLeft; app.toast("That's not your Backup PIN.", 'error'); continue; }
			app.toast(errorText(opened, "Couldn't restore your messages."), 'error');
			return;
		}
		historyBusy = true;
		try {
			const done = await runHistory('Restoring…', 'Unlocked');
			if (done) await afterReceived(done);
		} finally {
			historyBusy = false;
		}
	}

	// opts: { backup, convo, said }. Once the other device starts sending, newest first, Start
	// Reading lets the player in while the rest arrives (watchReceiving()).
	async function pairThisComputer(opts = {}) {
		const asked = await act('pairRequest', {});
		if (destroyed) return;
		if (!asked.ok || !asked.data) { app.toast(errorText(asked, "Couldn't ask for your messages."), 'error'); return; }
		const until = Date.now() + (asked.data.seconds || 900) * 1000;
		let qr = null;
		try { qr = qrCanvas(asked.data.link || PAIR_LINK + digits(asked.data.code), 180); } catch (err) { /* the code is enough */ }
		const convo = opts.convo && opts.convo.canMessage && (opts.convo.messages || []).some((m) => m.sealed && !m.deleted) ? opts.convo : null;
		const friend = convo && convo.with && convo.with.username;
		let stopped = false, useBackup = false, askFriend = false, s = null, wake = null;
		const stop = () => { stopped = true; if (s) s.close(); if (wake) wake(); };
		const link = (text, run) => {
			const b = h('button', { type: 'button', class: 'link' }, text);
			b.addEventListener('click', () => { run(); stop(); });
			return b;
		};
		const links = backupOpens(opts.backup) || friend ? h('div', { class: 'dm-pair-links' },
			backupOpens(opts.backup) ? link('Use Message Backup Instead', () => { useBackup = true; }) : null,
			friend ? link('No other device? Ask ' + friend + ' for their copy', () => { askFriend = true; }) : null) : null;
		const readButton = button('Start Reading', stop, { kind: 'small primary' });
		readButton.hidden = true;
		s = sheet('Restore your messages', "If it doesn't ask, open Message Settings there, then Encrypted Messages, Advanced, and Approve a Device.", {
			cancel: 'Cancel', code: asked.data.code, qr, foot: h('div', null, h('div', { class: 'dm-enc-actions' }, readButton), links),
			intro: h('div', null,
				opts.said ? h('p', { class: 'dm-pair-said', role: 'alert' }, opts.said) : null,
				h('p', null, 'Scan this with your phone, or open Messages on a device that can read your messages. It will ask you to approve this computer.'))
		});
		s.onCancel(() => { stopped = true; if (wake) wake(); });
		let state = 'waiting', result = null;
		while (!stopped && !destroyed && Date.now() < until) {
			await new Promise((r) => { wake = r; setTimeout(r, 3000); });
			wake = null;
			if (stopped || destroyed) break;
			const now = await act('pairState', {});
			if (stopped || destroyed) break;
			if (!now.ok || !now.data) continue;
			if (now.data.state === 'sending') {
				state = 'sending';
				readButton.hidden = false;
				if (links) links.hidden = true;
				s.set(progressText('Received', now.data.progress || {}) + ' You can start reading now, and the rest keep arriving.');
				continue;
			}
			if (now.data.state !== 'waiting') { state = now.data.state; result = now.data.result || null; break; }
		}
		s.close();
		if (destroyed) return;
		if (state === 'sending') {
			await act('historyReceived', {});
			loadInbox();
			if (current) open(current.raw, current.with);
			watchReceiving();
			return;
		}
		act('pairCancel', {});
		if (state === 'done') {
			await afterReceived(null, result);
			return;
		}
		if (useBackup) return restoreFrom(opts.backup, opts.convo);
		if (askFriend) return askForCopy(convo);
		if (!stopped) app.toast('That code expired. Try again.', 'error');
	}

	// The other device is still sending: conversations are fetched again as more can be read, until it's done.
	function watchReceiving() {
		let seen = -1, reopened = Date.now();
		const check = async () => {
			if (destroyed) return;
			const now = await act('pairState', {});
			if (destroyed) return;
			if (!now.ok || !now.data) { setTimeout(check, 10000); return; }
			const done = now.data.progress ? now.data.progress.done : 0;
			const finished = now.data.state !== 'sending';
			// At most every 30 seconds, so reading isn't interrupted.
			if ((seen >= 0 && done !== seen && Date.now() - reopened > 30000) || finished) {
				reopened = Date.now();
				await act('historyReceived', {});
				loadInbox();
				if (current && current.messages && current.messages.some((m) => m.sealed && !m.deleted)) open(current.raw, current.with);
			}
			seen = done;
			if (!finished) { setTimeout(check, 5000); return; }
			act('pairCancel', {});
			const said = now.data.state === 'done' && now.data.result ? grantResult('received', { granted: now.data.result.sent, unopenable: now.data.result.unopenable }) : null;
			if (now.data.state === 'done') app.toast(said && said.warn ? said.text : 'All your messages are restored.', said && said.warn ? 'error' : 'success');
			else app.toast('Your other device stopped sending messages. Restore again to get the rest.', 'error');
		};
		setTimeout(check, 5000);
	}

	const scanPairCode = () => scanCode(pairCodeFrom, 'Point your camera at the QR code your new device shows.', 'type it instead', 'Type the code instead.');

	// read: the code in what a QR code says, or null. orElse, instead: what to do without a camera.
	async function scanCode(read, message, orElse, instead) {
		let stream;
		try {
			stream = await navigator.mediaDevices.getUserMedia({ video: true, audio: false });
		} catch (err) {
			app.toast(err && err.name === 'NotAllowedError' ? 'Allow Empanadas.io to use the camera to scan the code, or ' + orElse + '.' : "Couldn't use the camera. " + instead, 'error');
			return null;
		}
		const video = h('video', { class: 'dm-scan-video', autoplay: true, playsinline: true, 'aria-label': 'Camera' });
		video.muted = true;
		video.srcObject = stream;
		return new Promise((resolve) => {
			let scanner = null, done = false;
			const s = sheet('Scan the QR code', message, { cancel: 'Cancel', body: video });
			const finish = (text) => {
				if (done) return;
				done = true;
				if (scanner) scanner.stop();
				for (const track of stream.getTracks()) track.stop();
				s.close();
				resolve(text ? read(text) : null);
			};
			s.onCancel(() => finish(null));
			video.play().catch(() => {});
			startScan(video, (text) => !!read(text), finish).then((started) => {
				scanner = started;
				if (done) started.stop();
			}, () => { finish(null); app.toast("Couldn't scan here. " + instead, 'error'); });
		});
	}

	// Seals everything this computer can read for the device pairFind matched.
	async function approveFound(label) {
		historyBusy = true;
		try {
			const done = await runHistory('Approving…', 'Sent');
			if (done) {
				const said = grantResult('sent', done, label);
				if (said.warn) await app.confirm({ title: said.title, cancel: 'Close', confirm: 'OK', message: said.text });
				else app.toast(said.text, 'success');
			}
		} finally {
			historyBusy = false;
		}
		if (!destroyed) await offerBackup(true);
	}

	async function sendHistory() {
		if (historyBusy) return;
		const scan = await canScan();
		if (destroyed) return;
		let code = await app.confirm({ title: 'Approve a device', confirm: 'Next',
			message: 'On the new device, choose Restore Messages. ' + (scan ? 'Scan the QR code it shows, or type its code.' : 'Type the code it shows.'),
			input: { placeholder: 'XXXXX-XXXXX' }, other: scan ? 'Scan QR Code' : null });
		if (code === 'other') code = await scanPairCode();
		if (code === null || destroyed) return;
		const found = await act('pairFind', { code });
		if (destroyed) return;
		if (!found.ok || !found.data) { app.toast(errorText(found, "Couldn't find that device."), 'error'); return; }
		const label = found.data.label || 'this device';
		if (!(await app.confirm({ title: 'Approve ' + label + '?', confirm: 'Approve',
			message: "It will be able to read every encrypted message this computer can. Only do this for a device that's yours." }))) {
			act('cancelHistory', {});
			return;
		}
		return approveFound(label);
	}

	// A device of the player's asking for their messages (the inbox's pairing_waiting) is offered here. The code is still typed, so the site can't slip in a key of its own; Not Me forgets that device.
	const approvalsLater = new Set();
	const dialogUp = () => !!document.getElementById('modal-root').firstChild;
	let checkingApprovals = false;
	async function checkApprovals(waiting) {
		if (!waiting || checkingApprovals || historyBusy || destroyed || dialogUp()) return;
		checkingApprovals = true;
		try {
			const asks = await act('pairAsks', {});
			// An app from before pairAsks: one prompt a launch, without the device's name.
			const list = asks.ok && asks.data && Array.isArray(asks.data.asks) ? asks.data.asks : unknownAction(asks) ? [{ device: '', label: '' }] : [];
			const ask = list.find((a) => !approvalsLater.has(a.device));
			if (!ask || destroyed || historyBusy || dialogUp()) return;
			const name = ask.label || 'A new device';
			const scan = await canScan();
			let code = await app.confirm({ title: 'New device wants your messages', confirm: 'Approve', cancel: 'Later', other: ask.device ? 'Not Me' : null, otherDanger: true,
				message: '“' + name + '” is asking to read your encrypted messages. Enter the code it shows to approve.' + (scan ? ' Or leave it empty and press Approve to scan its QR code.' : ''),
				input: { placeholder: 'XXXXX-XXXXX' } });
			if (code === 'other') {
				if (!(await app.confirm({ title: 'Remove ' + (ask.label || 'this device') + '?', confirm: 'Remove It', danger: true,
					message: "It's signed out and won't get your messages. If you didn't try to add a device, change your password: someone may have it." }))) {
					approvalsLater.add(ask.device);
					return;
				}
				const gone = await act('forgetDevice', { device: ask.device });
				app.toast(gone.ok ? "Removed. If that wasn't you, change your password." : errorText(gone, "Couldn't remove it."), gone.ok ? 'success' : 'error');
				return;
			}
			if (code === null) { approvalsLater.add(ask.device); return; }
			if (!digits(code) && scan) code = await scanPairCode();
			if (!code || destroyed) { approvalsLater.add(ask.device); return; }
			const found = await act('pairFind', { code });
			if (!found.ok || !found.data) { app.toast(errorText(found, "Couldn't find that device."), 'error'); return; }
			await approveFound(found.data.label || name);
		} finally {
			checkingApprovals = false;
		}
	}

	// Asked once an encrypted conversation is open, if there's no backup yet, and right after approving another device (linked). Not Now is kept on this computer: asked again after BACKUP_ASK_AGAIN days, BACKUP_ASK_TIMES in all.
	let backupState = null, backupAsked = false;
	const BACKUP_ASKED = 'dm-backup-asked';
	const BACKUP_ASK_AGAIN = 14, BACKUP_ASK_TIMES = 3;
	function backupDeclines() {
		let raw = null;
		try { raw = localStorage.getItem(BACKUP_ASKED); } catch (err) { /* none */ }
		if (!raw) return { times: 0, at: 0 };
		try { const v = JSON.parse(raw); return { times: Number(v.times) || 0, at: Number(v.at) || 0 }; } catch (err) { return { times: BACKUP_ASK_TIMES, at: 0 }; }
	}
	async function offerBackup(linked) {
		linked = linked === true;
		if (historyBusy || destroyed || dialogUp()) return;
		if (!linked && (backupAsked || !current || !current.e2ee.on)) return;
		const declined = backupDeclines();
		if (declined.times >= BACKUP_ASK_TIMES) return;
		if (!linked && declined.times && Date.now() - declined.at < BACKUP_ASK_AGAIN * 86400000) { backupAsked = true; return; }
		backupAsked = true;
		if (!backupState || linked) {
			const state = await act('recoveryState', {});
			backupState = state.ok ? state.data : null;
		}
		if (!backupState || !backupState.available || backupState.set || destroyed || dialogUp()) return;
		const yes = await app.confirm({ title: linked ? 'Skip this step next time?' : 'Keep these messages if you get a new device?', confirm: 'Turn On', cancel: 'Not Now',
			message: linked ? 'Turn on Message Backup, and your next phone or computer can restore your encrypted messages on its own, without another device.'
				: 'Turn on Message Backup, and a new phone or computer can restore your encrypted messages.' });
		if (yes) return turnOnBackup();
		try { localStorage.setItem(BACKUP_ASKED, JSON.stringify({ times: declined.times + 1, at: Date.now() })); } catch (err) { /* asked again next launch */ }
	}

	async function startPicking() {
		const field = h('input', { class: 'field', type: 'search', placeholder: 'Search Friends and Players', 'aria-label': 'Search Friends and Players', spellcheck: 'false', autocomplete: 'off' });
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

	// Public-profile players who aren't friends, after the friends; they open the profile since only friends can be messaged.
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
		const result = await get('search', { q });
		if (picking !== p || seq !== p.seq) return;
		p.wrap.classList.remove('busy');
		const ids = new Set((p.friends || []).map((f) => key(f.id)));
		p.failed = !result.ok;
		p.others = (result.ok && Array.isArray(result.data.results) ? result.data.results : [])
			.filter((r) => !r.private && r.relation !== 'self' && r.relation !== 'friends' && !ids.has(key(r.id)));
		p.searched = q.toLowerCase();
		drawFriends();
	}

	function newGroupRow() {
		const row = h('button', { type: 'button', class: 'dm-conv dm-new-group', 'data-fk': 'new-group' },
			h('span', { class: 'dm-group-av md one' }, icon('usersFill')),
			h('div', { class: 'main' }, h('div', { class: 'name' }, 'New Group'), h('div', { class: 'preview' }, 'Message several friends at once')));
		row.addEventListener('click', () => { const friends = picking && picking.friends; stopPicking(); newGroup(friends); });
		return row;
	}

	function friendRow(f, q) {
		const row = h('button', { type: 'button', class: 'dm-conv' },
			avatar(f.pfp, 'md', f.state ? presenceOf(f.state) : null),
			h('div', { class: 'main' }, h('div', { class: 'name' }, highlight(f.username, q)), f.label ? h('div', { class: 'preview' }, f.label) : null));
		row.addEventListener('click', () => { stopPicking(); open(f.id, f); });
		return row;
	}

	function otherRow(p, q) {
		const note = p.relation === 'outgoing' ? 'Friend Request Sent' : p.relation === 'incoming' ? 'Wants to be friends' : 'Not a Friend Yet · View Profile';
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
		const top = !q && groupLimits.here && shown.length > 1 ? [newGroupRow()] : [];
		replace(picking.results, shown.length ? rows(top.concat(shown.map((f) => friendRow(f, q))))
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

	function placeholder() {
		replace(main, bubbles(), h('div', { class: 'empty-state dm-empty' },
			h('div', { class: 'dm-empty-icon' }, icon('messageFill')),
			h('h2', null, 'Your Messages'),
			h('p', null, 'Pick a conversation, or start one with a friend.'),
			h('div', { class: 'actions' }, button('New Message', () => startPicking(), { kind: 'primary', icon: 'pencil' }))));
	}

	async function open(id, preview) {
		stopThreadPoll();
		stopTyping(current);
		if (current) current.photos.close();
		const convo = {
			id: key(id), raw: String(id), with: preview || null, messages: [], queue: outbox.of(key(id)), hasMore: false, hasNewer: false, seenUpTo: 0,
			canMessage: false, reason: null, blocked: false, loaded: false, error: null, since: 0, editing: null,
			e2ee: { on: false, by: null }, drawn: new Map(), seenShown: 0, landed: new Set(), newDevices: null,
			photoRules: null, replying: null, typing: false, typingSent: 0, seenAt: null, reacted: new Map(), reacting: new Map(),
			group: null, typers: [], seen: [], unfolded: new Set()
		};
		current = convo;
		popover = null;
		const head = h('header', { class: 'dm-head' });
		const scroller = h('div', { class: 'dm-scroll selectable', role: 'group', 'aria-label': 'Messages',
			'aria-description': 'Up and Down move between messages. Left and Right reach what can be done with one, and Enter opens its menu.' });
		scroller.addEventListener('keydown', moveInMessages);
		scroller.addEventListener('focusin', (e) => tabStop(scroller, e.target.closest('.dm-row[data-fk]')));
		const footer = h('div', { class: 'dm-foot' });
		const pillText = h('span', null, 'New Message');
		const pill = h('button', { type: 'button', class: 'dm-pill', hidden: true }, pillText, icon('back'));
		const hidePill = () => { pill.hidden = true; convo.pillCount = 0; };
		pill.addEventListener('click', () => { hidePill(); scroller.scrollTo({ top: scroller.scrollHeight, behavior: calm() ? 'auto' : 'smooth' }); });
		scroller.addEventListener('scroll', () => {
			const left = scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight;
			if (left < 60 && !pill.hidden) hidePill();
			if (left < 2) convo.gliding = false;
			closePopover();
		}, { passive: true });
		// On its way to the end, which a redraw doesn't stop but the player does.
		for (const kind of ['wheel', 'touchmove', 'pointerdown', 'keydown']) scroller.addEventListener(kind, () => { convo.gliding = false; }, { passive: true });
		const offline = h('div', { class: 'banner warn small dm-offline', role: 'status', hidden: true }, icon('offline'),
			h('span', null, "Couldn't reach Empanadas.io. Showing what's saved on this computer."));
		const photos = createPhotos({ scroller, them: (m) => writer(m, 'them', convo), onOpen: (m, src) => openPhoto(convo, m, src), onReport: reportMenu });
		Object.assign(convo, { head, scroller, footer, pill, pillText, offline, photos, footerMode: null, field: null });
		const thread = h('div', { class: 'dm-thread' + (groups.has(convo.id) ? ' group' : '') }, head, offline, scroller, h('div', { class: 'dm-dock' }, pill, footer));
		replace(main, thread);
		drawThread(true);
		if (!picking) drawInbox();
		await keptReady();
		if (destroyed || current !== convo) return;

		// Shown at once and offline; the site's newest page then replaces it.
		const kept = await window.native.data.cached('messages', { id: convo.raw });
		if (destroyed || current !== convo) return;
		if (kept && kept.ok && kept.data) {
			convo.loaded = true;
			convo.cached = true;
			convo.keptSince = Number(kept.data.since) || 0;
			apply(kept.data, false);
			outbox.gather(convo.queue);
			for (const m of convo.messages) convo.drawn.set(mkey(m), version(m));
			drawThread(true);
			startThreadPoll();
		}
		await fetchThread(convo, () => open(id, preview));
	}

	// A failure leaves what was kept up; the next poll asks again.
	async function fetchThread(convo, retry) {
		if (convo.fetching) return;
		convo.fetching = true;
		const result = await get('messages', { id: convo.raw });
		convo.fetching = false;
		if (destroyed || current !== convo) return;
		if (!result.ok) {
			if (convo.cached) {
				setOffline(convo, true);
				outbox.wait(convo.queue);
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
		// It was only marked unread, and opening it cleared that.
		if (Number.isInteger(result.data.unread)) {
			inboxChanged();
			const row = shownConversations().find((c) => key(c.with && c.with.id) === convo.id);
			if (row && row.marked_unread) row.unread = 0;
			if (inbox) inbox.unread = result.data.unread;
			app.setUnreadMessages(result.data.unread);
			if (!picking) drawInbox();
		}
		// Earlier ones read offline stay when the newest page meets them.
		const fresh = convo.messages;
		if (kept && kept.length && fresh.length && kept[0].id < fresh[0].id && fresh[0].id <= kept[kept.length - 1].id) {
			convo.messages = kept.filter((m) => m.id < fresh[0].id).concat(fresh);
			convo.hasMore = keptMore;
			// What changed in those since they were kept comes with the next poll.
			if (convo.keptSince) convo.since = Math.min(convo.since || convo.keptSince, convo.keptSince);
		}
		outbox.gather(convo.queue);
		// Marked until you leave.
		if (convo.unreadFrom === undefined) {
			const firstUnread = convo.messages.find((m) => !m.from_me && !m.read && !m.kind && !m.deleted && !m.blocked);
			convo.unreadFrom = firstUnread ? firstUnread.id : 0;
		}
		// Opening goes to the newest; a later catch-up (back online) keeps where the reader is.
		drawThread(!!retry);
		if (retry) revealUnread(convo);
		markRead();
		startThreadPoll();
		if (convo.e2ee.on && convo.plainLeft > 0) sealHistory(convo);
		if (convo.e2ee.on) setTimeout(offerBackup, 1500);
		outbox.start(convo.queue, convo.raw, convo.with && convo.with.username);
		outbox.resumeWaiting(Date.now());
		if (retry && convo.field) convo.field.focus();
	}

	function revealUnread(convo) {
		const box = convo.scroller;
		// At the end already, even when what came since the kept copy set off a glide there.
		convo.gliding = false;
		box.scrollTop = box.scrollHeight;
		const line = box.querySelector('.dm-unread-line');
		if (!line) return;
		const top = line.getBoundingClientRect().top - box.getBoundingClientRect().top + box.scrollTop;
		if (top < box.scrollTop) box.scrollTop = Math.max(0, top - 12);
	}

	function apply(data, appendOnly) {
		noteOwner(data);
		current.with = data.with || current.with;
		current.group = data.group || null;
		if (data.group) noteGroup(data.with, data.group);
		if (current.scroller.parentNode) current.scroller.parentNode.classList.toggle('group', !!data.group);
		current.typers = Array.isArray(data.typing_who) ? data.typing_who.map(key) : [];
		current.seen = Array.isArray(data.seen) ? data.seen : [];
		current.canMessage = !!data.can_message;
		current.reason = data.reason || null;
		current.blocked = !!data.blocked;
		current.seenUpTo = Number(data.seen_up_to) || 0;
		current.seenAt = Number(data.seen_at) || null;
		current.typing = !!data.typing;
		if (Array.isArray(data.reactions) && data.reactions.length) reactions = data.reactions;
		if (data.e2ee) current.e2ee = data.e2ee;
		if ('photos' in data) current.photoRules = data.photos && data.photos.here ? data.photos : null;
		if ('muted' in data) current.muted = data.muted || null;
		if ('restore' in data) current.restore = data.restore || null;
		if (typeof data.plain_left === 'number') current.plainLeft = data.plain_left;
		if (data.new_devices) {
			if (!current.newDevices) say('A device that can read this conversation changed. Check the note at the top.');
			current.newDevices = data.new_devices;
		}
		if (data.known_devices && Array.isArray(data.known_devices.mine) && Array.isArray(data.known_devices.theirs)) current.known = data.known_devices;
		// null: they aren't verified. Left out by an app from before that.
		if ('verified' in data) current.verified = data.verified;
		if ('was_encrypted' in data) current.wasEncrypted = !!data.was_encrypted;
		if (typeof data.now === 'number') {
			current.since = data.now;
			skew = data.now - Date.now() / 1000;
		}
		const incoming = Array.isArray(data.messages) ? data.messages : [];
		outbox.arrived(current.queue, incoming);
		for (const m of Array.isArray(data.changed) ? data.changed : []) replaceMessage(m);
		if (appendOnly) {
			const have = new Set(current.messages.map((m) => m.id));
			for (const m of incoming) if (!have.has(m.id)) current.messages.push(m);
			// A poll and a send can cross.
			current.messages.sort((a, b) => a.id - b.id);
		} else {
			current.messages = incoming;
			current.hasMore = !!data.has_more;
		}
		// How far the site's answers reach, which a poll asks from. Not the newest held: a message just sent can be newer than one of theirs that hasn't come yet.
		current.reached = incoming.reduce((most, m) => Math.max(most, m.id || 0), appendOnly ? current.reached || 0 : 0);
		// Newer ones the site has that aren't here: below a jump back, or a poll past its most.
		if (!appendOnly || data.has_newer !== undefined) current.hasNewer = !!data.has_newer;
		closeDeleted();
	}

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

	// Who wrote a message of a conversation.
	function writer(m, fallback = 'They', convo = current) {
		return groups.has(convo.id) ? nameIn(convo.id, m.sender) : (convo.with && convo.with.username) || fallback;
	}

	function typingText() {
		const names = current.group ? current.typers.map((id) => nameIn(current.id, id)) : [];
		return (names.length ? nameList(names) + (names.length === 1 ? ' is ' : ' are ') : '') + 'typing\u2026';
	}

	function drawHead() {
		if (groups.has(current.id)) return drawGroupHead();
		const p = current.with || {};
		const verified = !!(current.verified && current.verified.ok);
		const secure = verified ? 'End-to-end encrypted and verified' : 'End-to-end encrypted';
		const openProfile = () => app.navigate({ screen: 'profile', id: p.id || current.raw });
		const who = h('button', { type: 'button', class: 'dm-who', title: 'View profile' },
			p.pfp ? avatar(p.pfp, null, p.state ? presenceOf(p.state) : null) : null,
			h('div', { class: 'main' },
				h('div', { class: 'name' }, p.username || '…', mutedIcon(current.muted),
					current.loaded && current.e2ee.on ? h('span', { class: 'dm-head-lock', role: 'img', title: secure, 'aria-label': secure }, icon(verified ? 'shield' : 'lock')) : null),
				current.typing ? h('div', { class: 'sub' }, 'typing\u2026') : p.label ? h('div', { class: 'sub' }, p.label) : null));
		who.addEventListener('click', openProfile);
		// Neither can change encryption for the other once they can't message.
		const more = current.loaded ? iconButton('more', 'More', () => app.contextMenu([
			{ id: 'profile', label: 'View Profile' },
			{ type: 'separator' },
			...(current.muted ? [{ id: 'mute:0', label: 'Unmute' }]
				: MUTES.map(([label, length]) => ({ id: 'mute:' + length, label: 'Mute ' + label.charAt(0).toLowerCase() + label.slice(1) }))),
			{ type: 'separator' },
			...(current.canMessage ? [{ id: 'e2ee', label: current.e2ee.on ? 'Turn Off Encryption…' : 'Turn On Encryption…' }] : []),
			...(current.e2ee.on && current.verified !== undefined ? [{ id: 'verify', label: verified ? p.username + ' Is Verified…' : 'Verify ' + p.username + '…' }] : []),
			{ id: 'delete', label: 'Delete Conversation…' },
			{ id: 'block', label: current.blocked ? 'Unblock ' + p.username : 'Block ' + p.username + '…' }
		], (choice) => {
			if (choice === 'delete') deleteConversation(current.with || { id: current.raw, username: p.username });
			if (choice === 'profile') openProfile();
			if (choice === 'e2ee') setEncrypted(!current.e2ee.on);
			if (choice === 'verify') verifyFriend(current);
			if (choice === 'block') setBlocked(current.with, !current.blocked);
			if (String(choice).startsWith('mute:')) muteConversation(current.with || { id: current.raw }, String(choice).slice(5));
		})) : null;
		replace(current.head, who, h('div', { class: 'spacer' }), more);
	}

	function drawGroupHead() {
		const convo = current;
		const p = current.with || {};
		const g = current.group;
		const isIn = !!g && g.state === 'member';
		const sub = current.typing ? typingText() : isIn ? plural(g.count, 'person', 'people') : '';
		const who = h('button', { type: 'button', class: 'dm-who', title: 'Group info', 'data-fk': 'head-name' }, pictureOf({ id: current.id }),
			h('div', { class: 'main' },
				h('div', { class: 'name' }, p.username || '…', mutedIcon(current.muted),
					current.loaded ? h('span', { class: 'dm-head-lock', role: 'img', title: 'End-to-end encrypted', 'aria-label': 'End-to-end encrypted' }, icon('lock')) : null),
				sub ? h('div', { class: 'sub' }, sub) : null));
		who.addEventListener('click', () => groupInfo());
		const more = current.loaded ? iconButton('more', 'More', () => app.contextMenu([
			{ id: 'info', label: 'Group Info' },
			...(isIn && g.count < g.max ? [{ id: 'add', label: 'Add People…' }] : []),
			{ type: 'separator' },
			...(current.muted ? [{ id: 'mute:0', label: 'Unmute' }]
				: MUTES.map(([label, length]) => ({ id: 'mute:' + length, label: 'Mute ' + label.charAt(0).toLowerCase() + label.slice(1) }))),
			{ type: 'separator' },
			...(isIn ? [{ id: 'leave', label: 'Leave Group…' }] : []),
			{ id: 'delete', label: 'Delete Conversation…' }
		], (choice) => {
			if (current !== convo) return;
			if (choice === 'info') groupInfo();
			if (choice === 'add') addToGroup();
			if (choice === 'leave') leaveGroup(current.with);
			if (choice === 'delete') deleteConversation(current.with);
			if (String(choice).startsWith('mute:')) muteConversation(current.with, String(choice).slice(5));
		})) : null;
		const fk = focusKeyIn(current.head);
		replace(current.head, who, h('div', { class: 'spacer' }), more);
		refocus(current.head, fk);
	}

	async function deviceDetails(n, name) {
		const parts = [];
		if (n.names && n.names.length) parts.push(name + (n.names.length === 1 ? ' has a new device' : ' have new devices') + " that can read new messages here. If that's unexpected, check with them before sending anything private.");
		else if (n.theirs) parts.push(name + (n.theirs === 1 ? ' has a new device' : ' has ' + n.theirs + ' new devices') + '. New messages are encrypted for ' + (n.theirs === 1 ? 'it' : 'them') + ' too.');
		if (n.theirsRecovery) parts.push(name + ' turned on Message Backup, so new messages are also encrypted for their backup.');
		if (!n.names && (n.theirs || n.theirsRecovery)) parts.push("If that's unexpected, check with " + name + ' before sending anything private.');
		if (n.mine) parts.push('Your account has ' + (n.mine === 1 ? 'a new device' : n.mine + ' new devices') + ' that can read new messages.');
		if (n.mineRecovery) parts.push('Message Backup was turned on for your account, so new messages are also encrypted for that backup.');
		if (n.mine || n.mineRecovery) parts.push("If you didn't do this, change your password and check your devices under Encrypted Messages.");
		await app.confirm({ title: n.theirs || n.mine ? 'New device' : 'Backup turned on', cancel: null, confirm: 'Got It',
			message: parts.join(' ') });
		if (current && current.newDevices === n) { current.newDevices = null; drawMessages(false); }
	}

	// What both players compare, so neither takes the site's word for whose devices read their messages (lib/api.js friendCode()).
	async function verifyFriend(convo) {
		const name = (convo.with && convo.with.username) || 'them';
		const found = await act('friendCode', { id: convo.raw });
		if (destroyed || current !== convo) return;
		if (!found.ok) { app.toast(found.error.code === 'no_keys' ? reasonText('no_keys', name) : found.error.message, 'error'); return; }
		const verified = !!(convo.verified && convo.verified.ok);
		let qr = null;
		try { qr = qrCanvas(found.data.link, 180); } catch (err) { /* the code is enough */ }
		const scan = !verified && await canScan();
		if (destroyed || current !== convo) return;
		const [first, second] = found.data.lines;
		const choice = await app.confirm({
			title: verified ? name + ' is verified' : 'Verify ' + name,
			message: verified ? "You'll be asked before a message goes to a new device of " + name + "'s or yours."
				: 'Open this same screen on ' + name + "'s device. If the codes match, nobody else can read your messages, not even Empanadas.io. Compare them in person or on a call, not in a message.",
			body: h('div', { class: 'dm-verify' }, qr ? h('div', { class: 'dm-pair-qr' }, qr) : null, h('p', { class: 'dm-pair-code selectable' }, first, h('br'), second)),
			confirm: verified ? 'Done' : 'The Codes Match', cancel: verified ? null : 'Cancel',
			other: verified ? 'Remove Verification' : scan ? 'Scan Their Code' : null, otherDanger: verified
		});
		if (!choice || destroyed || (verified && choice !== 'other')) return;
		let code = found.data.code;
		if (!verified && choice === 'other') {
			code = await scanCode(verifyCodeFrom, 'Point your camera at the QR code on ' + name + "'s screen.", 'compare it yourself', 'Compare the codes yourself.');
			if (!code || destroyed) return;
		}
		const result = await act(verified ? 'unverifyFriend' : 'verifyFriend', { id: convo.raw, code });
		if (destroyed) return;
		if (!result.ok && result.error.code === 'codes_differ') {
			await app.confirm({ title: "The codes don't match", confirm: 'OK', cancel: null,
				message: 'Make sure ' + name + " has this same screen open for you, then try again. If they still don't match, don't send anything private here." });
			return;
		}
		if (!result.ok) { app.toast(result.error.message, 'error'); return; }
		convo.verified = result.data.verified;
		if (!verified) app.toast('You verified ' + name + '.', 'success');
		if (current === convo) drawThread(false);
		if (!verified) outbox.release(convo.queue, 'devices_changed');
	}

	// Sent to new devices all the same: a friend with one is no longer verified; this player's own are taken as theirs.
	async function takeDevices(convo) {
		const result = await act('takeDevices', { id: convo.raw });
		if (destroyed) return false;
		if (!result.ok) { app.toast(result.error.message, 'error'); return false; }
		convo.verified = result.data.verified;
		if (current === convo) drawThread(false);
		return true;
	}

	// reason: one of CONSENT. Not over another dialog.
	async function agreed(convo, reason) {
		if (destroyed || dialogUp()) return false;
		const name = (convo.with && convo.with.username) || 'them';
		if (reason === 'encryption_off') {
			return app.confirm({ title: 'Send without encryption?', confirm: 'Send as Plain Text', danger: true,
				message: 'End-to-end encryption was turned off in your conversation with ' + name + '. This message would be sent as plain text that Empanadas.io can read. If you didn\'t expect that, check with ' + name + ' first.' });
		}
		const choice = await app.confirm({ title: 'Send to a new device?', confirm: 'Verify Again', other: 'Send Anyway', otherDanger: true,
			message: 'Since you verified ' + name + ', a device or backup that can read these messages was added. If neither of you added it, someone else did. Check with ' + name + ' another way first.' });
		if (choice === true) verifyFriend(convo);
		return choice === 'other' && takeDevices(convo);
	}

	function drawMessages(toEnd) {
		const box = current.scroller;
		const fk = focusKeyIn(box);
		const nearEnd = current.gliding || box.scrollHeight - box.scrollTop - box.clientHeight < 80;
		const kept = box.scrollTop;
		const rows = [];
		if (current.hasMore) rows.push(h('div', { class: 'dm-older' }, withKey(button('Load Earlier Messages', loadOlder, { kind: 'small' }), 'older')));
		let previous = null;
		const queue = current.queue;
		const all = current.loaded ? current.messages.concat(queue.list) : [];
		const waiting = outbox.waiting(queue);
		const check = current.e2ee.on && !current.group ? current.verified : null;
		if (current.loaded) {
			const name = (current.with && current.with.username) || 'they';
			if (current.group) {
				const without = (current.group.members || []).filter((p) => !p.has_keys && !p.me).map((p) => p.username);
				rows.push(h('div', { class: 'dm-lock' }, icon('lock'), h('span', null, 'Encrypted. Only people in this group can read new messages.'
					+ (without.length ? ' ' + nameList(without) + " can't yet: they need to open Messages on the website or an updated app." : ''))));
			} else if (current.e2ee.on) rows.push(h('div', { class: 'dm-lock' }, icon('lock'), 'Encrypted. Only you and ' + name + ' can read new messages.'
				+ (current.plainLeft > 0 ? ' Encrypting earlier messages (' + current.plainLeft.toLocaleString() + ' left)\u2026' : '')));
			const convo = current;
			const ask = convo.restore && convo.restore.theirs;
			const asked = convo.restore && convo.restore.mine;
			const link = (text, fk, fn) => {
				const b = h('button', { type: 'button', class: 'link', 'data-fk': fk }, text);
				b.addEventListener('click', fn);
				return b;
			};
			if (check && !check.ok) {
				rows.push(h('div', { class: 'dm-devices' }, icon('shield'),
					(check.theirs ? name + ' has a new device or backup since you verified them.' : 'You have a new device or backup since you verified ' + name + '.') + ' ',
					link('Verify Again', 'verify-again', () => verifyFriend(convo)),
					check.theirs ? null : [' ', link('I Added It', 'verify-mine', async () => { if (await takeDevices(convo)) outbox.release(queue, 'devices_changed'); })]));
			}
			// One notice at a time: an ask for this player's copy, their own ask, messages to restore, then devices that changed (a new device is said, not taken without a word).
			if (ask && !copyLater.has(convo.id + ':' + ask.device)) {
				rows.push(h('div', { class: 'dm-devices' }, icon('lock'),
					name + (ask.started ? ' is still waiting for the rest of your copy of these messages. ' : ' is on a new device and asked for your copy of these messages. '),
					link('Review', 'copy-review', () => sendCopy(convo, ask)), ' ',
					link('Later', 'copy-later', () => { copyLater.add(convo.id + ':' + ask.device); drawMessages(false); })));
			} else if (asked && asked.state !== 'done' && !(asked.state === 'declined' && copyLater.has(convo.id + ':declined:' + (asked.code || asked.device)))) {
				const p = asked.progress || {};
				rows.push(h('div', { class: 'dm-devices' }, icon('lock'),
					asked.state === 'sending' ? progressText(name + ' is sending their copy: received', { walked: p.done || 0, total: p.total || 0 }) + ' '
						: asked.state === 'declined' ? name + " didn't send their copy. "
						: ['Asked ' + name + ' for their copy. ' + (asked.code ? 'Read them this code by call or in person, so they know it is this computer: ' : ''),
							asked.code ? h('strong', { style: { fontFamily: 'ui-monospace, Menlo, Consolas, monospace', letterSpacing: '.06em' } }, asked.code) : null, ' '],
					asked.state === 'sending' ? null : link(asked.state === 'declined' ? 'OK' : 'Cancel', 'copy-cancel', () => {
						if (asked.state !== 'declined') return cancelAsk(convo);
						copyLater.add(convo.id + ':declined:' + (asked.code || asked.device));
						drawMessages(false);
					})));
			} else if (!historyHintSeen && all.some((m) => m.sealed && !m.deleted)) {
				const restore = h('button', { type: 'button', class: 'link', 'data-fk': 'history-get' }, 'Restore');
				restore.addEventListener('click', () => restoreMessages(convo));
				const later = h('button', { type: 'button', class: 'link', 'data-fk': 'history-later' }, 'Not Now');
				later.addEventListener('click', () => { historyHintSeen = true; drawMessages(false); });
				rows.push(h('div', { class: 'dm-devices' }, icon('lock'), "Some messages here can't be read on this computer yet. ", restore, ' ', later));
			} else if (current.e2ee.on && current.newDevices && (!check || check.ok)) {
				const n = current.newDevices;
				const details = h('button', { type: 'button', class: 'link', 'data-fk': 'devices-details' }, 'Details');
				const whose = n.names && n.names.length ? nameList(n.names) : name;
				details.addEventListener('click', () => deviceDetails(n, whose));
				const gotIt = h('button', { type: 'button', class: 'link', 'data-fk': 'devices-ok' }, 'Got It');
				gotIt.addEventListener('click', () => { current.newDevices = null; drawMessages(false); });
				const mine = n.mine || n.mineRecovery, theirs = n.theirs || n.theirsRecovery;
				const said = mine && theirs ? 'Your devices and ' + whose + "'s changed. "
					: mine ? (n.mineRecovery ? 'Your devices changed. ' : n.mine === 1 ? 'You have a new device. ' : 'You have new devices. ')
					: n.names ? whose + (n.names.length === 1 ? ' has a new device. ' : ' have new devices. ')
					: n.theirs && !n.theirsRecovery ? name + (n.theirs === 1 ? ' has a new device. ' : ' has new devices. ') : name + "'s devices changed. ";
				rows.push(h('div', { class: 'dm-devices' }, icon('lock'), said, details, ' ', gotIt));
			}
		}
		let nextExpiry = Infinity;
		const notes = notesOf(current.messages, current.e2ee.on || !!current.wasEncrypted);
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
		const folded = (m) => !!(m && m.blocked && !m.kind && !current.unfolded.has(m.id));
		const joins = (a, b) => !!(a && b && !a.kind && !b.kind && !!a.from_me === !!b.from_me && (a.from_me || key(a.sender) === key(b.sender))
			&& !folded(a) && !folded(b) && a.sent && b.sent && b.sent - a.sent < 120
			&& sameDay(a.sent, b.sent) && !a.edited && !a.deleted && !b.deleted && a.state !== 'failed' && !waiting.includes(a) && !b.reply_to
			&& !untraced(a) && covers(notes, a, b)
			&& !(a.reactions && (a.reactions.mine || a.reactions.theirs || (a.reactions.all || []).length)) && !(b.id && b.id === current.unreadFrom));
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
				const note = h('div', { class: 'dm-event', title: stamp(m.sent) }, icon(EVENT_ICONS[m.kind] || 'info'), h('span', null, eventText(m, current.with && current.with.username)));
				motion(m, i, note);
				rows.push(note);
				previous = m;
				continue;
			}
			// Those of someone blocked, one after another, are one line until asked for.
			if (folded(m)) {
				drawn.set(mkey(m), version(m));
				if (!folded(all[i - 1]) || key(all[i - 1].sender) !== key(m.sender)) {
					const run = [];
					for (let j = i; folded(all[j]) && key(all[j].sender) === key(m.sender); j++) run.push(all[j].id);
					const show = h('button', { type: 'button', class: 'link', 'data-fk': 'unfold-' + m.id }, 'Show');
					show.addEventListener('click', () => { for (const id of run) current.unfolded.add(id); drawMessages(false); });
					rows.push(h('div', { class: 'dm-event' }, icon('eye-off'), h('span', null, (run.length === 1 ? 'A message' : run.length + ' messages') + ' from ' + writer(m) + ', who you blocked. ', show)));
				}
				previous = m;
				continue;
			}
			if (canEdit(m)) nextExpiry = Math.min(nextExpiry, m.editable_until);
			const photo = !m.deleted && !m.sealed ? m.photo : null;
			const big = !m.deleted && !m.sealed && !photo && isEmojiOnly(m.text);
			const said = 'dm-said-' + mkey(m);
			const bubble = h('div', { id: said, class: 'dm-bubble' + (big ? ' emoji' : '') + (photo ? ' photo' + (photo.caption ? ' captioned' : '') : ''), title: stamp(m.sent),
				style: photo ? { width: photoWidth(photo) + 'px' } : null },
				m.deleted || m.sealed ? m.text : photo ? [current.photos.view(m), photo.caption ? h('div', { class: 'dm-caption' }, linked(photo.caption)) : null] : linked(m.text));
			const waits = waiting.indexOf(m);
			const classes = 'dm-row' + (m.from_me ? ' me' : '') + (m.state ? ' ' + m.state : '') + (waits >= 0 ? ' held' : '') + (m.deleted ? ' deleted' : '')
				+ (m.sealed ? ' sealed' : '') + (current.editing && current.editing.id === m.id ? ' editing' : '')
				+ (joins(all[i - 1], m) ? ' cont' : '') + (joins(m, all[i + 1]) ? ' cont-next' : '');
			const live = m.id && !m.deleted && current.canMessage;
			// Theirs can be reported even once deleted: the site kept it a while for that. A double-click selects a word as elsewhere.
			const reportable = !!(!m.from_me && m.id && m.deleted);
			const from = m.from_me ? 'You' : writer(m, 'Them');
			const theirs = current.group && !m.from_me;
			const row = h('div', { class: classes, 'data-id': m.id || null, role: 'group', tabindex: '-1', 'data-fk': 'row-' + mkey(m), 'aria-describedby': said,
				'aria-label': from + (m.sent ? ', ' + clockTime(m.sent) : '') + (m.state === 'failed' ? ', not sent' : waits >= 0 ? ', waiting to send' : m.edited && !m.deleted ? ', edited' : '') },
				theirs ? faceOf(m.sender, joins(m, all[i + 1])) : null,
				h('div', { class: 'dm-stack' }, theirs && !joins(all[i - 1], m) ? h('div', { class: 'dm-sender' }, from) : null, quoteOf(m), bubble, reactionsOf(m)),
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
				const who = writer(m, 'them');
				rows.push(h('div', { class: 'dm-untraced' + (m.from_me ? ' me' : '') }, icon('alert'),
					m.from_me ? "Can't be traced to one of your devices." : "Can't be traced to one of " + who + "'s devices. If that's unexpected, check with " + who + '.'));
			}
			if (!joins(m, all[i + 1])) {
				for (const kind of notes.get(m.id) || []) {
					rows.push(h('div', { class: 'dm-note' + (m.from_me ? ' me' : '') }, icon(NOTE_ICONS[kind]), noteText(kind, m, writer(m), stamp(m.stamp && m.stamp.time))));
				}
			}
			if (m.edited && !m.deleted) rows.push(h('div', { class: 'dm-edited' + (m.from_me ? ' me' : ''), title: stamp(m.edited) }, 'Edited'));
			if (m.state === 'failed' || waits >= 0) {
				const retryButton = h('button', { type: 'button', class: 'link', 'data-fk': 'retry-' + mkey(m) }, m.stale ? 'Send' : 'Try Again');
				retryButton.addEventListener('click', () => retry(m));
				const discardButton = h('button', { type: 'button', class: 'link', 'data-fk': 'discard-' + mkey(m) }, 'Delete');
				discardButton.addEventListener('click', () => discard(m));
				// Of those waiting, the first says why for them all.
				rows.push(h('div', { class: 'dm-status ' + (waits >= 0 ? 'waiting' : 'error') }, (waits < 0 ? m.error || 'Not sent.' : waits ? 'Waiting to send.' : queue.held) + ' ',
					waits > 0 ? null : [retryButton, ' · '], discardButton));
			}
			previous = m;
		}
		if (current.hasNewer) {
			const convo = current;
			rows.push(h('div', { class: 'dm-older' }, withKey(button('Show Latest Messages', () => showLatest(convo), { kind: 'small' }), 'newer')));
		}
		const newest = newestOwnCandidate(current.messages);
		const seers = newest && newest.from_me && current.group ? current.seen.filter((x) => x.up_to >= newest.id) : [];
		if (seers.length && !queue.list.length && !current.hasNewer) {
			const names = seers.map((x) => nameIn(current.id, x.id));
			rows.push(h('div', { class: 'dm-status dm-seen', title: seers.map((x, n) => names[n] + seenWhen(x.at)).join('\n') }, icon('check'),
				h('span', null, 'Seen by ' + (names.length > 1 && names.length === current.group.count - 1 ? 'everyone' : nameList(names)))));
		} else if (newest && newest.from_me && current.seenUpTo >= newest.id && !queue.list.length && !current.hasNewer) {
			const fresh = current.seenShown !== newest.id && !first;
			current.seenShown = newest.id;
			rows.push(h('div', { class: 'dm-status dm-seen' + (fresh ? ' fresh' : ''), title: current.seenAt ? stamp(current.seenAt) : null },
				icon('check'), h('span', { 'data-seen': current.seenAt || null }, 'Seen' + seenWhen(current.seenAt))));
		}
		if (current.typing && !current.hasNewer) {
			const who = (current.with && current.with.username) || 'They';
			rows.push(h('div', { class: 'dm-row dm-typing dm-enter', role: 'img', 'aria-label': current.group ? typingText() : who + ' is typing' },
				current.group ? faceOf(current.typers[0], false) : null,
				h('div', { class: 'dm-stack' }, h('div', { class: 'dm-bubble' }, h('span', { class: 'dm-dots', 'aria-hidden': 'true' }, h('i'), h('i'), h('i'))))));
		}
		if (!all.length && current.loaded) {
			rows.push(h('div', { class: 'dm-hello muted' }, !current.canMessage ? 'No messages yet.' : current.group ? 'Say hi!' : 'Say hi to ' + (current.with && current.with.username) + '!'));
		}
		replace(box, rows);
		for (const el of box.querySelectorAll('.dm-row :is(button, a)')) el.tabIndex = -1;
		tabStop(box, fk && rowsIn(box).find((r) => r.dataset.fk === fk || r.querySelector('[data-fk="' + CSS.escape(fk) + '"]')));
		refocus(box, fk);
		if (current.loaded) {
			current.drawn = drawn;
			current.primed = true;
		}
		// Filling in below a jump back: the reader stays put.
		const follow = !current.holdScroll && (toEnd || nearEnd || arrivedMine);
		current.holdScroll = false;
		if (follow && !first && (arrivedMine || arrivedTheirs || current.gliding) && !calm()) {
			box.scrollTop = kept;
			// On its way to the end, which a photo's height can put far off.
			current.gliding = box.scrollHeight - box.clientHeight - kept > 1;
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

	// The picture of who in a group wrote it, beside the last of several.
	function faceOf(sender, goesOn) {
		const g = groups.get(current.id);
		const p = !goesOn && g && g.people.get(key(sender));
		return h('span', { class: 'dm-face', 'aria-hidden': 'true' }, p ? avatar(p.pfp) : null);
	}

	// Sealed on a device that isn't one of the sender's (lib/api.js knownDevices()) could have been made by the site. No sealer (older main process): not judged.
	function untraced(m) {
		if (!current.known || !m.encrypted || m.sealed || m.deleted || m.kind || typeof m.sealer !== 'string') return false;
		// One of this player's own devices (or recovery key) gives a grant, or one of the other player's sending their copy.
		if (m.granter && !current.known.mine.includes(m.granter) && !current.known.theirs.includes(m.granter)) return true;
		// Sealed later (sent before encryption was on). A reseal (late) is its sender's own, as any message; one from before reseals were marked could be either player's.
		if (m.resealed && !m.late) return !m.sealer || !(current.known.mine.includes(m.sealer) || current.known.theirs.includes(m.sealer));
		const of = current.known.of;
		return !m.sealer || !(m.from_me ? current.known.mine : of ? of[key(m.sender)] || [] : current.known.theirs).includes(m.sealer);
	}

	const rowsIn = (box) => [...box.querySelectorAll('.dm-row[data-fk]')];

	// All the messages are one stop for Tab: this row, or the newest.
	function tabStop(box, row) {
		const rows = rowsIn(box);
		const stop = row || rows[rows.length - 1];
		for (const r of rows) r.tabIndex = r === stop ? 0 : -1;
	}

	function moveInMessages(e) {
		const row = e.target.closest('.dm-row[data-fk]');
		if (!row || e.defaultPrevented || e.altKey || e.ctrlKey || e.metaKey || e.shiftKey) return;
		const rows = rowsIn(current.scroller);
		const at = rows.indexOf(row);
		let to = null;
		if (e.key === 'ArrowUp') {
			to = rows[at - 1] || row;
			if (!at && current.hasMore && !current.climbing) {
				const convo = current;
				convo.climbing = true;
				olderPage(convo).finally(() => { convo.climbing = false; });
			}
		} else if (e.key === 'ArrowDown') {
			to = rows[at + 1] || (current.hasNewer ? current.scroller.querySelector('[data-fk="newer"]') : current.field) || row;
		} else if (e.key === 'Home') {
			to = rows[0];
		} else if (e.key === 'End') {
			to = rows[rows.length - 1];
		} else if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
			// In the order on screen, where yours have their buttons on the left. Round again at either end.
			const parts = [row, ...row.querySelectorAll('button, a')].filter((el) => el.checkVisibility());
			const step = (e.key === 'ArrowRight') === row.classList.contains('me') ? -1 : 1;
			to = parts[(parts.indexOf(e.target) + step + parts.length) % parts.length];
		} else if (e.key === 'Enter' && e.target === row) {
			e.preventDefault();
			row.dispatchEvent(new MouseEvent('contextmenu', { cancelable: true }));
		}
		if (!to) return;
		e.preventDefault();
		to.focus({ preventScroll: true });
		if (current.scroller.contains(to)) to.closest('.dm-row, .dm-older').scrollIntoView({ block: 'nearest' });
	}

	function quoteOf(m) {
		if (!m.reply_to || m.deleted) return null;
		const target = current.messages.find((x) => x.id === m.reply_to);
		const hidden = target && target.blocked && !current.unfolded.has(target.id);
		const quote = h('button', { type: 'button', class: 'dm-quote', title: 'Show the message this answers', 'data-fk': 'quote-' + m.id },
			h('b', null, icon('reply'), target ? (target.from_me ? 'You' : writer(target, 'Them')) : 'Reply'),
			h('span', null, hidden ? 'Message from someone you blocked' : target ? oneLine(target.text) : 'An earlier message'));
		quote.addEventListener('click', () => goTo(m.reply_to));
		return quote;
	}

	// When not loaded, its page first (around=), however far back.
	async function goTo(id) {
		const convo = current;
		if (!convo) return;
		const find = () => convo.scroller.querySelector('.dm-row[data-id="' + Number(id) + '"]');
		if (!find() && (convo.hasMore || convo.hasNewer) && !(await showAround(convo, id))) return;
		if (current !== convo || destroyed) return;
		const row = find();
		if (!row && convo.messages.some((m) => m.id === id && m.blocked && !convo.unfolded.has(id))) {
			convo.unfolded.add(id);
			drawMessages(false);
			return goTo(id);
		}
		if (!row) {
			app.toast("That message isn't here any more.", 'info');
			return;
		}
		convo.gliding = false;
		if (convo.scroller.contains(document.activeElement)) row.focus({ preventScroll: true });
		row.scrollIntoView({ block: 'center', behavior: calm() ? 'auto' : 'smooth' });
		row.classList.remove('flash');
		void row.offsetWidth;
		row.classList.add('flash');
	}

	// Yours takes it off; theirs adds the same.
	function reactionsOf(m) {
		if (!m.id) return null;
		const k = mkey(m);
		const r = m.reactions || {};
		if (Array.isArray(r.all) && !m.deleted) return groupReactions(m, r.all, k);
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

	function groupReactions(m, all, k) {
		const sig = JSON.stringify(all);
		const pop = current.primed && (current.reacted.get(k) || '[]') !== sig;
		current.reacted.set(k, sig);
		return !all.length ? null : h('div', { class: 'dm-reacts' }, all.map(({ emoji, who }) => {
			const mine = who.some((id) => key(id) === owner);
			const names = (mine ? ['You'] : []).concat(who.filter((id) => key(id) !== owner).map((id) => nameIn(current.id, id)));
			const said = nameList(names, 8) + ' reacted ' + emoji;
			const b = h('button', { type: 'button', class: 'dm-react' + (mine ? ' mine' : '') + (pop ? ' pop' : ''), 'data-fk': 'pill-' + m.id + '-' + emoji,
				title: said + (mine ? '. Click to take yours off.' : ''), 'aria-label': said }, emoji, who.length > 1 ? h('small', null, String(who.length)) : null);
			b.addEventListener('click', () => react(m, mine ? '' : emoji));
			return b;
		}));
	}

	// restore: give focus back to the React button it opened from.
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
		// Arrows go along it, Home and End to either end, Tab leaves it.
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

	const onPointer = (e) => {
		if (!popover || popover.contains(e.target)) return;
		// Its own button closes it itself.
		const at = e.target.closest('.dm-more');
		if (!at || at.getAttribute('data-fk') !== popover.dataset.anchor) closePopover();
	};
	const onKey = (e) => { if (e.key === 'Escape' && popover) { e.preventDefault(); e.stopPropagation(); closePopover(true); } };
	document.addEventListener('mousedown', onPointer);
	document.addEventListener('keydown', onKey, true);

	// The last of several quick ones is what shows; one that fails goes back to what the site has.
	async function react(m, emoji) {
		const convo = current;
		const shown = () => convo.messages.find((x) => x.id === m.id) || m;
		const held = convo.reacting.get(m.id) || { turn: 0, was: shown().reactions || { mine: null, theirs: null } };
		const turn = ++held.turn;
		convo.reacting.set(m.id, held);
		shown().reactions = withMine(shown().reactions, emoji);
		drawMessages(false);
		const result = await act('reactMessage', { id: convo.raw, message: m.id, emoji });
		const done = result.ok && result.data && result.data.message;
		if (done) held.was = done.reactions || { mine: null, theirs: null };
		if (turn !== held.turn) return;
		convo.reacting.delete(m.id);
		if (destroyed || current !== convo) return;
		if (done) {
			replaceMessage(done);
		} else {
			shown().reactions = held.was;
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
		const name = m ? writer(m, 'them') : '';
		const cancel = h('button', { type: 'button', class: 'link' }, 'Cancel');
		cancel.addEventListener('click', stopReplying);
		replace(current.replyBar, m ? [icon('reply'), h('span', { class: 'text' }, h('b', null, 'Replying to ' + (m.from_me ? 'yourself' : name) + ': '), oneLine(m.text)), cancel] : []);
		current.replyBar.hidden = !m;
	}

	// At most every few seconds, and that they stopped once the box is empty.
	function noteTyping(text) {
		const convo = current;
		if (!convo || !convo.canMessage) return;
		noteActivity();
		// Not shared (Message Settings): the site would drop it anyway.
		if (inbox && inbox.settings && inbox.settings.typing === false) return;
		if (text.trim()) {
			if (Date.now() - convo.typingSent < TYPING_EVERY) return;
			convo.typingSent = Date.now();
			act('typingMessage', { id: convo.raw, on: true });
		} else if (convo.typingSent) {
			convo.typingSent = 0;
			act('typingMessage', { id: convo.raw, on: false });
		}
	}

	// The other player's dots go now, not 6 seconds later.
	function stopTyping(convo) {
		if (!convo || !convo.typingSent) return;
		convo.typingSent = 0;
		Promise.resolve(act('typingMessage', { id: convo.raw, on: false })).catch(() => {});
	}

	async function setEncrypted(on) {
		const convo = current;
		const name = (convo.with && convo.with.username) || 'them';
		const ok = await app.confirm({
			title: on ? 'Turn on encryption?' : 'Turn off encryption?',
			message: on
				? 'Only you and ' + name + " will be able to read messages here, on your own devices. Earlier messages are encrypted too. It's on for both of you."
				: 'New messages between you and ' + name + ' will be sent without encryption, for both of you. Messages already encrypted stay that way.',
			confirm: on ? 'Turn On' : 'Turn Off',
			danger: !on
		});
		if (!ok) return;
		const result = await act('setEncrypted', { id: convo.raw, on });
		if (destroyed || current !== convo) return;
		if (!result.ok) {
			app.toast(result.error.code === 'no_keys' ? reasonText('no_keys', name)
				: result.error.code === 'rate_limited' ? 'Wait a little before changing encryption again.' : result.error.message, 'error');
			return;
		}
		if (result.data && result.data.e2ee) convo.e2ee = result.data.e2ee;
		convo.wasEncrypted = !!convo.e2ee.on;
		if (result.data && typeof result.data.plain_left === 'number') convo.plainLeft = result.data.plain_left;
		app.toast(on ? 'End-to-end encryption is on.' : 'End-to-end encryption is off.', 'success');
		drawThread(false);
		if (on && convo.plainLeft > 0) sealHistory(convo);
		if (on) setTimeout(offerBackup, 1500);
		poll();
	}

	// Once encrypted, earlier plain-text messages are sealed too, by whichever device opens it next (lib/api.js sealHistory), a batch at a time.
	async function sealHistory(convo) {
		if (convo.sealingHistory) return;
		convo.sealingHistory = true;
		let after = 0;
		try {
			for (let i = 0; i < 200 && !destroyed && current === convo && convo.e2ee.on; i++) {
				const result = await act('sealHistory', { id: convo.raw, after });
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
		const save = (plainOk) => act('editMessage', { id: convo.raw, message: m.id, text, encrypted: !!m.encrypted, nonce: m.nonce || '', plainOk });
		let result = await save(false);
		const asks = !result.ok && result.error ? result.error.code : null;
		if (CONSENT.includes(asks) && current === convo && await agreed(convo, asks)) result = await save(asks === 'encryption_off');
		if (destroyed || current !== convo) {
			if (!result.ok) app.toast("Your edit wasn't saved. " + ((result.error && result.error.message) || ''), 'error');
			if (!destroyed) loadInbox();
			return;
		}
		if (result.ok && result.data && result.data.message) {
			replaceMessage(result.data.message);
		} else {
			m.text = before;
			const error = result.error || {};
			app.toast(CONSENT.includes(error.code) ? reasonText(error.code, convo.with && convo.with.username) : error.message || 'Not edited.', 'error');
			// Back in the box, to edit again while it still can be, or send as a new one.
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
		const convo = current;
		const ok = await app.confirm({
			title: 'Delete this message?',
			message: current.group ? 'It will be deleted for everyone in the group.' : 'It will be deleted for you and ' + ((current.with && current.with.username) || 'them') + '.',
			confirm: 'Delete',
			danger: true
		});
		if (!ok) return;
		const result = await act('deleteMessage', { message: m.id, id: convo.raw });
		if (!result.ok) {
			app.toast(result.error.message, 'error');
			return;
		}
		if (destroyed) return;
		if (current !== convo) { loadInbox(); return; }
		replaceMessage(result.data.message);
		drawMessages(false);
		loadInbox();
	}

	function drawFooter() {
		const mode = !current.loaded ? 'loading' : current.canMessage ? 'compose' : 'notice:' + current.reason;
		if (mode === 'compose' && current.addPhoto) current.addPhoto.hidden = !current.photoRules;
		if (mode === current.footerMode) {
			// A group's name can change under it.
			if (mode === 'compose' && current.titled !== current.with.username) showAttached();
			return;
		}
		current.footerMode = mode;
		current.field = null;
		current.photoBar = null;
		if (mode === 'loading') {
			replace(current.footer);
			return;
		}
		if (!current.canMessage) {
			replace(current.footer, h('div', { class: 'dm-notice' }, current.group ? reasonText(current.reason, '', true) : reasonText(current.reason, current.with && current.with.username)));
			return;
		}
		const limit = Number(inbox && inbox.max_length) || 1000;
		const field = h('textarea', { class: 'field dm-field', rows: '1', placeholder: 'Message ' + current.with.username, 'aria-label': 'Message ' + current.with.username, spellcheck: 'true' });
		const count = h('span', { class: 'dm-count' });
		let told = 100;
		const send = iconButton('send', 'Send', () => sendNow(), { class: 'dm-send' });
		const editBar = h('div', { class: 'dm-editing', hidden: true });
		const replyBar = h('div', { class: 'dm-replying', hidden: true });
		const photoBar = h('div', { class: 'dm-attached', hidden: true });
		const picker = h('input', { type: 'file', accept: PICTURES, multiple: true, hidden: true });
		picker.addEventListener('change', () => { const files = Array.from(picker.files); picker.value = ''; attachPhotos(files); });
		const addPhoto = iconButton('image', 'Send Photos', () => { if (canAttach()) picker.click(); }, { class: 'dm-add-photo' });
		addPhoto.hidden = !current.photoRules;
		const sync = () => {
			const box = current.scroller;
			const atEnd = box.scrollHeight - box.scrollTop - box.clientHeight < 40;
			field.style.height = 'auto';
			field.style.height = Math.min(160, field.scrollHeight + 2) + 'px';
			if (atEnd) box.scrollTop = box.scrollHeight;
			const attached = attachedTo(current.id);
			// A caption goes after the camera its words start with.
			const left = limit - (attached.length ? 2 : 0) - typedLength(field.value);
			count.textContent = left < 100 ? String(left) : '';
			count.classList.toggle('over', left < 0);
			// Not at every key.
			const mark = left < 0 ? -1 : left <= 10 ? 10 : left <= 50 ? 50 : 100;
			if (mark < told) say(mark < 0 ? 'Too long to send.' : plural(left, 'character') + ' left.');
			told = mark;
			send.disabled = !(visible(tidy(field.value)) || (attached.length && !current.editing)) || left < 0 || attached.some((p) => p.busy);
		};
		field.addEventListener('input', sync);
		field.addEventListener('input', () => {
			if (current.editing) return;
			setDraft(current.id, field.value);
			noteTyping(field.value);
		});
		field.addEventListener('paste', (e) => {
			const files = picturesIn(e.clipboardData && e.clipboardData.files);
			// Words copied from a document often come with a picture of them: the words are meant.
			if (!files.length || !current.photoRules || current.editing || e.clipboardData.getData('text/plain')) return;
			e.preventDefault();
			if (canAttach()) attachPhotos(files);
		});
		field.value = draftFor(current.id);
		// Return sends, Shift+Return is a new line; not while an input method is composing.
		field.addEventListener('keydown', (e) => {
			if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); sendNow(); }
			if (e.key === 'Escape' && current.editing) { e.preventDefault(); e.stopPropagation(); stopEditing(); }
			else if (e.key === 'Escape' && current.replying) { e.preventDefault(); e.stopPropagation(); stopReplying(); }
			else if (e.key === 'Escape' && attachedTo(current.id).length) {
				e.preventDefault();
				e.stopPropagation();
				for (const p of attachedTo(current.id)) detach(current.id, p);
				showAttached();
			}
			if (e.key === 'ArrowUp' && !field.value && !current.editing) {
				const last = [...current.messages].reverse().find((m) => m.from_me && !m.deleted && !m.kind);
				if (canEdit(last)) { e.preventDefault(); startEditing(last); }
			}
		});
		field.addEventListener('focus', () => { field.parentNode.classList.add('focused'); tabStop(current.scroller, null); });
		field.addEventListener('blur', () => field.parentNode.classList.remove('focused'));
		current.field = field;
		current.send = send;
		current.sync = sync;
		current.limit = limit;
		current.editBar = editBar;
		current.replyBar = replyBar;
		current.photoBar = photoBar;
		current.addPhoto = addPhoto;
		replace(current.footer, replyBar, editBar, photoBar, h('div', { class: 'dm-compose' }, addPhoto, picker, field, count, send));
		sync();
		drawEditing();
		drawReplying();
		showAttached();
	}

	// Photos (the site's docs/MESSAGES.md): a message to each, always sealed, whatever the conversation is.
	function canAttach() {
		if (current.editing) { app.toast('Finish editing first.', 'info'); return false; }
		if (current.photoRules.opens !== false) return true;
		app.toast(current.group ? reasonText('no_keys', '', true) : reasonText('no_keys_photo', current.with && current.with.username), 'info');
		return false;
	}

	function attachPhotos(files) {
		attach(current.id, files, current.photoRules, { nonce, say: app.toast });
		if (current.field) current.field.focus();
	}
	onAttached((id) => { if (current && current.id === id) showAttached(); });

	function showAttached() {
		if (!current.photoBar) return;
		const box = current.scroller;
		const atEnd = current.gliding || box.scrollHeight - box.scrollTop - box.clientHeight < 40;
		drawAttached(current.photoBar, current.id, () => { showAttached(); current.field.focus(); });
		current.titled = current.with.username;
		const words = attachedTo(current.id).length ? 'Add a Caption' : 'Message ' + current.with.username;
		current.field.placeholder = words;
		current.field.setAttribute('aria-label', words);
		current.sync();
		if (atEnd) box.scrollTop = box.scrollHeight;
	}

	// Dropped anywhere on the conversation.
	let dragging = 0;
	const showDrop = (on) => main.classList.toggle('dropping', on);
	const dragged = (e) => !!(current && current.loaded && current.canMessage && current.photoRules && e.dataTransfer && Array.from(e.dataTransfer.types).includes('Files'));
	main.addEventListener('dragenter', (e) => { if (dragged(e)) { e.preventDefault(); dragging++; showDrop(true); } });
	main.addEventListener('dragover', (e) => { if (dragged(e)) { e.preventDefault(); e.dataTransfer.dropEffect = 'copy'; } });
	main.addEventListener('dragleave', (e) => { if (dragged(e) && --dragging <= 0) { dragging = 0; showDrop(false); } });
	main.addEventListener('drop', (e) => {
		if (!dragged(e)) return;
		e.preventDefault();
		dragging = 0;
		showDrop(false);
		if (canAttach()) attachPhotos(Array.from(e.dataTransfer.files));
	});

	function sendNow() {
		const field = current && current.field;
		if (!field) return;
		// Tidied as the site will keep it, so the bubble doesn't change when the stored copy lands.
		const text = tidy(field.value);
		const attached = current.editing ? [] : attachedTo(current.id);
		const said = visible(text) ? text : '';
		if ((!said && !attached.length) || typedLength(text) > current.limit - (attached.length ? 2 : 0) || attached.some((p) => p.busy)) return;
		if (current.editing) {
			saveEdit(current.editing, text);
			return;
		}
		field.value = '';
		takeAttached(current.id);
		showAttached();
		const at = Date.now(), sent = Math.floor(at / 1000);
		const reply = current.replying ? current.replying.id : null;
		// The words go with the first photo.
		const going = !attached.length ? [{ id: 0, nonce: nonce(), from_me: true, text, sent, at, state: 'pending', reply_to: reply }]
			: attached.map((p, i) => ({ id: 0, nonce: p.nonce, from_me: true, text: '\u{1F4F7} ' + ((!i && said) || 'Photo'), sent, at: at + i, state: 'pending', reply_to: i ? null : reply,
				photo: { caption: i ? '' : said, width: p.width, height: p.height, src: p.src } }));
		stopReplying();
		setDraft(current.id, '');
		current.typingSent = 0;
		current.unreadFrom = 0;
		noteActivity();
		for (const pending of going) {
			if (pending.photo) act('keepPhoto', { nonce: pending.nonce });
			outbox.add(current.queue, pending);
		}
		const send = current.send;
		if (send) {
			send.classList.remove('launch');
			void send.offsetWidth;
			send.classList.add('launch');
		}
		drawMessages(true);
		field.focus();
		const convo = current;
		// After a jump back, the newest page first, so it lands after what came before.
		const start = () => outbox.start(convo.queue, convo.raw, convo.with && convo.with.username);
		if (convo.hasNewer) showLatest(convo).then(start);
		else start();
	}

	// What the outbox tells of the conversation that shows.
	const inOutbox = {
		showing: (q) => !destroyed && !!current && current.loaded && current.queue === q,
		redraw: () => drawThread(false),
		say,
		closed(reason) {
			current.canMessage = false;
			current.reason = reason;
		},
		// The same bubble, now sent: it doesn't come in again.
		sent(pending, m, src) {
			if (pending.photo) current.photos.sent(pending, m, src);
			const k = mkey(m);
			if (!current.primed || current.drawn.has(k)) return;
			current.drawn.set(k, version(m));
			current.landed.add(k);
		},
		add(m) {
			if (!current.messages.some((x) => x.id === m.id)) current.messages.push(m);
			current.messages.sort((a, b) => a.id - b.id);
		},
		ask: (reason) => agreed(current, reason),
		done: () => { if (!destroyed) loadInbox(); }
	};
	outbox.enter(inOutbox);

	function discard(m) {
		outbox.discard(current.queue, m);
		drawMessages(false);
	}

	function retry(m) {
		outbox.retry(current.queue, m);
	}

	// Replaces what shows; the rest of the conversation is still above it and, unless it reaches the newest, below it (hasNewer). False when it couldn't, having said why.
	async function showAround(convo, id) {
		const result = await get('messages', { id: convo.raw, around: id });
		if (destroyed || current !== convo) return false;
		if (!result.ok) {
			app.toast((result.error && result.error.message) || "Couldn't load that message.", 'error');
			return false;
		}
		const list = Array.isArray(result.data.messages) ? result.data.messages : [];
		if (!list.some((m) => m.id === id)) {
			if (list.length && list[0].id < id) return true;
			// An older app hands back the newest page: earlier ones until it's there.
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

	// So what is sent or comes next follows on.
	async function showLatest(convo) {
		const result = await get('messages', { id: convo.raw });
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

	// Kept in place on screen. Returns whether it came.
	async function olderPage(convo) {
		const first = convo.messages.length ? convo.messages[0].id : 0;
		const result = await get('messages', { id: convo.raw, before: first });
		if (destroyed || current !== convo) return false;
		if (!result.ok) {
			app.toast(result.error.message, 'error');
			return false;
		}
		// Asked twice, or jumped elsewhere, while it was on its way.
		if ((convo.messages.length ? convo.messages[0].id : 0) !== first) return true;
		const box = convo.scroller;
		const fromEnd = box.scrollHeight - box.scrollTop;
		const older = result.data.messages || [];
		outbox.arrived(convo.queue, older);
		for (const m of older) convo.drawn.set(mkey(m), version(m));
		convo.messages = older.concat(convo.messages);
		convo.hasMore = !!result.data.has_more;
		drawMessages(false);
		box.scrollTop = box.scrollHeight - fromEnd;
		return true;
	}

	// Only while the window has focus: visible behind another window isn't read, and its notification stays.
	async function markRead() {
		if (!current || document.hidden || !document.hasFocus()) return;
		const theirs = current.messages.filter((m) => !m.from_me && !m.read);
		if (!theirs.length) return;
		const convo = current;
		const result = await act('readMessages', { id: convo.raw, upTo: theirs[theirs.length - 1].id });
		if (destroyed || !result.ok) return;
		inboxChanged();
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
		const last = convo.reached || 0;
		const result = await get('messages', { id: convo.raw, after: last, since: convo.since || undefined });
		// Answered from somewhere else since (another poll, or a jump).
		if (destroyed || current !== convo || (convo.reached || 0) !== last) return;
		if (!result.ok) {
			if (result.error && result.error.code === 'network') setOffline(convo, true);
			return;
		}
		setOffline(convo, false);
		outbox.resumeWaiting(Date.now());
		const state = () => [convo.messages.length, convo.queue.list.length, convo.hasNewer, convo.seenUpTo, convo.seenAt, convo.typing, convo.canMessage, convo.blocked,
			convo.with && convo.with.label, convo.with && convo.with.username, convo.e2ee.on, convo.wasEncrypted, convo.newDevices,
			JSON.stringify([convo.verified, convo.muted, convo.restore, convo.group && convo.group.tag, convo.typers, convo.seen])];
		const before = state();
		const changed = (Array.isArray(result.data.changed) ? result.data.changed : []).some((m) => {
			const had = convo.messages.find((x) => x.id === m.id);
			return had && (had.deleted !== m.deleted || had.edited !== m.edited || JSON.stringify(had.reactions || null) !== JSON.stringify(m.reactions || null));
		});
		const had = new Set(convo.messages.map((m) => m.id));
		const wasOn = convo.e2ee.on;
		// A poll fills in what is between (up to its most at a time): not news.
		const catchingUp = !!convo.hasNewer;
		apply(result.data, true);
		if (!wasOn && convo.e2ee.on && !convo.group) sealHistory(convo);
		if (watchCopy(convo)) return;
		const after = state();
		const arrived = convo.messages.filter((m) => !had.has(m.id) && !m.from_me && !m.kind && !m.blocked);
		if (catchingUp) {
			for (const m of convo.messages) if (!had.has(m.id)) convo.drawn.set(mkey(m), version(m));
			convo.holdScroll = true;
		}
		if (arrived.length || changed || convo.typing) noteActivity();
		if (arrived.length && !catchingUp) {
			const who = (convo.with && convo.with.username) || 'They';
			say(arrived.length === 1 ? writer(arrived[0]) + ': ' + oneLine(arrived[0].text).slice(0, 200) : arrived.length + ' new messages ' + (convo.group ? 'in ' : 'from ') + who + '.');
		}
		if (changed || before.some((v, i) => v !== after[i])) {
			// Words being selected stay put: the redraw waits until they're let go of.
			if (selectingIn(convo.scroller)) convo.redrawLater = true;
			else drawThread(false);
		}
		const news = changed || convo.messages.some((m) => !had.has(m.id));
		await markRead();
		// For its row, which has the last message.
		if (news && !destroyed) loadInbox();
	}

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

	function noteActivity() {
		activeAt = Date.now();
		if (threadTimer && pollWait > THREAD_POLL) schedulePoll(THREAD_POLL);
	}

	async function savePhoto(m) {
		const result = await act('savePhoto', { message: m.id });
		if (!result.ok) app.toast(result.error.message, 'error');
		else if (result.data && result.data.saved) app.toast('Photo saved.', 'success');
	}

	async function copyPhoto(m) {
		const opened = await act('openPhoto', { message: m.id });
		const png = opened.ok ? await pngOf(opened.data.src).catch(() => null) : null;
		const result = await act('copyPhoto', { message: m.id, png });
		app.toast(result.ok ? 'Copied.' : result.error.message, result.ok ? 'success' : 'error');
	}

	// The photo open over the window, which goes once its message is deleted.
	let viewing = null;
	function closeDeleted() {
		if (viewing && current.messages.some((m) => m.deleted && (m.id === viewing.m.id || (m.nonce && m.nonce === viewing.m.nonce)))) viewing.close();
	}
	function openPhoto(convo, m, src) {
		const close = viewPhoto(Object.assign({ src, name: photoName(m, writer(m, 'them', convo)), caption: m.photo.caption ? linked(m.photo.caption) : null,
			onClose: () => { viewing = null; if (!destroyed && current === convo) refocus(convo.scroller, 'photo-' + (m.id || 'n' + m.nonce)); } },
		m.id ? { onSave: () => savePhoto(m), onCopy: () => copyPhoto(m), onMenu: (away) => messageMenu(m, away) } : null));
		if (close) viewing = { m, close };
	}

	async function copyMessage(m) {
		if (await copyText(m.photo ? m.photo.caption : m.text)) app.toast('Copied.', 'success');
		else app.toast("Couldn't copy that. Select the text instead.", 'error');
	}

	// close: puts the photo's viewer away, for what goes on in the conversation.
	function messageMenu(m, close = () => {}) {
		const photo = !m.sealed && !m.deleted && m.photo;
		const items = m.sealed || m.deleted ? [] : !photo ? [{ id: 'copy', label: 'Copy' }]
			: (current.photos.usable(m) ? [{ id: 'save-photo', label: 'Save Photo…' }, { id: 'copy-photo', label: 'Copy Photo' }] : [])
				.concat(photo.caption ? [{ id: 'copy', label: 'Copy Caption' }] : []);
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
			if (choice === 'save-photo') { savePhoto(m); return; }
			if (choice === 'copy-photo') { copyPhoto(m); return; }
			close();
			if (choice === 'reply') startReplying(m);
			else if (choice === 'edit') startEditing(m);
			else if (choice === 'delete') deleteMessage(m);
			else if (choice === 'copy') copyMessage(m);
			else if (String(choice).startsWith('report:')) report(m, String(choice).slice(7));
		});
	}

	function reportMenu(m) {
		app.contextMenu(REPORT_REASONS.map((r) => ({ id: r.id, label: 'Report as ' + r.label + '…' })), (reason) => { if (reason) report(m, reason); });
	}

	function unsentMenu(m) {
		const items = !m.photo ? [{ id: 'copy', label: 'Copy' }] : m.photo.caption ? [{ id: 'copy', label: 'Copy Caption' }] : [];
		if (m.state === 'failed' || outbox.waiting(current.queue).includes(m)) items.push({ id: 'retry', label: m.stale ? 'Send' : 'Try Again' }, { type: 'separator' }, { id: 'discard', label: 'Delete' });
		app.contextMenu(items, (choice) => {
			if (choice === 'copy') copyMessage(m);
			else if (choice === 'retry') retry(m);
			else if (choice === 'discard') discard(m);
		});
	}

	async function report(m, reason) {
		const convo = current;
		const person = convo.group ? groups.get(convo.id).people.get(key(m.sender)) : convo.with;
		const name = (person && person.username) || 'They';
		const note = await app.confirm({
			title: 'Report this message?',
			message: "We'll take a look" + (m.photo && !m.photo.broken ? ', at the photo too' : '') + '. ' + name + " won't know who reported it.",
			confirm: 'Report',
			danger: true,
			input: { placeholder: 'Anything to add? (optional)' }
		});
		if (note === null) return;
		// The site can't read it: the report carries it as this computer opened it.
		const result = await act('reportMessage', { message: m.id, reason, note, text: m.encrypted && !m.sealed && !m.deleted ? m.text : '' });
		if (!result.ok) {
			app.toast(result.error.code === 'rate_limited' ? "You've reported a lot today. Try again tomorrow, or write to us from Feedback." : result.error.message, 'error');
			return;
		}
		app.toast("Thanks for telling us. We'll take a look.", 'success');
		if (!destroyed && person && !convo.blocked && !m.blocked) {
			const block = await app.confirm({ title: 'Block ' + name + ' too?', message: "You won't be able to message each other, and you'll no longer be friends.", confirm: 'Block', cancel: 'Not Now', danger: true });
			if (block) setBlocked(person, true, null, true);
		}
	}

	// Notifications for this player only: seconds, 'forever', or 0 to unmute. Its messages still count as unread.
	async function muteConversation(person, length) {
		const id = key(person && person.id);
		if (!id) return;
		const result = await act('muteConversation', { id: person.id, for: length === 'forever' ? 'forever' : Number(length) });
		if (destroyed) return;
		if (!result.ok) {
			app.toast(result.error && result.error.message === 'Unknown action.' ? 'Update Empanadas.io to mute conversations.'
				: (result.error && result.error.message) || "Couldn't change that.", 'error');
			return;
		}
		inboxChanged();
		const muted = (result.data && result.data.muted) || null;
		const row = shownConversations().find((c) => key(c.with && c.with.id) === id);
		if (row) row.muted = muted;
		app.toast(muted ? mutedText(muted) + '.' : 'Unmuted.', 'success');
		if (current && current.id === id) { current.muted = muted; drawHead(); }
		if (!picking && !searching) drawInbox();
	}

	// Either out of this player's inbox only (back when they open it again or a message arrives), or that and everything they sent in it deleted for both.
	async function deleteConversation(person) {
		if (!person || !person.id) return;
		const name = person.username || 'them';
		const id = key(person.id);
		const group = groups.has(id);
		const open = current && current.id === id ? current.group : null;
		const listed = shownConversations().find((c) => key(c.with && c.with.id) === id);
		const inIt = group && (open || (listed && listed.group) || {}).state === 'member';
		// The undoable choice is the main button; deleting for both is the red one.
		const choice = await app.confirm({
			title: 'Delete conversation ' + (group ? 'in ' : 'with ') + name + '?',
			message: 'Remove from My Messages hides it for you only' + (!group ? '; it comes back if you message ' + name + ' again or they message you. '
				: inIt ? '; you stay in the group, and it comes back when someone writes. ' : '. ')
				+ 'Delete My Messages Too also deletes everything you sent, for ' + (group ? 'everyone' : 'both of you') + ". This can't be undone.",
			other: 'Delete My Messages Too',
			otherDanger: true,
			confirm: 'Remove from My Messages'
		});
		if (!choice || destroyed) return;
		const mine = choice === 'other';
		const result = await act('hideConversation', { id: person.id, delete: mine });
		if (destroyed) return;
		if (!result.ok) {
			app.toast(result.error && result.error.message === 'Unknown action.' ? 'Update Empanadas.io to delete conversations.'
				: (result.error && result.error.message) || "Couldn't delete that.", 'error');
			return;
		}
		app.toast(mine ? 'Conversation and your messages deleted.' : 'Conversation removed.', 'success');
		dropConversation(id, result.data);
	}

	// Out of the inbox, with what was being written.
	function dropConversation(id, answer) {
		inboxChanged();
		for (const p of attachedTo(id)) detach(id, p);
		outbox.empty(id);
		setDraft(id, '');
		const gone = (c) => key(c.with && c.with.id) !== id;
		if (inbox && Array.isArray(inbox.conversations)) inbox.conversations = inbox.conversations.filter(gone);
		older.list = older.list.filter(gone);
		if (answer && Number.isInteger(answer.unread)) app.setUnreadMessages(answer.unread);
		if (current && current.id === id) {
			stopThreadPoll();
			current.typingSent = 0;
			current.photos.close();
			current = null;
			placeholder();
		}
		if (!picking && !searching) drawInbox();
		loadInbox();
	}

	/*
	 * Groups: making one, who is in it, its name, leaving.
	 */
	function changeError(result, people) {
		const error = (result && result.error) || {};
		if (unknownAction(result)) return 'Update Empanadas.io to use groups.';
		const names = (error.who || []).map((id) => ((people || []).find((p) => key(p.id) === key(id)) || {}).username).filter(Boolean);
		return groupReason(error.code, nameList(names), 'change') || error.message || "Couldn't change that.";
	}

	// Friends to put in a group. run(ids, name): the change; its answer once it went, null when closed.
	async function choosePeople({ title, confirm, named, min, max, has, friends, run }) {
		if (!friends) {
			const found = await get('profile', {});
			if (destroyed) return null;
			const all = found.data && found.data.friends && found.data.friends.list;
			if (!Array.isArray(all)) { app.toast("Couldn't load your friends. Try again.", 'error'); return null; }
			friends = all.filter((f) => f.relation === 'friends').sort((a, b) => String(a.username).localeCompare(String(b.username)));
		}
		const free = friends.filter((f) => !has.has(key(f.id)));
		if (free.length < min) {
			await app.confirm({ title, cancel: null, message: has.size ? 'All your friends are already in this group.' : 'You need at least ' + min + ' friends to make a group.' });
			return null;
		}
		const chosen = new Map();
		const name = named ? h('input', { class: 'field', type: 'text', maxlength: groupLimits.name_length, placeholder: 'Group name (optional)', 'aria-label': 'Group name, optional', autocomplete: 'off' }) : null;
		const field = h('input', { class: 'field', type: 'search', placeholder: 'Search friends', 'aria-label': 'Search friends', spellcheck: 'false', autocomplete: 'off' });
		const count = h('p', { class: 'dm-pick-count', role: 'status' });
		const box = h('div', { class: 'dm-pick-list', role: 'group', 'aria-label': 'Friends' });
		let ok = null;
		const sync = () => {
			count.textContent = chosen.size ? nameList([...chosen.values()].map((f) => f.username), 4) : min > 1 ? 'Pick two or more friends.' : 'Pick who to add.';
			if (ok) ok.disabled = chosen.size < min;
			for (const input of box.querySelectorAll('input')) input.disabled = chosen.size >= max && !input.checked;
		};
		const draw = () => {
			const q = field.value.trim().toLowerCase();
			const shown = free.filter((f) => String(f.username).toLowerCase().includes(q));
			replace(box, shown.length ? shown.map((f) => {
				const input = h('input', { type: 'checkbox' });
				input.checked = chosen.has(key(f.id));
				input.addEventListener('change', () => { if (input.checked) chosen.set(key(f.id), f); else chosen.delete(key(f.id)); sync(); });
				return h('label', { class: 'dm-pick' }, avatar(f.pfp), h('span', { class: 'name' }, highlight(f.username, q)), input);
			}) : h('div', { class: 'list-empty' }, 'Nobody by that name.'));
			sync();
		};
		field.addEventListener('input', draw);
		for (;;) {
			const asked = app.confirm({ title, confirm, body: h('div', { class: 'dm-enc dm-picking' }, name, field, box, count) });
			ok = document.querySelector('#modal-root .modal > .actions .btn.primary');
			draw();
			(name || field).focus();
			if (!(await asked) || destroyed) return null;
			const result = await run([...chosen.values()].map((f) => f.id), name ? name.value : '');
			if (destroyed) return null;
			if (result.ok) return result.data;
			app.toast(changeError(result, friends), 'error');
		}
	}

	async function newGroup(friends) {
		// One made although its answer was lost is found again, unless who or its name changed since.
		const tries = new Map();
		const made = await choosePeople({ title: 'New Group', confirm: 'Create Group', named: true, min: 2, max: groupLimits.max - 1, has: new Set(), friends, run: (members, name) => {
			const asked = members.join() + '|' + name;
			if (!tries.has(asked)) tries.set(asked, nonce());
			return act('createGroup', { members, name, nonce: tries.get(asked) });
		} });
		if (!made) return;
		noteGroup(made.with, made.group);
		inboxChanged();
		open(made.with.id, made.with);
		loadInbox();
	}

	// The open conversation as the site has it after a change to the group.
	function tookChange(convo, answer) {
		inboxChanged();
		noteGroup(answer.with, answer.group);
		if (current === convo) {
			Object.assign(convo, { with: answer.with, group: answer.group, canMessage: !!answer.can_message, reason: answer.reason || null });
			drawThread(false);
			poll();
		}
		loadInbox();
	}

	async function addToGroup(back) {
		const convo = current, shape = convo.group;
		const answer = await choosePeople({ title: 'Add People', confirm: 'Add', min: 1, max: shape.max - shape.count, has: new Set((shape.members || []).map((p) => key(p.id))),
			run: (members) => act('addToGroup', { id: convo.raw, members }) });
		if (answer) tookChange(convo, answer);
		if (back && current === convo && !destroyed) return groupInfo();
	}

	async function renameGroup() {
		const convo = current, was = convo.group.name || '';
		const asked = app.confirm({ title: 'Name This Group', message: 'Everyone in it sees the name. Empanadas.io can read it too.', confirm: 'Save', input: { placeholder: 'Group name' } });
		const field = document.querySelector('#modal-root .modal .field');
		field.maxLength = groupLimits.name_length;
		field.value = was;
		field.select();
		const name = await asked;
		if (destroyed) return;
		if (name !== null && name.trim() !== was) {
			const result = await act('renameGroup', { id: convo.raw, name });
			if (destroyed) return;
			if (result.ok) tookChange(convo, result.data);
			else app.toast(changeError(result), 'error');
		}
		if (current === convo) return groupInfo();
	}

	async function removeFromGroup(person) {
		const convo = current;
		if (await app.confirm({ title: 'Remove ' + person.username + '?', confirm: 'Remove', danger: true,
			message: 'They keep the messages they have and get no new ones. Only you can add them back.' }) && !destroyed) {
			const result = await act('removeFromGroup', { id: convo.raw, member: person.id });
			if (destroyed) return;
			if (result.ok) tookChange(convo, result.data);
			else app.toast(changeError(result, convo.group && convo.group.members), 'error');
		}
		if (current === convo && !destroyed) return groupInfo();
	}

	async function leaveGroup(person) {
		const id = key(person.id);
		const shape = current && current.id === id ? current.group : null;
		const runs = shape && shape.owner && key(shape.owner) === owner && shape.count > 1;
		if (!(await app.confirm({ title: 'Leave ' + person.username + '?', confirm: 'Leave', danger: true,
			message: "You won't get its new messages, and nobody can add you back for a day." + (runs ? ' Whoever has been in it longest runs it from then on.' : '') })) || destroyed) return;
		const result = await act('leaveGroup', { id: person.id });
		if (destroyed) return;
		if (!result.ok && (!result.error || result.error.code !== 'left')) { app.toast(changeError(result), 'error'); return; }
		app.toast('You left ' + person.username + '.', 'success');
		dropConversation(id, result.data);
	}

	async function groupInfo() {
		const convo = current;
		if (!convo || !convo.group) return;
		const shape = convo.group, kit = panelKit(), isIn = shape.state === 'member';
		const runs = shape.owner && key(shape.owner) === owner;
		const about = (p) => [p.me ? 'You' : null, p.owner ? 'Owner' : null, p.blocked ? 'Blocked' : p.relation === 'friends' ? 'Friend' : null,
			p.has_keys || p.me ? null : "Can't read messages here yet"].filter(Boolean).join(' \u00b7 ');
		const row = (p) => {
			const name = h('button', { type: 'button', class: 'link' }, p.username);
			name.addEventListener('click', kit.go(() => app.navigate({ screen: 'profile', id: p.id })));
			const actions = [p.relation === 'friends' && !p.me ? kit.button('Message', () => open(p.id, p)) : null, runs && !p.me ? kit.button('Remove', () => removeFromGroup(p), 'danger') : null].filter(Boolean);
			return h('div', { class: 'dm-enc-row' }, avatar(p.pfp, null, p.state ? presenceOf(p.state) : null),
				h('div', { class: 'dm-enc-text' }, name, about(p) ? h('span', null, about(p)) : null),
				actions.length ? h('div', { class: 'dm-enc-actions' }, actions) : null);
		};
		const rows = !isIn ? [h('p', null, groupReason(shape.state) + ' You can still read what you had.')]
			: [kit.row('Name', shape.name || "None, so it's called after who is in it.", kit.button(shape.name ? 'Rename' : 'Name It', renameGroup)),
				kit.head(shape.count + ' of up to ' + shape.max + ' people'),
				shape.count < shape.max ? kit.row('Add People', "Friends of yours. They're in right away.", kit.button('Add', () => addToGroup(true), 'primary')) : null,
				...(shape.members || []).slice().sort((a, b) => b.me - a.me || b.owner - a.owner || String(a.username).localeCompare(String(b.username))).map(row),
				kit.row('Leave Group', "You won't get its new messages.", kit.button('Leave', () => leaveGroup(convo.with), 'danger'))];
		await app.confirm({ title: convo.with.username, body: h('div', { class: 'dm-enc dm-group-info' }, ...rows.filter(Boolean)), cancel: null, confirm: 'Done' });
		if (kit.next && !destroyed && current === convo) await kit.next();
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
		const result = await act('blockPlayer', { id: person.id, block });
		if (btn) btn.disabled = false;
		if (!result.ok) {
			app.toast(result.error.message, 'error');
			return;
		}
		app.toast(person.username + (block ? ' is blocked.' : ' is unblocked.'), 'success');
		// A block unfriends them: profiles kept for the session are out of date.
		forgetProfiles();
		await loadInbox();
		if (current && (current.id === key(person.id) || current.group)) open(current.raw, current.with);
	}

	const onVisible = () => { if (!document.hidden) { noteActivity(); poll(); loadInbox(); } };
	document.addEventListener('visibilitychange', onVisible);
	const onFocus = () => { if (current && current.loaded) markRead(); };
	window.addEventListener('focus', onFocus);
	const inboxTimer = setInterval(() => { if (!document.hidden) loadInbox(); }, INBOX_POLL);
	// The main process's own check (every minute, for the badge) lands here too. Keeps relative times (Now, Yesterday, Seen just now) true without a redraw.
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

	showDraft = (id) => {
		if (current && current.id === id && current.field && !current.editing) {
			current.field.value = draftFor(id);
			current.sync();
		} else if (!picking && !searching && inbox) drawInbox();
	};

	drawInbox();
	loadInbox(true);
	// Drafts show in the inbox once what's kept has been read.
	keptReady().then(() => { if (!destroyed && inbox && !picking) drawInbox(); });
	if (params && params.id) open(params.id);
	else placeholder();

	return {
		title: 'Messages',
		focusSearch() {
			if (picking) stopPicking();
			if (!searchField || !searchField.offsetParent) return false;
			searchField.focus();
			searchField.select();
			return true;
		},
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
			showDraft = null;
			onAttached(null);
			if (current) current.photos.close();
			if (searching) { clearTimeout(searching.timer); clearTimeout(searching.retry); }
			stopThreadPoll();
			clearTimeout(editTimer);
			clearInterval(inboxTimer);
			clearInterval(clockTimer);
			stopTyping(current);
			document.removeEventListener('visibilitychange', onVisible);
			window.removeEventListener('focus', onFocus);
			outbox.leave(inOutbox);
			document.removeEventListener('mousedown', onPointer);
			document.removeEventListener('keydown', onKey, true);
			document.removeEventListener('selectionchange', onSelection);
			clearTimeout(sayTimer);
			offConversations();
		}
	};
}
