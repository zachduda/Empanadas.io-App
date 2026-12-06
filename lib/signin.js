'use strict';

// Signing in happens in the player's own browser: the app opens the site's /v2/auth/app.php with a PKCE challenge (RFC 7636), and the site hands back an empanadas-io://signin?code=<code> link.
// The app redeems the code at /v2/app/signin.php with the verifier only it holds (lib/api.js redeemSignIn()), so a stray code signs nobody in.
// Same flow as ios/Empanadas/Auth/AppSignIn.swift. Plain Node for testing without Electron.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const SITE = 'https://empanadas.io';
const SCHEME = 'empanadas-io:';

const SIGNIN_TTL = 15 * 60 * 1000;

const MODES = new Set(['login', 'create']);

// Random letters and digits; see appAuthToken() in the site's v2/_lib.php.
const AUTH_TOKEN = /^[A-Za-z0-9]{32,128}$/;

function base64url(buffer) {
	return Buffer.from(buffer).toString('base64')
		.replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function makeVerifier(random = crypto.randomBytes) {
	return base64url(random(32));
}

function challengeFor(verifier) {
	return base64url(crypto.createHash('sha256').update(String(verifier), 'utf8').digest());
}

function modeOf(value) {
	return MODES.has(value) ? value : 'login';
}

function startUrl(challenge, mode) {
	const url = new URL(SITE + '/v2/auth/app.php');
	url.searchParams.set('challenge', challenge);
	url.searchParams.set('mode', modeOf(mode));
	return url.href;
}

function createRequest(mode, { now = Date.now(), verifier = makeVerifier() } = {}) {
	const challenge = challengeFor(verifier);
	return { mode: modeOf(mode), verifier, challenge, startedAt: now, url: startUrl(challenge, mode) };
}

function isFresh(request, now = Date.now()) {
	if (!request || typeof request.startedAt !== 'number') return false;
	const age = now - request.startedAt;
	return age >= 0 && age < SIGNIN_TTL;
}

function parseLink(link) {
	if (typeof link !== 'string' || link.length > 2048) return null;
	try {
		const url = new URL(link);
		return url.protocol === SCHEME ? url : null;
	} catch (err) {
		return null;
	}
}

function isSignInLink(link) {
	const url = parseLink(link);
	return !!url && url.hostname.toLowerCase() === 'signin';
}

// Null unless the link has the shape the site produces (appSigninDeepLink()): anything on the machine can open an empanadas-io:// link.
function signInCode(link) {
	if (!isSignInLink(link)) return null;
	const url = parseLink(link);
	if (url.pathname !== '' && url.pathname !== '/') return null;
	const code = url.searchParams.get('code') || '';
	return AUTH_TOKEN.test(code) ? code : null;
}

// Kept on disk as well as memory: on Windows the link returns through a second launch, and quitting meanwhile would lose the verifier. Expires after SIGNIN_TTL and is removed once finished or cancelled.
function createPendingStore(file) {
	let current = null;

	try {
		const saved = JSON.parse(fs.readFileSync(file, 'utf8'));
		if (saved && typeof saved.verifier === 'string' && isFresh(saved)) {
			current = {
				mode: modeOf(saved.mode),
				verifier: saved.verifier,
				challenge: challengeFor(saved.verifier),
				startedAt: saved.startedAt
			};
			current.url = startUrl(current.challenge, current.mode);
		}
	} catch (err) {
		// Nothing pending.
	}

	function write() {
		try {
			if (!current) {
				fs.rmSync(file, { force: true });
				return;
			}
			fs.mkdirSync(path.dirname(file), { recursive: true });
			const temp = file + '.tmp';
			fs.writeFileSync(temp, JSON.stringify({
				mode: current.mode, verifier: current.verifier, startedAt: current.startedAt
			}), { mode: 0o600 });
			fs.renameSync(temp, file);
		} catch (err) {
			// In memory only, then.
		}
	}

	return {
		get(now = Date.now()) {
			if (current && !isFresh(current, now)) {
				current = null;
				write();
			}
			return current;
		},
		start(mode, now = Date.now()) {
			current = createRequest(mode, { now });
			write();
			return current;
		},
		clear() {
			current = null;
			write();
		}
	};
}

module.exports = {
	SIGNIN_TTL, AUTH_TOKEN,
	base64url, makeVerifier, challengeFor, startUrl, createRequest, isFresh,
	isSignInLink, signInCode, createPendingStore
};
