'use strict';

// Encrypted messages as this computer opened them, by account, so they can be searched: the
// site can't read them, so it can't search them (the site's docs/MESSAGES.md, Search). Filled
// as messages are opened (lib/api.js reveal) and by walking an encrypted conversation back
// (main.js). Locked by the OS keychain like the kept conversations (lib/sealedfile.js), and
// gone with them at sign-out. Plain-text messages are left to the site's search.

const path = require('path');
const jsonfile = require('./jsonfile');

// The most kept for one account: the newest.
const LIMIT = 100000;
const MAX_TERMS = 6;
const MAX_LENGTH = 100;
const RESULTS = 200;

const rawId = (id) => {
	const hex = String(id || '').toLowerCase().replace(/-/g, '');
	return /^[0-9a-f]{32}$/.test(hex) ? hex : null;
};

// As the site's collation compares: no case, no accents.
const fold = (text) => String(text || '').normalize('NFKD').replace(/\p{M}+/gu, '').toLowerCase();

// A search's words, as the site splits them (dmSearchTerms()): folded, at most MAX_TERMS.
function searchTerms(text) {
	const q = String(text || '').replace(/[\u0000-\u001F\u007F-\u009F]/g, ' ').trim();
	if (!q || Array.from(q).length > MAX_LENGTH) return null;
	const out = [];
	for (const word of q.split(/\s+/)) {
		const f = fold(word);
		if (f && !out.includes(f)) out.push(f);
	}
	return out.length ? out.slice(0, MAX_TERMS) : null;
}

function matches(text, terms) {
	const f = fold(text);
	return terms.every((t) => f.includes(t));
}

// An account by its id as the site's account answer gives it (a number), or a uuid.
const accountOf = (id) => rawId(id) || (/^[1-9][0-9]{0,15}$/.test(String(id)) ? String(id) : null);

function blank() {
	return { convos: {} };
}

function validConvo(c) {
	return c && typeof c === 'object' && c.m && typeof c.m === 'object' && !Array.isArray(c.m);
}

