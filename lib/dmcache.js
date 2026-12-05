'use strict';

// Each conversation's messages, kept on this computer by account and player, so a
// conversation opens at once, reads offline, and its older pages come from here before
// the site. Kept as the site sent them: an encrypted message stays sealed on disk and is
// opened again with this computer's key when shown (lib/api.js revealCached). The same
// idea as the iOS app's MessageCache. Cleared at sign-out; a save from a request made
// before then is dropped (generation).
//
// What is kept for a conversation is always one unbroken run of its newest messages:
// a page that doesn't meet it replaces it rather than leaving a gap.

const fs = require('fs');
const path = require('path');
const jsonfile = require('./jsonfile');

const LIMIT = 500;
const PAGE = 50;

const rawId = (id) => {
	const hex = String(id || '').toLowerCase().replace(/-/g, '');
	return /^[0-9a-f]{32}$/.test(hex) ? hex : null;
};

const byId = (a, b) => a.id - b.id;
const hasPlain = (list) => (Array.isArray(list) ? list : []).some((m) => m && !m.kind && !m.deleted && typeof m.cipher !== 'string');
const valid = (list) => (Array.isArray(list) ? list : []).filter((m) => m && Number.isInteger(m.id) && m.id > 0);

// What is kept after an answer for the conversation. kept: the last copy or null. params:
// the request's before and after. Returns { thread, joined }: joined when the newest page
// met what was kept, so the kept older ones stayed.
function mergeThread(kept, body, { before, after } = {}, limit = LIMIT) {
	const fresh = valid(body && body.messages).sort(byId);
	const had = kept ? valid(kept.messages) : [];
	let messages;
	let hasMore = kept ? !!kept.has_more : false;
	let joined = false;
	if (before) {
		// Older ones, kept only when they reach back from the oldest kept.
		if (!had.length || Number(before) !== had[0].id) return { thread: kept, joined: false };
		messages = fresh.filter((m) => m.id < had[0].id).concat(had);
		hasMore = !!body.has_more;
	} else if (after) {
		const newest = had.length ? had[had.length - 1].id : 0;
		const ids = new Set(had.map((m) => m.id));
		messages = Number(after) <= newest || !had.length ? had.concat(fresh.filter((m) => !ids.has(m.id))) : had;
		if (!had.length) hasMore = true;
	} else if (fresh.length && had.length && had[0].id <= fresh[0].id && fresh[0].id <= had[had.length - 1].id) {
		messages = had.filter((m) => m.id < fresh[0].id).concat(fresh);
		joined = true;
	} else {
		messages = fresh;
		hasMore = !!body.has_more;
	}
	for (const m of valid(body && body.changed)) {
		const at = messages.findIndex((x) => x.id === m.id);
		if (at >= 0) messages[at] = m;
	}
	messages.sort(byId);
	if (messages.length > limit) {
		messages = messages.slice(-limit);
		hasMore = true;
	}
	const pick = (k) => (body && k in body ? body[k] : kept ? kept[k] : undefined);
	return {
		joined,
		thread: {
			with: pick('with') || null,
			can_message: !!pick('can_message'),
			reason: pick('reason') || null,
			blocked: !!pick('blocked'),
			e2ee: pick('e2ee') || null,
			since: typeof (body && body.now) === 'number' ? body.now : kept ? kept.since || null : null,
			has_more: hasMore,
			messages
		}
	};
}

// The newest `size` kept, as an answer for the conversation's first page.
function newestPage(thread, size = PAGE) {
	const messages = thread.messages.slice(-size);
	return {
		with: thread.with, can_message: thread.can_message, reason: thread.reason, blocked: thread.blocked,
		e2ee: thread.e2ee, has_more: thread.messages.length > size || thread.has_more, messages, cached: true
	};
}

