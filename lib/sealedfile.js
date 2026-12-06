'use strict';

// JSON files locked by the OS keychain (safeStorage) where possible, for what players wrote.
// Stored as { sealed } with a keychain, plain JSON without; both are read, so older files still open.

const jsonfile = require('./jsonfile');

function createSealer(safeStorage = null) {
	const available = () => {
		try { return !!(safeStorage && safeStorage.isEncryptionAvailable && safeStorage.isEncryptionAvailable()); } catch (err) { return false; }
	};

	return {
		read(file, fallback = null) {
			const kept = jsonfile.read(file, null);
			if (!kept || typeof kept !== 'object' || typeof kept.sealed !== 'string' || Object.keys(kept).length !== 1) return kept === null ? fallback : kept;
			if (!available()) return fallback;
			try { return JSON.parse(safeStorage.decryptString(Buffer.from(kept.sealed, 'base64'))); } catch (err) { return fallback; }
		},
		write(file, value) {
			if (!available()) return jsonfile.write(file, value);
			try {
				return jsonfile.write(file, { sealed: safeStorage.encryptString(JSON.stringify(value)).toString('base64') });
			} catch (err) {
				return jsonfile.write(file, value);
			}
		}
	};
}

module.exports = { createSealer };
