'use strict';

// The Mac's own passkey sheet and iCloud Keychain, through native/macpasskey (built only on macOS).
// Both need a build signed with build/entitlements.mac.passkeys.plist and its provisioning profile; any other build reports unavailable and lib/api.js uses the browser.

const os = require('os');

const SERVICE = 'io.empanadas.app.message-backup';
const RP_ID = 'empanadas.io';
const PRF_SALT = Buffer.from('867924498a8ca866f24e35def7401ec0e4969976f93dd5b3065abeff37cb2f89', 'hex');

let addon;
function native() {
	if (addon !== undefined) return addon;
	addon = null;
	if (process.platform !== 'darwin') return addon;
	try {
		addon = require('../native/macpasskey/build/Release/macpasskey.node');
	} catch (err) {
		addon = null;
	}
	return addon;
}

// Darwin 24 is macOS 15, the first with passkey PRF in AuthenticationServices.
function macOS15() {
	return process.platform === 'darwin' && Number(os.release().split('.')[0]) >= 24;
}

function entitled() {
	const a = native();
	try {
		return !!(a && a.entitled());
	} catch (err) {
		return false;
	}
}

const b64u = (buf) => Buffer.from(buf).toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const fromB64u = (s) => Buffer.from(String(s).replace(/-/g, '+').replace(/_/g, '/'), 'base64');

function fail(code) {
	const err = new Error('passkey: ' + code);
	err.code = code;
	return err;
}

function available() {
	return entitled();
}

function canAsk() {
	return macOS15() && entitled();
}

async function ask(allow) {
	if (!canAsk()) throw fail('unavailable');
	const ids = (Array.isArray(allow) ? allow : []).filter((c) => typeof c === 'string' && /^[A-Za-z0-9_-]{16,255}$/.test(c)).map(fromB64u);
	let answer;
	try {
		answer = await native().assert(RP_ID, PRF_SALT, ids);
	} catch (err) {
		const code = err && err.code;
		throw fail(code === 'cancelled' || code === 'no_prf' ? code : 'failed');
	}
	if (!answer || !answer.prf || answer.prf.length !== 32 || !answer.credential) throw fail('no_prf');
	return { credential: b64u(answer.credential), prf: new Uint8Array(answer.prf), synced: true };
}

function canReadCloud() {
	return entitled();
}

function cloudSecret(account) {
	if (!canReadCloud() || !/^\d{1,20}$/.test(String(account))) return null;
	const secret = native().keychainRead(SERVICE, String(account));
	return secret && secret.length === 32 ? Buffer.from(secret) : null;
}

module.exports = { available, canAsk, ask, canReadCloud, cloudSecret, PRF_SALT, SERVICE, RP_ID };