// The `size` kept before message `before`, or null when none are kept before it.
function olderPage(thread, before, size = PAGE) {
	const older = thread.messages.filter((m) => m.id < Number(before));
	if (!older.length) return null;
	return { messages: older.slice(-size), has_more: older.length > size || thread.has_more, cached: true };
}

// sealer: lib/sealedfile.js's, so what was said is locked on disk; plain JSON without one.
function createMessageCache(dir, sealer = jsonfile) {
	let generation = 0;
	const memory = new Map();
	const fileOf = (account, player) => path.join(dir, account, player + '.json');

	function load(account, player) {
		const file = fileOf(account, player);
		if (!memory.has(file)) {
			const kept = sealer.read(file);
			memory.set(file, kept && Array.isArray(kept.messages) ? kept : null);
		}
		return memory.get(file);
	}

	return {
		get generation() { return generation; },

		// After an answer from the site, before it was opened. Returns { joined, since }:
		// since is when the copy kept before it was the site's answer.
		record(account, playerId, body, params, startedIn = generation) {
			const a = rawId(account), p = rawId(playerId);
			if (!a || !p || startedIn !== generation || !body) return { joined: false, since: null };
			let kept = load(a, p);
			// Encrypted, and nothing left in plain text on the site: a copy still holding some (from
			// before its earlier messages were sealed) goes, and the sealed ones come again.
			if (kept && body.e2ee && body.e2ee.on && body.plain_left === 0 && hasPlain(kept.messages)) kept = null;
			const { thread, joined } = mergeThread(kept, body, params || {});
			if (thread && thread !== kept) {
				memory.set(fileOf(a, p), thread);
				sealer.write(fileOf(a, p), thread);
			}
			return { joined, since: kept ? kept.since || null : null };
		},

		thread(account, playerId) {
			const a = rawId(account), p = rawId(playerId);
			const kept = a && p ? load(a, p) : null;
			return kept && kept.messages.length ? newestPage(kept) : null;
		},

		older(account, playerId, before) {
			const a = rawId(account), p = rawId(playerId);
			const kept = a && p ? load(a, p) : null;
			return kept ? olderPage(kept, before) : null;
		},

		// A conversation's copy gone (the player deleted what they sent in it): its next answer
		// starts it again, without their words.
		forget(account, playerId) {
			const a = rawId(account), p = rawId(playerId);
			if (!a || !p) return;
			memory.set(fileOf(a, p), null);
			try { fs.rmSync(fileOf(a, p), { force: true }); } catch (err) { /* already gone */ }
		},

		// Every conversation kept for an account gone (it can read more than when they were kept:
		// history sent to this computer), and anything on its way from before not kept either.
		// What the Messages screen keeps of its own stays.
		forgetAccount(account) {
			const a = rawId(account);
			if (!a) return;
			generation++;
			for (const file of [...memory.keys()]) if (path.dirname(file) === path.join(dir, a)) memory.delete(file);
			try { fs.rmSync(path.join(dir, a), { recursive: true, force: true }); } catch (err) { /* already gone */ }
		},

		// What the Messages screen keeps of its own (messages not sent yet, drafts), by its keys:
		// one file beside the conversations, locked the same way, gone with them at sign-out.
		kept() {
			const all = sealer.read(path.join(dir, 'kept.json'));
			return all && typeof all === 'object' && !Array.isArray(all) ? all : {};
		},

		keep(all) {
			const clean = {};
			for (const [k, v] of Object.entries(all && typeof all === 'object' ? all : {})) {
				if (/^dm-(unsent|drafts)(:[0-9a-f]{32})?$/.test(k) && typeof v === 'string' && v.length <= 2000000) clean[k] = v;
			}
			return sealer.write(path.join(dir, 'kept.json'), clean);
		},

		clear() {
			generation++;
			memory.clear();
			try { fs.rmSync(dir, { recursive: true, force: true }); } catch (err) { /* already gone */ }
		}
	};
}

module.exports = { createMessageCache, mergeThread, newestPage, olderPage, rawId, LIMIT, PAGE };