// sealer: lib/sealedfile.js's; plain JSON without one. delay: how long changes wait to be written.
function createSearchIndex(dir, sealer = jsonfile, { delay = 2000 } = {}) {
	let generation = 0;
	const memory = new Map();
	// How many each account keeps, so the limit is checked without counting.
	const counts = new Map();
	const dirty = new Set();
	let timer = null;
	const fileOf = (account) => path.join(dir, account, 'search.json');

	function load(account) {
		if (!memory.has(account)) {
			const kept = sealer.read(fileOf(account));
			const state = kept && typeof kept === 'object' && kept.convos && typeof kept.convos === 'object' ? kept : blank();
			let n = 0;
			for (const [p, c] of Object.entries(state.convos)) {
				if (!rawId(p) || !validConvo(c)) delete state.convos[p];
				else n += Object.keys(c.m).length;
			}
			memory.set(account, state);
			counts.set(account, n);
		}
		return memory.get(account);
	}

	function flush() {
		clearTimeout(timer);
		timer = null;
		for (const account of dirty) {
			const state = memory.get(account);
			if (state) sealer.write(fileOf(account), state);
		}
		dirty.clear();
	}

	function touch(account) {
		dirty.add(account);
		if (!timer) {
			timer = setTimeout(flush, delay);
			if (timer.unref) timer.unref();
		}
	}

	function convoOf(account, player, make) {
		const state = load(account);
		if (!state.convos[player] && make) state.convos[player] = { m: {}, x: {}, before: null, done: false, who: null };
		return state.convos[player] || null;
	}

	// Past LIMIT, the oldest go: down to a little under it, so it isn't done for every one added.
	function trim(account) {
		if (counts.get(account) <= LIMIT) return;
		const state = load(account);
		const all = [];
		for (const [p, c] of Object.entries(state.convos)) for (const id of Object.keys(c.m)) all.push([Number(id), p]);
		all.sort((a, b) => a[0] - b[0]);
		const drop = all.length - Math.floor(LIMIT * 0.95);
		for (const [id, p] of all.slice(0, drop)) delete state.convos[p].m[id];
		counts.set(account, all.length - drop);
	}

	return {
		get generation() { return generation; },

		// A message this computer opened: { id, text, sent, from_me }.
		add(account, playerId, m) {
			const a = accountOf(account), p = rawId(playerId);
			const id = m && Number(m.id);
			if (!a || !p || !Number.isInteger(id) || id <= 0 || typeof m.text !== 'string') return;
			const c = convoOf(a, p, true);
			const row = [m.text, Number(m.sent) || 0, m.from_me ? 1 : 0];
			const was = c.m[id];
			delete c.x[id];
			if (was && was[0] === row[0] && was[1] === row[1] && was[2] === row[2]) return;
			c.m[id] = row;
			if (!was) {
				counts.set(a, (counts.get(a) || 0) + 1);
				trim(a);
			}
			touch(a);
		},

		// One this computer couldn't open (sent before it had a key): counted, never searched.
		unreadable(account, playerId, id) {
			const a = accountOf(account), p = rawId(playerId);
			id = Number(id);
			if (!a || !p || !Number.isInteger(id) || id <= 0) return;
			const c = convoOf(a, p, true);
			if (c.x[id] || c.m[id]) return;
			c.x[id] = 1;
			touch(a);
		},

		remove(account, playerId, id) {
			const a = accountOf(account), p = rawId(playerId);
			const c = a && p ? convoOf(a, p, false) : null;
			if (!c || (!c.m[id] && !c.x[id])) return;
			if (c.m[id]) counts.set(a, counts.get(a) - 1);
			delete c.m[id];
			delete c.x[id];
			touch(a);
		},

		// Everything the player sent in a conversation, gone: they deleted it, for both of them.
		removeMine(account, playerId) {
			const a = accountOf(account), p = rawId(playerId);
			const c = a && p ? convoOf(a, p, false) : null;
			if (!c) return;
			let gone = 0;
			for (const [id, row] of Object.entries(c.m)) {
				if (row[2] === 1) { delete c.m[id]; gone++; }
			}
			if (!gone) return;
			counts.set(a, Math.max(0, (counts.get(a) || 0) - gone));
			touch(a);
		},

		// Who the conversation is with, as an answer named them, for results from here alone.
		person(account, playerId, who) {
			const a = accountOf(account), p = rawId(playerId);
			const c = a && p ? convoOf(a, p, false) : null;
			if (!c || !who || typeof who !== 'object') return;
			const next = { id: String(who.id || p), username: String(who.username || ''), pfp: who.pfp || null };
			if (c.who && c.who.username === next.username && c.who.pfp === next.pfp) return;
			c.who = next;
			touch(a);
		},

		// How far back a conversation has been walked: { before, done }.
		progress(account, playerId) {
			const a = accountOf(account), p = rawId(playerId);
			const c = a && p ? convoOf(a, p, false) : null;
			return { before: c ? c.before || null : null, done: !!(c && c.done) };
		},

		setProgress(account, playerId, { before, done }) {
			const a = accountOf(account), p = rawId(playerId);
			if (!a || !p) return;
			const c = convoOf(a, p, true);
			c.before = Number(before) > 0 ? Number(before) : null;
			c.done = !!done;
			touch(a);
		},

		// The newest message kept for a conversation, to catch up from.
		newest(account, playerId) {
			const a = accountOf(account), p = rawId(playerId);
			const c = a && p ? convoOf(a, p, false) : null;
			return c ? Object.keys(c.m).reduce((most, id) => Math.max(most, Number(id)), 0) : 0;
		},

		players(account) {
			const a = accountOf(account);
			return a ? Object.keys(load(a).convos) : [];
		},

		// Messages holding every word, newest first: [{ player, who, id, text, sent, from_me }], and
		// how many in those conversations this computer can't read (unsearchable).
		search(account, text, { player = null, before = 0, after = 0, limit = RESULTS } = {}) {
			const a = accountOf(account);
			const terms = searchTerms(text);
			const only = player ? rawId(player) : null;
			if (!a || !terms) return { results: [], unsearchable: 0 };
			const out = [];
			let unsearchable = 0;
			for (const [p, c] of Object.entries(load(a).convos)) {
				if (only && p !== only) continue;
				unsearchable += Object.keys(c.x).length;
				for (const [id, row] of Object.entries(c.m)) {
					const n = Number(id);
					if ((before && n >= before) || (after && n <= after) || !matches(row[0], terms)) continue;
					out.push({ player: p, who: c.who || null, id: n, text: row[0], sent: row[1], from_me: row[2] === 1 });
				}
			}
			out.sort((x, y) => y.id - x.id);
			return { results: out.slice(0, limit), unsearchable };
		},

		flush,

		clear() {
			generation++;
			clearTimeout(timer);
			timer = null;
			dirty.clear();
			memory.clear();
			counts.clear();
		}
	};
}

module.exports = { createSearchIndex, searchTerms, fold, LIMIT, MAX_TERMS, MAX_LENGTH };
