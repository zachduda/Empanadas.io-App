'use strict';

// This computer's key for end-to-end encrypted messages, one per account (lib/dme2ee.js), locked by the keychain where possible.
// A key that exists but can't be unlocked now is never overwritten: it is kept as retired and a new one is made,
// and retired keys are tried on what the new one can't open.

const jsonfile = require('./jsonfile');

const MAX_RETIRED = 5;

function createKeyStore(file, safeStorage = null) {
	const locked = () => !!(safeStorage && safeStorage.isEncryptionAvailable && safeStorage.isEncryptionAvailable());

	function seal(value) {
		const text = JSON.stringify(value);
		return locked() ? { sealed: safeStorage.encryptString(text).toString('base64') } : { plain: text };
	}

	function unseal(entry) {
		if (!entry) return null;
		try {
			const text = entry.sealed
				? (locked() ? safeStorage.decryptString(Buffer.from(entry.sealed, 'base64')) : null)
				: entry.plain;
			const value = text ? JSON.parse(text) : null;
			return value && value.jwk && value.publicKey && value.device ? value : null;
		} catch (err) {
			return null;
		}
	}

	function account(all, id) {
		const entry = all[String(id)];
		return entry && typeof entry === 'object' ? entry : null;
	}

	return {
		// { status: 'ok', key } | { status: 'missing' } | { status: 'locked' } (there is a key but it can't be read now).
		read(id) {
			const entry = account(jsonfile.read(file, {}) || {}, id);
			if (!entry || (!entry.sealed && !entry.plain)) return { status: 'missing' };
			const key = unseal(entry);
			return key ? { status: 'ok', key } : { status: 'locked' };
		},
		load(id) {
			const found = this.read(id);
			return found.status === 'ok' ? found.key : null;
		},
		save(id, value) {
			const all = jsonfile.read(file, {}) || {};
			const was = account(all, id);
			const retired = was && Array.isArray(was.retired) ? was.retired.slice() : [];
			if (was && (was.sealed || was.plain)) {
				const old = unseal(was);
				if (!old || old.device !== value.device) retired.unshift(was.sealed ? { sealed: was.sealed } : { plain: was.plain });
			}
			all[String(id)] = Object.assign(seal(value), retired.length ? { retired: retired.slice(0, MAX_RETIRED) } : {});
			return jsonfile.write(file, all);
		},
		retired(id) {
			const entry = account(jsonfile.read(file, {}) || {}, id);
			return entry && Array.isArray(entry.retired) ? entry.retired.map(unseal).filter(Boolean) : [];
		},
		// Signing out and forgetting this computer.
		forget(id) {
			const all = jsonfile.read(file, {}) || {};
			if (!(String(id) in all)) return true;
			delete all[String(id)];
			return jsonfile.write(file, all);
		}
	};
}

module.exports = { createKeyStore };
