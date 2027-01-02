'use strict';

// Each conversation's messages kept per account and player, so conversations open at once, read offline and page back locally. Kept as the site sent them: encrypted messages stay sealed on disk and are opened with this computer's key when shown (lib/api.js revealCached).
// Photos beside them, as sealed as the site has them: what opens one is in its message.
// Cleared at sign-out; a save from a request made before then is dropped (generation).
// What is kept is always one unbroken run of the newest messages: a page that doesn't meet it replaces it.

const fs = require('fs');
const path = require('path');
const jsonfile = require('./jsonfile');

const LIMIT = 500;
const PAGE = 50;
const PHOTOS_BYTES = 200 * 1024 * 1024;
// Seconds the kept copy's since may fall behind when nothing else changed: a poll every few seconds isn't written each time.
const SINCE_LAG = 5 * 60;

const rawId = (id) => {
	const hex = String(id || '').toLowerCase().replace(/-/g, '');
	return /^[0-9a-f]{32}$/.test(hex) ? hex : null;
};

// The site's account id is a number.
const accountOf = (id) => rawId(id) || (/^[1-9][0-9]{0,15}$/.test(String(id)) ? String(id) : null);

const byId = (a, b) => a.id - b.id;
const hasPlain = (list) => (Array.isArray(list) ? list : []).some((m) => m && !m.kind && !m.deleted && typeof m.cipher !== 'string');
const valid = (list) => (Array.isArray(list) ? list : []).filter((m) => m && Number.isInteger(m.id) && m.id > 0);

// kept: the last copy or null. params: the request's before, after and since. Returns { thread, joined }; joined when the newest page met what was kept.
function mergeThread(kept, body, { before, after, since } = {}, limit = LIMIT) {
	const fresh = valid(body && body.messages).sort(byId);
	const had = kept ? valid(kept.messages) : [];
	let messages;
	let hasMore = kept ? !!kept.has_more : false;
	let joined = false;
	const now = body && typeof body.now === 'number' ? body.now : null;
	let asOf = kept ? kept.since || null : null;
	if (before) {
		if (!had.length || Number(before) !== had[0].id) return { thread: kept, joined: false };
		messages = fresh.filter((m) => m.id < had[0].id).concat(had);
		hasMore = !!body.has_more;
	} else if (after) {
		const newest = had.length ? had[had.length - 1].id : 0;
		const ids = new Set(had.map((m) => m.id));
		// Asked from below what is kept (after a jump back), it would leave a gap.
		const meets = had.length && Number(after) >= had[0].id && Number(after) <= newest;
		messages = meets || !had.length ? had.concat(fresh.filter((m) => !ids.has(m.id))) : had;
		if (!had.length) hasMore = true;
	} else if (fresh.length && had.length && had[0].id <= fresh[0].id && fresh[0].id <= had[had.length - 1].id) {
		messages = had.filter((m) => m.id < fresh[0].id).concat(fresh);
		joined = true;
		if (had[0].id === fresh[0].id) asOf = now || asOf;
	} else {
		messages = fresh;
		hasMore = !!body.has_more;
		asOf = now || asOf;
	}
	// Moves on only with an answer that says what changed since, or one lost in between would never be asked for again.
	if (now && (!asOf || (since && Number(since) <= asOf))) asOf = now;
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
	const group = groupOf(kept && kept.group, body && body.group);
	return {
		joined,
		thread: Object.assign({
			with: pick('with') || null,
			can_message: !!pick('can_message'),
			reason: pick('reason') || null,
			blocked: !!pick('blocked'),
			e2ee: pick('e2ee') || null,
			photos: pick('photos') || null,
			since: asOf,
			has_more: hasMore,
			messages
		}, group ? { group } : null)
	};
}

// A group as the site last said it, and who its kept messages are by and about that it no longer lists.
function groupOf(was, now) {
	if (!was || !now) return now || was || null;
	const out = Object.assign({}, now, { members: now.members || was.members || [] });
	const known = new Set(out.members.map((p) => p.id));
	out.people = [].concat(now.people || [], was.people || [], was.members || []).filter((p) => p && p.id && !known.has(p.id) && known.add(p.id)).slice(0, 200);
	return out;
}

