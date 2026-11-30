'use strict';

// JSON files locked by the OS keychain (Electron's safeStorage) where it can, for what
// players wrote: kept conversations, the inbox. Written as { sealed } when the keychain is
// there, as plain JSON when it isn't; read either way, so files from before still open.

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
