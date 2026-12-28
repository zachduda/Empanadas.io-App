'use strict';

// Last good answer of each native screen's endpoint, kept for offline use. Signed-in player's data only; cleared at sign-out.
// Each save names the generation it started in, so a request in flight at sign-out can't write the old account back.

const path = require('path');
const jsonfile = require('./jsonfile');

// The same answer again within this long isn't written again: the inbox alone is asked for every 20 seconds.
const REWRITE = 5 * 60 * 1000;
const KEYS = Object.freeze(['account', 'dashboard', 'leaderboard', 'leaderboard-friends', 'profile', 'updates', 'conversations']);

function withoutToken(body) {
	if (!body || typeof body !== 'object' || Array.isArray(body)) return body;
	if (!('csrf' in body)) return body;
	return Object.assign({}, body, { csrf: '' });
}

// Keys whose answers hold what players wrote (inbox previews), locked by lib/sealedfile.js.
function createAnswers(dir, { now = () => Date.now(), sealer = null, sealed = [] } = {}) {
	let generation = 0;
	const memory = new Map();
	// By key: what is on disk and since when.
	const written = new Map();

	const fileOf = (key) => path.join(dir, key + '.json');

	const store = (key) => (sealer && sealed.includes(key) ? sealer : jsonfile);

	function known(key) {
		return KEYS.includes(key);
	}

	return {
		get generation() { return generation; },

		save(key, body, startedIn = generation) {
			if (!known(key) || startedIn !== generation) return false;
			const entry = { savedAt: now(), body: withoutToken(body) };
			memory.set(key, entry);
			const text = JSON.stringify(entry.body);
			const last = written.get(key);
			if (last && last.text === text && entry.savedAt - last.at < REWRITE) return true;
			if (store(key).write(fileOf(key), entry)) written.set(key, { text, at: entry.savedAt });
			else written.delete(key);
			return true;
		},

		load(key) {
			if (!known(key)) return null;
			if (memory.has(key)) return memory.get(key);
			const entry = store(key).read(fileOf(key));
			if (!entry || typeof entry.savedAt !== 'number' || !entry.body) return null;
			memory.set(key, entry);
			return entry;
		},

		clear() {
			generation++;
			memory.clear();
			written.clear();
			for (const key of KEYS) jsonfile.remove(fileOf(key));
		}
	};
}

module.exports = { KEYS, withoutToken, createAnswers };