function newestPage(thread, size = PAGE) {
	const messages = thread.messages.slice(-size);
	return Object.assign({
		with: thread.with, can_message: thread.can_message, reason: thread.reason, blocked: thread.blocked,
		e2ee: thread.e2ee, photos: thread.photos || null, has_more: thread.messages.length > size || thread.has_more, messages, since: thread.since || null, cached: true
	}, thread.group ? { group: thread.group } : null);
}

function olderPage(thread, before, size = PAGE) {
	const older = thread.messages.filter((m) => m.id < Number(before));
	if (!older.length) return null;
	return { messages: older.slice(-size), has_more: older.length > size || thread.has_more, cached: true };
}

// sealer: lib/sealedfile.js's; plain JSON without one.
function createMessageCache(dir, sealer = jsonfile, photosBytes = PHOTOS_BYTES) {
	let generation = 0;
	const memory = new Map();
	// By file: the since it was last written with.
	const written = new Map();
	const same = (x, y) => !!x && JSON.stringify(Object.assign({}, x, { since: 0 })) === JSON.stringify(Object.assign({}, y, { since: 0 }));
	const fileOf = (account, player) => path.join(dir, account, player + '.json');

	function load(account, player) {
		const file = fileOf(account, player);
		if (!memory.has(file)) {
			const kept = sealer.read(file);
			memory.set(file, kept && Array.isArray(kept.messages) ? kept : null);
			if (memory.get(file)) written.set(file, kept.since || 0);
		}
		return memory.get(file);
	}

	const unsentDir = path.join(dir, 'unsent-photos');
	const unsentFile = (nonce) => path.join(unsentDir, String(nonce).replace(/[^A-Za-z0-9_-]/g, '') + '.json');
	// Those whose message didn't get kept, as when the app closed in between.
	function sweepUnsent(kept) {
		let names = [];
		try { names = fs.readdirSync(unsentDir); } catch (err) { return; }
		for (const name of names) {
			if (!kept.includes(name.replace(/\..*$/, ''))) fs.rmSync(path.join(unsentDir, name), { force: true });
		}
	}

	const photosDir = (account) => path.join(dir, account, 'photos');
	function dropPhotos(account, messages) {
		for (const m of messages) {
			try { fs.rmSync(path.join(photosDir(account), String(m.id)), { force: true }); } catch (err) { /* already gone */ }
		}
	}
	// The ones not looked at longest go first.
	async function makeRoom(folder) {
		const files = [];
		for (const name of await fs.promises.readdir(folder)) {
			const file = path.join(folder, name);
			try {
				const { size, mtimeMs } = await fs.promises.stat(file);
				files.push({ file, size, mtimeMs });
			} catch (err) { /* already gone */ }
		}
		let total = files.reduce((sum, f) => sum + f.size, 0);
		for (const f of files.sort((a, b) => a.mtimeMs - b.mtimeMs)) {
			if (total <= photosBytes) return;
			await fs.promises.rm(f.file, { force: true });
			total -= f.size;
		}
	}

	return {
		get generation() { return generation; },

		// Returns { joined, since }; since is when the previously kept copy was the site's answer.
		record(account, playerId, body, params, startedIn = generation) {
			const a = accountOf(account), p = rawId(playerId);
			if (!a || !p || startedIn !== generation || !body) return { joined: false, since: null };
			dropPhotos(a, valid(body.messages).concat(valid(body.changed)).filter((m) => m.deleted));
			let kept = load(a, p);
			// Encrypted with nothing plain left on the site: a copy still holding plain messages is dropped and refetched sealed.
			if (kept && body.e2ee && body.e2ee.on && body.plain_left === 0 && hasPlain(kept.messages)) kept = null;
			const { thread, joined } = mergeThread(kept, body, params || {});
			if (thread && thread !== kept) {
				const file = fileOf(a, p);
				memory.set(file, thread);
				if (!written.has(file) || (thread.since || 0) - written.get(file) >= SINCE_LAG || !same(kept, thread)) {
					if (sealer.write(file, thread)) written.set(file, thread.since || 0);
					else written.delete(file);
				}
			}
			return { joined, since: kept ? kept.since || null : null };
		},

		thread(account, playerId) {
			const a = accountOf(account), p = rawId(playerId);
			const kept = a && p ? load(a, p) : null;
			return kept && kept.messages.length ? newestPage(kept) : null;
		},

		older(account, playerId, before) {
			const a = accountOf(account), p = rawId(playerId);
			const kept = a && p ? load(a, p) : null;
			return kept ? olderPage(kept, before) : null;
		},

		// The player deleted what they sent: the next answer starts the copy again without their words.
		forget(account, playerId) {
			const a = accountOf(account), p = rawId(playerId);
			if (!a || !p) return;
			dropPhotos(a, valid((load(a, p) || {}).messages));
			memory.set(fileOf(a, p), null);
			written.delete(fileOf(a, p));
			try { fs.rmSync(fileOf(a, p), { force: true }); } catch (err) { /* already gone */ }
		},

		// The account's photos by message id, for lib/api.js photo().
		photos(account) {
			const a = accountOf(account);
			if (!a) return null;
			const startedIn = generation;
			const fileOfPhoto = (id) => path.join(photosDir(a), String(Number(id)));
			return {
				async read(id) {
					try {
						const file = fileOfPhoto(id);
						const sealed = await fs.promises.readFile(file);
						fs.promises.utimes(file, new Date(), new Date()).catch(() => {});
						return sealed;
					} catch (err) {
						return null;
					}
				},
				async write(id, sealed) {
					if (startedIn !== generation) return;
					try {
						const file = fileOfPhoto(id);
						fs.mkdirSync(photosDir(a), { recursive: true });
						fs.writeFileSync(file + '.new', sealed, { mode: 0o600 });
						fs.renameSync(file + '.new', file);
						await makeRoom(photosDir(a));
					} catch (err) { /* asked of the site again */ }
				}
			};
		},

		// Photos on their way out, by their message's nonce, sealed with what opens each, for lib/api.js sendPhoto(). Under the lock kept() is.
		unsent: {
			read(nonce) {
				const kept = sealer.read(unsentFile(nonce));
				return kept && typeof kept.info === 'string' && typeof kept.sealed === 'string' ? { info: kept.info, sealed: Buffer.from(kept.sealed, 'base64') } : null;
			},
			write(nonce, { info, sealed }) {
				return sealer.write(unsentFile(nonce), { info, sealed: Buffer.from(sealed).toString('base64') });
			},
			drop(nonce) {
				try { fs.rmSync(unsentFile(nonce), { force: true }); } catch (err) { /* already gone */ }
			}
		},

		// The account can read more now (history sent to this computer), so its copies and in-flight saves are dropped. The Messages screen's own keep stays.
		forgetAccount(account) {
			const a = accountOf(account);
			if (!a) return;
			generation++;
			for (const file of [...memory.keys()]) if (path.dirname(file) === path.join(dir, a)) {
				memory.delete(file);
				written.delete(file);
			}
			try { fs.rmSync(path.join(dir, a), { recursive: true, force: true }); } catch (err) { /* already gone */ }
		},

		// The Messages screen's own keep (unsent messages, drafts): one locked file, gone at sign-out.
		kept() {
			const read = sealer.read(path.join(dir, 'kept.json'));
			const all = read && typeof read === 'object' && !Array.isArray(read) ? read : {};
			sweepUnsent(JSON.stringify(all));
			return all;
		},

		keep(all) {
			const clean = {};
			for (const [k, v] of Object.entries(all && typeof all === 'object' ? all : {})) {
				if (/^dm-(unsent|drafts)(:[0-9a-f]{32})?$/.test(k) && typeof v === 'string' && v.length <= 2000000) clean[k] = v;
			}
			return sealer.write(path.join(dir, 'kept.json'), clean);
		},

		// Words for a conversation's box, after any already typed there, while the Messages screen isn't up to take them.
		keepDraft(playerId, text) {
			const p = rawId(playerId);
			if (!p || !text) return false;
			const all = this.kept();
			const name = Object.keys(all).find((k) => k.startsWith('dm-drafts:')) || 'dm-drafts';
			let drafts = {};
			try { drafts = JSON.parse(all[name] || '{}') || {}; } catch (err) { /* unreadable: started again */ }
			drafts[p] = typeof drafts[p] === 'string' && drafts[p].trim() ? drafts[p] + '\n' + text : text;
			return this.keep(Object.assign({}, all, { [name]: JSON.stringify(drafts) }));
		},

		clear() {
			generation++;
			memory.clear();
			written.clear();
			try { fs.rmSync(dir, { recursive: true, force: true }); } catch (err) { /* already gone */ }
		}
	};
}

module.exports = { createMessageCache, mergeThread, newestPage, olderPage, rawId, LIMIT, PAGE };
