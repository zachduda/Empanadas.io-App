'use strict';

const crypto = require('crypto');
const dme2ee = require('./dme2ee');

// The desktop app's native requests to empanadas.io.
//
// The screens are the app's own, drawn from the site's JSON API for the
// native apps, /v2/app/*, which the iOS app uses too: it checks the session
// cookie and the user agent it was signed in with, nothing else. Every answer
// is JSON, errors included:
//
//     { "ok": true,  "api": 1, ... }
//     { "ok": false, "api": 1, "reason": "no_session" }
//
// Changes go through /v2/account_edit.php, the handler the website itself
// uses, with the csrf token those answers hand out (direct messages through
// /v2/app/messages.php, with the same token); save points through
// /v2/gamehistory.php; announcements come from the public api.empanadas.io.
// The same requests as the iOS app (ios/Empanadas/Core/AccountAPI.swift).
//
// Runs in the main process only. The pages of the app never see a cookie or
// a token: they ask for a screen's data over IPC and get the answer back.
//
// fetch(url, init) is injected - Electron's session.fetch() in the app, a
// fake in the tests - and must return a WHATWG Response.

const SITE = 'https://empanadas.io';
const API = 'https://api.empanadas.io';

// The native API, and where it was before the desktop app used it too. The
// site answers at both (each /v2/ios/ file is an alias); the old address is
// only used against a site that does not have the new one yet, so this app
// works whichever is deployed first.
const NATIVE_API = '/v2/app/';
const OLD_NATIVE_API = '/v2/ios/';
// How long the old address is used, once the site turned out not to have the
// new one, before the new one is tried again.
const OLD_API_RECHECK = 60 * 60 * 1000;

const TIMEOUT = 15 * 1000;
const MAX_BODY = 4 * 1024 * 1024;

const MESSAGES = {
	signed_out: "You've been signed out.",
	needs_captcha: 'Please complete a quick check on the website first.',
	rate_limited: "That's a lot of changes at once. Try again in a minute.",
	stale_token: 'Your session needs refreshing. Try again.',
	network: "Couldn't reach Empanadas.io. Check your connection.",
	invalid: "That didn't look right. Try again."
};

class ApiError extends Error {
	constructor(code, message) {
		super(message || MESSAGES[code] || 'Something went wrong on our end. Try again!');
		this.name = 'ApiError';
		this.code = code;
	}
}

function unavailable(detail) {
	return new ApiError('unavailable', detail
		? "This couldn't be loaded (" + detail + ').'
		: "This couldn't be loaded.");
}

function serverError(status) {
	return new ApiError('server', 'Empanadas.io is having trouble right now (error ' + status + '). Try again in a bit.');
}

function formBody(fields) {
	const params = new URLSearchParams();
	for (const [name, value] of fields) params.append(name, String(value));
	return params.toString();
}

function stripTags(text) {
	return String(text || '').replace(/<[^>]*>/g, '').replace(/\s+/g, ' ').trim();
}

function parseJson(text) {
	try {
		return JSON.parse(text);
	} catch (err) {
		return null;
	}
}

// A player's id as the site gives it (ab12cd34-...), or 32 hex digits without
// the dashes. account_edit.php takes the latter.
function rawPlayerId(id) {
	if (typeof id !== 'string') return null;
	const raw = id.replace(/-/g, '').toLowerCase();
	return /^[0-9a-f]{32}$/.test(raw) ? raw : null;
}

function isPlayerId(id) {
	return rawPlayerId(id) !== null && /^[0-9a-fA-F-]{32,36}$/.test(id);
}

// What a search sends: the site takes 2 to 16 characters (iosSearchTerm()).
function searchTerm(text) {
	const term = String(text || '').replace(/\s+/g, ' ').trim();
	return term.length >= 2 && term.length <= 16 ? term : null;
}

// One line, at most the 200 characters the site keeps, as the web's bio box
// sends it.
function bioLine(text) {
	return String(text || '').split(/\r\n|\r|\n/).join(' ').replace(/\s+/g, ' ').trim().slice(0, 200);
}

// account_edit.php says "csrf" when the settings token is stale, and
// CSRF_FAIL_MSG for the friend and bio changes.
function isStaleToken(reason) {
	return reason === 'csrf' || String(reason || '').startsWith('Your request has expired or was invalid');
}

// Is this the native API's own answer ({"ok": Bool, ...}), as opposed to
// nginx's 404 page or a proxy's?
function isNativeReply(text) {
	const reply = parseJson(text);
	return !!reply && typeof reply === 'object' && typeof reply.ok === 'boolean';
}

// The body of a successful /v2/app/ answer, or the error it stands for. A 404
// that is not our JSON is a site without the endpoint; a 5xx that is not, the
// server (or Cloudflare in front of it) failing.
function nativeBody(text, status) {
	const reply = parseJson(text);
	if (!reply || typeof reply !== 'object' || typeof reply.ok !== 'boolean') {
		if (status === 429) throw new ApiError('rate_limited');
		if (status >= 500 && status <= 599) throw serverError(status);
		throw unavailable('HTTP ' + status);
	}
	if (reply.ok) return reply;
	if (reply.reason === 'no_session') throw new ApiError('signed_out');
	if (reply.reason === 'invalid_search') throw new ApiError('invalid', 'Search for 2 to 16 letters or numbers.');
	throw unavailable(reply.reason || 'HTTP ' + status);
}

// A daily reward claim's answer (/v2/app/daily.php). A day already claimed
// (on the website, another device) is not an error: it pays nothing and
// carries the reward as it stands.
function dailyClaimBody(text, status) {
	const reply = parseJson(text);
	const reason = reply && typeof reply === 'object' ? reply.reason : null;
	if (reason === 'csrf') throw new ApiError('stale_token');
	if (reason === 'review') throw new ApiError('server', "This is a demo account for App Review, so rewards aren't saved.");
	if (reason === 'claimed' && reply.daily && typeof reply.daily === 'object') {
		return { granted: 0, peppers: null, daily: reply.daily };
	}
	const body = nativeBody(text, status);
	if (!body.daily || typeof body.daily !== 'object') throw unavailable('unexpected reply');
	return { granted: Number(body.granted) || 0, peppers: Number.isFinite(body.peppers) ? body.peppers : null, daily: body.daily };
}

// Direct messages (/v2/app/messages.php): what each refusal means, for the
// screens to show and switch on (the error's code is the site's reason).
const MESSAGE_REASONS = {
	not_friends: 'You can only message friends.',
	blocked: "You blocked them. Unblock them to send a message.",
	unavailable: "You can't message them right now.",
	unverified: 'Verify your email address to send messages.',
	rate_limited: "You're sending messages too quickly. Wait a minute and try again.",
	too_long: 'That message is too long. Keep it under 1,000 characters.',
	empty: 'Type a message first.',
	not_found: "That couldn't be found.",
	self: "You can't message yourself.",
	no_keys: "They have no device set up for encrypted messages right now. They need to open Messages on the website or an updated app, or you can turn encryption off.",
	keys_changed: 'Their devices changed. Try again.',
	too_late: "Messages can only be edited for a minute after they're sent.",
	deleted: 'That message was deleted.',
	encryption_required: 'This conversation is end-to-end encrypted now. Try again.',
	invalid: "That message couldn't be sent. Try again.",
	wrong_pin: "That's not your Recovery PIN.",
	locked: 'That was the last try, so your message backup was deleted.',
	recovery_unavailable: "Message Recovery isn't available right now."
};

// What this computer calls itself to the player's other devices, when one sends it its history.
const DEVICE_LABEL = process.platform === 'darwin' ? 'Mac app' : process.platform === 'win32' ? 'Windows app' : 'Linux app';

// What a message can be reacted with (dmReactions() on the site).
const REACTIONS = ['\u{1F44D}', '\u{2764}\u{FE0F}', '\u{1F602}', '\u{1F62E}', '\u{1F622}', '\u{1F525}'];

// What a message the site can't read says when this computer can't read it either.
const SEALED_TEXT = '\u{1F512} Can\'t be read on this computer';
const DELETED_TEXT = 'Message deleted';

// The most a message holds; the site says so with each answer (max_length).
const MESSAGE_MAX = 1000;

// The first n code points of text, as the site counts them (never half an emoji).
const codePoints = (text, n) => Array.from(String(text)).slice(0, n).join('');

// A message as the site will keep it, for checking before it is sent: the
// site tidies it the same way (dmBody() in v2/_messages.php) and has the last
// word.
function messageText(text) {
	return dme2ee.tidy(text);
}

// The device's id for one message: a retry under the same one is the same
// message to the site.
function isMessageNonce(nonce) {
	return typeof nonce === 'string' && /^[A-Za-z0-9_-]{8,32}$/.test(nonce);
}

function messageId(id) {
	const n = Number(id);
	return Number.isSafeInteger(n) && n > 0 ? n : 0;
}

// An answer of /v2/app/messages.php: the body, or an ApiError whose code is
// the site's reason (stale_token for csrf, signed_out for no_session).
function messagesBody(text, status) {
	const reply = parseJson(text);
	if (!reply || typeof reply !== 'object' || typeof reply.ok !== 'boolean') return nativeBody(text, status);
	if (reply.ok) return reply;
	const reason = String(reply.reason || '');
	if (reason === 'no_session') throw new ApiError('signed_out');
	if (reason === 'csrf') throw new ApiError('stale_token');
	if (MESSAGE_REASONS[reason]) {
		const message = reason === 'too_long'
			? 'That message is too long. Keep it under ' + (Number(reply.max_length) || MESSAGE_MAX).toLocaleString('en-US') + ' characters.'
			: MESSAGE_REASONS[reason];
		const error = new ApiError(reason, message);
		// The status too: only a 403 is the site refusing; 'unavailable' from a 5xx (a site from
		// before server_error) is its own trouble, not a block.
		error.status = status;
		if (reply.keys) error.keys = reply.keys;
		if (reply.e2ee) error.e2ee = reply.e2ee;
		if (reply.sealed) error.sealed = true;
		if (Number.isInteger(reply.attempts_left)) error.attemptsLeft = reply.attempts_left;
		throw error;
	}
	if (status >= 500 && status <= 599) throw serverError(status);
	throw unavailable(reason || 'HTTP ' + status);
}

// The save points' answers: {"result": Bool, "reason": String?}.
const SAVE_POINT_REASONS = {
	not_found: "That save point couldn't be found.",
	reset: "That save point is from before an anti-cheat reset, so it can't be restored.",
	locked: 'Your account is locked, so its game data can\'t be changed right now.',
	empty: 'That save point has nothing in it to restore.'
};

function gameHistoryBody(text, status) {
	const reply = parseJson(text);
	if (!reply || typeof reply !== 'object' || typeof reply.result !== 'boolean') {
		if (status === 429) throw new ApiError('rate_limited');
		if (status >= 500 && status <= 599) throw serverError(status);
		throw unavailable('HTTP ' + status);
	}
	if (reply.result) return reply;
	const reason = String(reply.reason || '');
	if (reason === 'no_session') throw new ApiError('signed_out');
	if (reason === 'csrf') throw new ApiError('stale_token');
	if (reason === 'cooldown') {
		const wait = Math.max(1, Number(reply.wait) || 30);
		throw new ApiError('server', 'You can restore once every 30 seconds. Try again in ' + wait + ' second' + (wait === 1 ? '' : 's') + '.');
	}
	throw new ApiError('server', SAVE_POINT_REASONS[reason] || (reason ? stripTags(reason) : undefined));
}

// dmKeys: lib/dmkeys.js's store, for this computer's message key. deviceBook: where each
// conversation's devices are remembered between launches ({ get(account, player), set(account,
// player, value) }), so one that appears can be said. searchIndex: lib/dmsearch.js's, told of each
// encrypted message as it is opened (add, unreadable, remove) and who a conversation is with (person).
function createApi({ fetch, userAgent = () => '', onSignedOut = () => {}, now = () => Date.now(), dmKeys = null, deviceBook = null, searchIndex = null }) {
	let token = null;
	// This computer's key for the signed-in account, made and handed to the site once a launch.
	let deviceKey = null;
	let deviceAccount = null;
	// Its id once known, which every GET of messages.php names so the site keeps it fresh.
	let deviceId = null;
	// The account's earlier keys on this computer (dmkeys.js retired), for what the current one can't open.
	let oldKeys = null;
	// This account's uuid as envelopes name players (messages.php's `me`).
	let me = null;
	// Each conversation's devices, from its last answer, to seal the next message for.
	const conversationKeys = new Map();
	// Whether each conversation is end-to-end encrypted, from its last answer.
	const conversationE2ee = new Map();
	// Messages already opened, by id and edit.
	const opened = new Map();
	// By message id, for a report: the words exactly as sealed and the franking key the site
	// checks them with (v3).
	const franked = new Map();
	// Until when the old address of the native API is used (see NATIVE_API).
	let oldApiUntil = 0;
	// Message Recovery keys this computer set up, this launch: no note about them in conversations.
	const ownRecovery = new Set();
	// History being sent to a device of this player's (the site's docs/MESSAGES.md): who grants
	// (this computer's key, or the recovery key, which is only ever here in memory) to whom, and how
	// far it has got. One at a time.
	let historyJob = null;

	async function send(url, { method = 'GET', form = null, credentials = 'include', timeout = TIMEOUT } = {}) {
		const headers = { Accept: 'application/json, text/plain, */*' };
		const ua = userAgent();
		if (ua) headers['User-Agent'] = ua;
		const init = { method, headers, cache: 'no-store', redirect: 'follow', credentials };
		if (form) {
			headers['Content-Type'] = 'application/x-www-form-urlencoded';
			init.body = formBody(form);
		}

		const attempt = async () => {
			const abort = new AbortController();
			const timer = setTimeout(() => abort.abort(), timeout);
			try {
				const res = await fetch(url, Object.assign({}, init, { signal: abort.signal }));
				const buffer = Buffer.from(await res.arrayBuffer());
				if (buffer.length > MAX_BODY) throw new ApiError('server', 'That answer was too big.');
				return { status: res.status, text: buffer.toString('utf8') };
			} finally {
				clearTimeout(timer);
			}
		};

		try {
			return await attempt();
		} catch (err) {
			if (err instanceof ApiError) throw err;
			// A request that changes nothing is tried once more: just after
			// launch or waking, the connection is often still coming up.
			if (method === 'GET' && !(err && err.name === 'AbortError')) {
				await new Promise((resolve) => setTimeout(resolve, 1500));
				try {
					return await attempt();
				} catch (again) {
					if (again instanceof ApiError) throw again;
				}
			}
			throw new ApiError('network');
		}
	}

	function remember(csrf) {
		if (typeof csrf === 'string' && csrf) token = csrf;
	}

	// One request to the native API, by endpoint name ("dashboard.php"). At
	// /v2/app/, or at /v2/ios/ when the site has answered a plain 404 for
	// /v2/app/ (a site from before the move): then for OLD_API_RECHECK. Safe
	// for a POST too: a path the site does not have changed nothing.
	async function sendNative(name, query, opts) {
		const urlAt = (base) => {
			const url = new URL(SITE + base + name);
			for (const [key, value] of Object.entries(query || {})) {
				if (value !== undefined && value !== null && value !== '') url.searchParams.set(key, String(value));
			}
			return url.href;
		};
		if (now() < oldApiUntil) return send(urlAt(OLD_NATIVE_API), opts);
		const reply = await send(urlAt(NATIVE_API), opts);
		if (reply.status !== 404 || isNativeReply(reply.text)) return reply;
		const old = await send(urlAt(OLD_NATIVE_API), opts);
		if (old.status !== 404 || isNativeReply(old.text)) oldApiUntil = now() + OLD_API_RECHECK;
		return old;
	}

	async function nativeGet(name, query) {
		const { status, text } = await sendNative(name, query);
		try {
			const body = nativeBody(text, status);
			remember(body.csrf);
			return body;
		} catch (err) {
			if (err.code === 'signed_out') onSignedOut();
			throw err;
		}
	}

	async function account() {
		return nativeGet('account.php');
	}

	// Runs a change with the session's token: the one last seen, else a fresh
	// one. The site clears its token after a mismatch (a web page issued a
	// new one meanwhile), so on that the change is tried once more.
	async function withToken(body) {
		let csrf = token;
		if (!csrf) csrf = (await account()).csrf;
		try {
			return await body(csrf);
		} catch (err) {
			if (!(err instanceof ApiError) || err.code !== 'stale_token') throw err;
			token = null;
			const fresh = (await account()).csrf;
			return body(fresh);
		}
	}

	// POST /v2/account_edit.php, the handler behind every change on the
	// account page.
	async function change(action, fields, csrf) {
		const { status, text } = await send(SITE + '/v2/account_edit.php', {
			method: 'POST',
			form: [['account_change', action], ...fields, ['csrf', csrf]]
		});
		if (status === 429) throw new ApiError('rate_limited');
		if (status !== 200) throw new ApiError('server', 'Error ' + status);
		const reply = parseJson(text) || {};
		if (Number(reply.result) === 1) return reply;
		const reason = typeof reply.reason === 'string' ? reply.reason : '';
		if (reason === 'no_session') {
			onSignedOut();
			throw new ApiError('signed_out');
		}
		if (reason === 'needs_captcha') throw new ApiError('needs_captcha');
		if (isStaleToken(reason)) throw new ApiError('stale_token');
		throw new ApiError('server', stripTags(reason) || undefined);
	}

	function playerField(id) {
		const raw = rawPlayerId(id);
		if (!raw) throw new ApiError('invalid', "That player couldn't be found.");
		return raw;
	}

	async function messagesGet(query) {
		const { status, text } = await sendNative('messages.php', deviceId ? Object.assign({ device: deviceId }, query) : query);
		try {
			const body = messagesBody(text, status);
			remember(body.csrf);
			if (typeof body.me === 'string' && /^[0-9a-f]{32}$/.test(body.me)) me = body.me;
			// The site no longer has this computer's key: handed over again.
			if (body.device_known === false && deviceKey) {
				const key = await deviceKey.catch(() => null);
				if (key) await messagesPost([['action', 'register_key'], ['public_key', key.publicKey], ['label', DEVICE_LABEL]]).catch(() => {});
			}
			return body;
		} catch (err) {
			if (err.code === 'signed_out') onSignedOut();
			throw err;
		}
	}

	async function ownKey() {
		const account = await accountId();
		if (deviceKey && deviceAccount === account) return deviceKey;
		deviceAccount = account;
		oldKeys = null;
		deviceKey = (async () => {
			let kept = dmKeys ? dmKeys.load(account) : null;
			let key = null;
			if (kept) {
				try {
					key = { privateKey: await dme2ee.importPrivate(kept.jwk), publicKey: kept.publicKey, device: kept.device };
				} catch (err) {
					key = null;
				}
			}
			if (!key) {
				// None yet, or one the keychain won't open now: a new one for what is sent from now
				// on. dmkeys.js keeps the old one (retired) rather than writing over it.
				key = await dme2ee.newDeviceKey(true);
				if (dmKeys) dmKeys.save(account, { jwk: await dme2ee.exportPrivate(key.privateKey), publicKey: key.publicKey, device: key.device });
			}
			await messagesPost([['action', 'register_key'], ['public_key', key.publicKey], ['label', DEVICE_LABEL]]);
			deviceId = key.device;
			return key;
		})();
		deviceKey.catch(() => { deviceKey = null; });
		return deviceKey;
	}

	async function retiredKeys() {
		if (!oldKeys) {
			oldKeys = (async () => {
				const out = [];
				const list = dmKeys && dmKeys.retired && deviceAccount ? dmKeys.retired(deviceAccount) : [];
				for (const k of list) {
					try { out.push({ privateKey: await dme2ee.importPrivate(k.jwk), publicKey: k.publicKey, device: k.device }); } catch (err) { /* not a key */ }
				}
				return out;
			})();
		}
		return oldKeys;
	}

	// Who the site says sent a message to whom: what a v2 envelope must have been sealed as.
	function contextOf(m, playerRaw, nonce) {
		return { sender: m.from_me ? me : playerRaw, recipient: m.from_me ? playerRaw : me, nonce: nonce === undefined ? String(m.nonce || '') : nonce };
	}

	const openedKey = (cipher, ctx) => cipher + '|' + ctx.sender + '|' + ctx.recipient + '|' + ctx.nonce;

	let accountIdPromise = null;
	function accountId() {
		if (!accountIdPromise) {
			accountIdPromise = account().then((body) => {
				const id = body && body.account && body.account.id;
				if (!id) throw unavailable('no account id');
				return String(id);
			});
			accountIdPromise.catch(() => { accountIdPromise = null; });
		}
		return accountIdPromise;
	}

	// The words of a message, opened here: the site only ever has the envelope. playerRaw: the
	// other player, which with from_me and the nonce is what a v2 envelope must say it is.
	async function reveal(m, key, playerRaw) {
		if (!m || typeof m !== 'object') return m;
		if (m.deleted) {
			m.text = DELETED_TEXT;
			if (searchIndex && deviceAccount && messageId(m.id)) searchIndex.remove(deviceAccount, playerRaw, messageId(m.id));
		} else if (typeof m.cipher === 'string') {
			// By the envelope and what it is said to be: an edit is a new envelope, an inbox row says
			// nothing of edits, and one shown as something else is opened again. Without a key
			// yet, unreadable for now rather than remembered as unreadable.
			const ctx = contextOf(m, playerRaw);
			const k = openedKey(m.cipher, ctx);
			if (!opened.has(k) && key) {
				let out = { text: SEALED_TEXT, sealed: true };
				for (const tryKey of [key].concat(await retiredKeys())) {
					try {
						const o = await dme2ee.opening(m.cipher, tryKey, ctx);
						out = { text: o.text, sealed: false, words: o.words, franking: o.franking, granter: o.granter || '' };
						break;
					} catch (err) { /* the next key, or sealed */ }
				}
				opened.set(k, out);
			}
			const got = opened.get(k) || { text: SEALED_TEXT, sealed: true };
			m.text = got.text;
			m.sealed = got.sealed;
			// The device it was sealed on ('' for v1, which doesn't say), for Messages to check
			// against the sender's devices (knownDevices()).
			if (!got.sealed) m.sealer = (await dme2ee.sealedBy(m.cipher)) || '';
			// Opened through a grant: the key that granted it, which must be one of this player's.
			if (!got.sealed && got.granter) m.granter = got.granter;
			if (got.franking && messageId(m.id)) franked.set(messageId(m.id), { words: got.words, franking: got.franking });
			m.encrypted = true;
			// Only once a key was tried: without one yet, it may open later.
			if (searchIndex && deviceAccount && messageId(m.id) && (key || opened.has(k))) {
				if (got.sealed) searchIndex.unreadable(deviceAccount, playerRaw, messageId(m.id));
				else searchIndex.add(deviceAccount, playerRaw, { id: messageId(m.id), text: got.text, sent: m.sent, from_me: !!m.from_me });
			}
		}
		delete m.cipher;
		return m;
	}

	// The devices a conversation's messages are sealed for, as this computer last saw them: new
	// ones since, by count ({theirs, mine}), or null; and what is seen now remembered.
	function newDevices(playerRaw, keys) {
		if (!deviceBook || !deviceAccount || !keys || !Array.isArray(keys.mine) || !Array.isArray(keys.theirs)) return null;
		const was = deviceBook.get(deviceAccount, playerRaw);
		const now = { theirs: keys.theirs.map((k) => k && k.device), mine: keys.mine.map((k) => k && k.device).filter((d) => d && d !== deviceId) };
		const union = (a, b) => [...new Set([].concat(a || [], b))].slice(-40);
		deviceBook.set(deviceAccount, playerRaw, { theirs: union(was && was.theirs, now.theirs), mine: union(was && was.mine, now.mine) });
		if (!was) return null;
		// A Message Recovery key is said as such; one this computer set up itself, not at all.
		const added = (list, seen, recovery) => list.filter((k) => k && !!k.recovery === recovery && k.device !== deviceId
			&& !ownRecovery.has(k.device) && !(seen || []).includes(k.device)).length;
		const fresh = { theirs: added(keys.theirs, was.theirs, false), mine: added(keys.mine, was.mine, false),
			theirsRecovery: added(keys.theirs, was.theirs, true) > 0, mineRecovery: added(keys.mine, was.mine, true) > 0 };
		return fresh.theirs || fresh.mine || fresh.theirsRecovery || fresh.mineRecovery ? fresh : null;
	}

	// The site didn't list this computer among the account's devices (a registration that
	// failed, or it forgot it): handed over again, so messages are sealed for it.
	async function registerIfForgotten(keys) {
		if (!deviceKey || !keys || !Array.isArray(keys.mine)) return;
		let key;
		try { key = await deviceKey; } catch (err) { return; }
		if (keys.mine.some((k) => k && k.device === key.device)) return;
		try { await messagesPost([['action', 'register_key'], ['public_key', key.publicKey], ['label', DEVICE_LABEL]]); } catch (err) { /* the next answer tries again */ }
	}

	async function keyOrNull() {
		try { return await ownKey(); } catch (err) { return null; }
	}

	const hasCipher = (list) => list.some((m) => m && typeof m.cipher === 'string');

	// Every device this computer has seen listed for each side of a conversation, this one's own
	// (and its retired keys) included: a message sealed on any other could have been made by the site.
	async function knownDevices(playerRaw, keys) {
		const book = deviceBook && deviceAccount ? deviceBook.get(deviceAccount, playerRaw) : null;
		const ids = (list) => (Array.isArray(list) ? list : []).map((k) => (k && typeof k === 'object' ? k.device : k)).filter((d) => typeof d === 'string' && d);
		const own = (deviceId ? [deviceId] : []).concat((await retiredKeys()).map((k) => k.device));
		return {
			mine: [...new Set(ids(book && book.mine).concat(ids(keys && keys.mine), own))],
			theirs: [...new Set(ids(book && book.theirs).concat(ids(keys && keys.theirs)))]
		};
	}

	async function revealThread(body, playerRaw) {
		const key = hasCipher([].concat(body.messages || [], body.changed || [])) ? await keyOrNull() : null;
		if (body.keys) {
			conversationKeys.set(playerRaw, body.keys);
			await registerIfForgotten(body.keys);
			const fresh = newDevices(playerRaw, body.keys);
			if (fresh && body.e2ee && body.e2ee.on) body.new_devices = fresh;
		}
		if (body.e2ee) conversationE2ee.set(playerRaw, !!body.e2ee.on);
		for (const m of [].concat(body.messages || [], body.changed || [])) await reveal(m, key, playerRaw);
		if (searchIndex && deviceAccount && body.with) searchIndex.person(deviceAccount, playerRaw, body.with);
		body.known_devices = await knownDevices(playerRaw, body.keys || conversationKeys.get(playerRaw));
		delete body.keys;
		return body;
	}

	async function revealInbox(body) {
		const key = hasCipher((Array.isArray(body.conversations) ? body.conversations : []).map((c) => c && c.last)) ? await keyOrNull() : null;
		for (const c of Array.isArray(body.conversations) ? body.conversations : []) {
			const last = c && c.last;
			if (!last) continue;
			if (last.deleted) last.preview = DELETED_TEXT;
			else if (typeof last.cipher === 'string') {
				await reveal(last, key, rawPlayerId(c.with && c.with.id));
				last.preview = last.sealed ? '\u{1F512} Encrypted message' : String(last.text).replace(/\s+/g, ' ').trim();
				delete last.text;
			}
			delete last.cipher;
		}
		return body;
	}

	// Plain text, or once the conversation is encrypted, sealed for both players' devices (and
	// this one). Sealed again if the site says it was turned on meanwhile, or a device is new.
	// Returns the reply and whether it went sealed.
	// seal: an edit of an encrypted message, which stays encrypted whatever the conversation is now.
	// nonce: the message's own, which its envelope is bound to (an edit keeps the original's).
	async function wordsPost(playerRaw, text, fields, seal = false, nonce = '') {
		if (!conversationE2ee.has(playerRaw) || !me) {
			const fresh = await messagesGet({ with: playerRaw, after: Number.MAX_SAFE_INTEGER });
			if (fresh.keys) conversationKeys.set(playerRaw, fresh.keys);
			conversationE2ee.set(playerRaw, !!(fresh.e2ee && fresh.e2ee.on));
		}
		for (let attempt = 0; ; attempt++) {
			const sealed = seal || conversationE2ee.get(playerRaw);
			let form = [...fields, ['text', text]];
			if (sealed) {
				const key = await ownKey();
				const keys = conversationKeys.get(playerRaw);
				const all = [].concat((keys && keys.mine) || [], (keys && keys.theirs) || [], [{ device: key.device, key: key.publicKey }]);
				let cipher;
				try {
					cipher = await dme2ee.seal(text, all, { from: key, sender: me, recipient: playerRaw, nonce });
				} catch (err) {
					if (err.message === 'empty') throw new ApiError('empty', MESSAGE_REASONS.empty);
					throw new ApiError('no_keys', MESSAGE_REASONS.no_keys);
				}
				form = [...fields, ['cipher', cipher]];
			}
			try {
				return { reply: await messagesPost(form), sealed };
			} catch (err) {
				const again = err instanceof ApiError && attempt < 2 && err.keys && (err.code === 'keys_changed' || (err.code === 'encryption_required' && err.e2ee));
				if (!again) throw err;
				conversationKeys.set(playerRaw, err.keys);
				if (err.e2ee) conversationE2ee.set(playerRaw, !!err.e2ee.on);
				if (err.sealed) seal = true;
			}
		}
	}

	function messagesPost(fields) {
		return withToken(async (csrf) => {
			const { status, text } = await sendNative('messages.php', null, { method: 'POST', form: [...fields, ['csrf', csrf]] });
			try {
				return messagesBody(text, status);
			} catch (err) {
				if (err.code === 'signed_out') onSignedOut();
				throw err;
			}
		});
	}

	return {
		account,
		dashboard: () => nativeGet('dashboard.php'),
		leaderboard: () => nativeGet('leaderboard.php'),

		profile(id) {
			if (id === undefined || id === null || id === '') return nativeGet('profile.php');
			if (!isPlayerId(id)) return Promise.reject(new ApiError('invalid', "That player couldn't be found."));
			return nativeGet('profile.php', { id: String(id).toLowerCase() });
		},

		search(text, page = 0) {
			const q = searchTerm(text);
			if (!q) return Promise.resolve({ ok: true, query: String(text || ''), page: 0, has_more: false, results: [] });
			const p = Math.max(0, Math.min(50, Math.floor(Number(page) || 0)));
			return nativeGet('search.php', { q, p: p || undefined });
		},

		feedbackForm: () => nativeGet('feedback.php'),

		sendFeedback({ subject, message, wantsReply }) {
			const text = String(message || '').trim();
			const s = Math.floor(Number(subject));
			if (!Number.isFinite(s) || s < 0) return Promise.reject(new ApiError('invalid', 'Pick what your feedback is about.'));
			return withToken((csrf) => change('feedback', [
				['s', s], ['m', text], ['nr', wantsReply ? 1 : 0], ['sso', 0]
			], csrf));
		},

		addFriend: (id) => withToken((csrf) => change('add_friend', [['uuid', playerField(id)]], csrf)),
		answerFriend: (id, accept) => withToken((csrf) =>
			change('pending_friend', [['uuid', playerField(id)], ['r', accept ? 1 : 0]], csrf)),
		// Unfriends, or takes back a request: whatever is between the two.
		removeFriend: (id) => withToken((csrf) => change('delete_friend', [['uuid', playerField(id)], ['r', 0]], csrf)),
		updateBio: (text) => withToken((csrf) => change('bio', [['m', bioLine(text)]], csrf)),

		// One account_change=settings write, as the account page sends it.
		updateSetting(field, value) {
			if (!/^[a-z]{2,24}$/.test(String(field))) return Promise.reject(new ApiError('invalid'));
			const v = Math.floor(Number(value));
			if (!Number.isFinite(v) || v < 0 || v > 9) return Promise.reject(new ApiError('invalid'));
			return withToken((csrf) => change('settings', [[field, v]], csrf));
		},

		// The site checks the typed phrase (DELETE) itself.
		deleteAccount: (confirmation) => withToken((csrf) =>
			change('delete_account', [['cp', String(confirmation || '')]], csrf)),

		async savePoints(before) {
			const url = new URL(SITE + '/v2/gamehistory.php');
			const id = Math.floor(Number(before));
			if (id > 0) url.searchParams.set('before', String(id));
			const { status, text } = await send(url.href);
			return gameHistoryBody(text, status);
		},

		// POST /v2/app/daily.php: claims today's daily reward. Its status
		// comes with the dashboard ("daily").
		claimDailyReward() {
			return withToken(async (csrf) => {
				const { status, text } = await sendNative('daily.php', null, { method: 'POST', form: [['csrf', csrf]] });
				try {
					return dailyClaimBody(text, status);
				} catch (err) {
					if (err.code === 'signed_out') onSignedOut();
					throw err;
				}
			});
		},

		// Direct messages, from /v2/app/messages.php: the inbox, and one
		// conversation (the newest page, the one before message `before`, or
		// only what is newer than `after`).
		// The first inbox of a launch hands this computer's key over too (once a launch keeps it
		// fresh on the site), so friends can seal for it before anything encrypted arrives.
		// before: the last page's `next`, for the conversations after it.
		conversations: async ({ before } = {}) => {
			if (!deviceKey && dmKeys) keyOrNull();
			return revealInbox(await messagesGet(messageId(before) ? { before: messageId(before) } : {}));
		},

		// since: the last answer's `now`, so a poll also hands back what was edited or deleted.
		// around: the page with that message in the middle (a search result, a quoted message).
		// peek: walked back to search it, not opened, so one taken out of the inbox stays out.
		// keep: handed a copy of the answer before it is opened, to keep on this computer (lib/dmcache.js).
		async thread(id, { before, after, since, around, peek, keep } = {}) {
			const raw = playerField(id);
			const body = await messagesGet({ with: raw, before: messageId(before) || undefined, after: messageId(after) || undefined,
				since: messageId(since) || undefined, around: messageId(around) || undefined, peek: peek ? 1 : undefined });
			if (typeof keep === 'function') {
				try { keep(JSON.parse(JSON.stringify(body))); } catch (err) { /* only a copy */ }
			}
			return revealThread(body, raw);
		},

		// A page kept on this computer (lib/dmcache.js), opened as an answer would be. Leaves the
		// conversation's devices and encryption as the site last said: a kept copy may be old.
		async revealCached(id, body) {
			const raw = playerField(id);
			const out = JSON.parse(JSON.stringify(body));
			const list = Array.isArray(out.messages) ? out.messages : [];
			const key = hasCipher(list) ? await keyOrNull() : null;
			for (const m of list) await reveal(m, key, raw);
			out.known_devices = await knownDevices(raw, conversationKeys.get(raw));
			return out;
		},

		// Messages holding every word of text, newest first, from the site: only what it can read.
		// id: only the conversation with that player. before: the last page's `next`. Its `encrypted`
		// says which conversations to search on this computer (lib/dmsearch.js).
		async searchMessages(text, { id, before } = {}) {
			const q = dme2ee.tidy(text);
			if (!q) throw new ApiError('invalid', 'Type something to search for.');
			const body = await messagesGet({ search: q, with: id ? playerField(id) : undefined, before: messageId(before) || undefined });
			for (const r of Array.isArray(body.results) ? body.results : []) {
				if (r && r.message) await reveal(r.message, null, rawPlayerId(r.with && r.with.id));
			}
			return body;
		},

		// The signed-in account's id, from a copy kept on this computer: so its message key opens
		// without asking the site who is signed in (offline).
		knowAccount(id) {
			if (!accountIdPromise && id) accountIdPromise = Promise.resolve(String(id));
		},

		// The nonce is the screen's id for this message, kept across its
		// retries so the site stores it once; without one, one is made.
		// replyTo: the message it answers.
		async sendMessage(id, text, nonce, replyTo) {
			const body = messageText(text);
			if (!body || !dme2ee.visible(body)) throw new ApiError('empty', MESSAGE_REASONS.empty);
			if (dme2ee.length(body) > MESSAGE_MAX) throw new ApiError('too_long', 'That message is too long. Keep it under ' + MESSAGE_MAX.toLocaleString('en-US') + ' characters.');
			const to = playerField(id);
			const n = isMessageNonce(nonce) ? nonce : crypto.randomBytes(16).toString('hex');
			const fields = [['action', 'send'], ['to', to], ['nonce', n]];
			if (messageId(replyTo)) fields.push(['reply_to', messageId(replyTo)]);
			const { reply } = await wordsPost(to, body, fields, false, n);
			if (reply.message && typeof reply.message.cipher === 'string') {
				opened.set(openedKey(reply.message.cipher, contextOf(reply.message, to)), { text: body, sealed: false });
				await reveal(reply.message, null, to);
			}
			return reply;
		},

		// Within a minute of sending it (the site says until when: editable_until). encrypted: the
		// message was, so the edit is too.
		// nonce: the message's own (the site hands it out with each), which the edit is bound to.
		async editMessage(id, message, text, encrypted = false, nonce = '') {
			const n = messageId(message);
			if (!n) throw new ApiError('invalid');
			const body = messageText(text);
			if (!body || !dme2ee.visible(body)) throw new ApiError('empty', MESSAGE_REASONS.empty);
			const raw = playerField(id);
			const bound = isMessageNonce(nonce) ? nonce : '';
			const { reply } = await wordsPost(raw, body, [['action', 'edit'], ['message', n]], encrypted === true, bound);
			if (reply.message && typeof reply.message.cipher === 'string') {
				opened.set(openedKey(reply.message.cipher, contextOf(reply.message, raw)), { text: body, sealed: false });
				await reveal(reply.message, null, raw);
			}
			return reply;
		},

		// One of REACTIONS on a message, or '' to take this player's off.
		// id: the player the conversation is with, which an encrypted message is bound to.
		async reactMessage(message, emoji, id) {
			const n = messageId(message);
			const e = String(emoji || '');
			if (!n || (e && !REACTIONS.includes(e))) throw new ApiError('invalid');
			const reply = await messagesPost([['action', 'react'], ['message', n], ['emoji', e]]);
			if (reply.message) await reveal(reply.message, await keyOrNull(), id == null ? null : playerField(id));
			return reply;
		},

		// That this player is typing to them, or (on false) stopped.
		typingMessage: (id, on) => messagesPost([['action', 'typing'], ['with', playerField(id)], ['on', on ? '1' : '0']]),

		// id: the player the conversation is with, so the message comes out of this computer's search too.
		async deleteMessage(message, id) {
			const n = messageId(message);
			if (!n) throw new ApiError('invalid');
			const reply = await messagesPost([['action', 'delete'], ['message', n]]);
			if (reply.message) await reveal(reply.message, null, rawPlayerId(id));
			return reply;
		},

		// What this player shares while messaging: read_receipts and typing (true, false, or left out).
		async messageSettings({ readReceipts, typing } = {}) {
			const fields = [['action', 'settings']];
			if (typeof readReceipts === 'boolean') fields.push(['read_receipts', readReceipts ? '1' : '0']);
			if (typeof typing === 'boolean') fields.push(['typing', typing ? '1' : '0']);
			return messagesPost(fields);
		},

		// Signing out and forgetting this computer: the site stops sealing messages for its key, and
		// the key (and any retired ones) is deleted here, so nothing sent after can be read here.
		async forgetMessageKey() {
			let account = deviceAccount;
			if (!account) {
				try { account = await accountId(); } catch (err) { account = null; }
			}
			let device = deviceId;
			if (!device && deviceKey) {
				try { device = (await deviceKey).device; } catch (err) { device = null; }
			}
			if (!device && dmKeys && account) {
				const kept = dmKeys.load(account);
				device = kept ? kept.device : null;
			}
			if (device) await messagesPost([['action', 'forget_key'], ['device', device]]).catch(() => {});
			if (dmKeys && dmKeys.forget && account) dmKeys.forget(account);
			deviceKey = null;
			deviceId = null;
			oldKeys = null;
			return { forgotten: true };
		},

		// End-to-end encryption on or off, for both of them. This computer's key goes first, so
		// there is one to seal for.
		async setEncrypted(id, on) {
			const raw = playerField(id);
			await ownKey();
			const reply = await messagesPost([['action', 'e2ee'], ['with', raw], ['on', on ? '1' : '0']]);
			if (reply.keys) conversationKeys.set(raw, reply.keys);
			if (reply.e2ee) conversationE2ee.set(raw, !!reply.e2ee.on);
			delete reply.keys;
			return reply;
		},

		// Once a conversation is encrypted, one batch of what was sent before as plain text, sealed
		// here as it was sent (by whom, to whom, under its nonce) for every device of both, and
		// handed back: the site takes each only if it commits to the words it has. after: past the
		// ones it wouldn't take. Answers { plain_left, after, done }; the screen asks again until done.
		async sealHistory(id, after = 0) {
			const raw = playerField(id);
			const key = await ownKey();
			const batch = await messagesGet({ with: raw, plain: 1, after: messageId(after) || 0 });
			const plain = Array.isArray(batch.plain) ? batch.plain : [];
			let left = Math.max(0, Number(batch.plain_left) || 0);
			if (batch.keys) conversationKeys.set(raw, batch.keys);
			if (batch.e2ee) conversationE2ee.set(raw, !!batch.e2ee.on);
			if (!me || !plain.length || !(batch.e2ee && batch.e2ee.on)) return { plain_left: left, after: messageId(after) || 0, done: true };
			const keys = batch.keys || conversationKeys.get(raw) || {};
			const all = [].concat(keys.mine || [], keys.theirs || [], [{ device: key.device, key: key.publicKey }]);
			const items = [];
			for (const m of plain) {
				const ctx = contextOf(m, raw);
				try {
					const cipher = await dme2ee.seal(m.text, all, { from: key, sender: ctx.sender, recipient: ctx.recipient, nonce: ctx.nonce });
					const o = await dme2ee.opening(cipher, key, ctx);
					opened.set(openedKey(cipher, ctx), { text: o.text, sealed: false, words: o.words, franking: o.franking });
					items.push({ id: m.id, cipher, franking: o.franking || '' });
				} catch (err) { /* left in plain text; the next batch goes on past it */ }
			}
			const last = messageId(plain[plain.length - 1].id) || 0;
			if (!items.length) return { plain_left: left, after: last, done: false };
			const done = await messagesPost([['action', 'seal_history'], ['with', raw], ['items', JSON.stringify(items)]]);
			if (done.keys) conversationKeys.set(raw, done.keys);
			left = Math.max(0, Number(done.plain_left) || 0);
			// A device of theirs appeared: sealed again for it next time. Anything else refused: past it.
			const again = Object.values(done.refused || {}).includes('keys_changed');
			return { plain_left: left, after: again ? messageId(after) || 0 : last, done: left === 0 };
		},

		// --- Encrypted history on a new device -------------------------------------------------

		// This account's Message Recovery: { available, set, attempts_left, created }.
		async recoveryState() {
			await ownKey();
			const body = await messagesGet({ recovery: 1 });
			const r = body.recovery || {};
			return { available: !!r.available, set: !!r.set, attempts_left: Number.isInteger(r.attempts_left) ? r.attempts_left : null, created: r.created || null };
		},

		// Message Recovery on (or a new PIN): a new recovery key, its private half sealed under the
		// PIN, handed to the site. Then historyStep() backs up what this computer can read.
		async setUpRecovery(pin) {
			if (!dme2ee.pin(pin)) throw new ApiError('invalid', 'Use ' + dme2ee.PIN_MIN + ' or more digits.');
			const key = await ownKey();
			const made = await dme2ee.newRecovery(pin);
			await messagesPost([['action', 'recovery_set'], ...Object.entries(made.request).map(([k, v]) => [k, String(v)])]);
			ownRecovery.add(made.key.device);
			historyJob = { granter: key, target: { device: made.key.device, key: made.key.publicKey }, pair: null, after: 0, granted: 0, unopenable: 0 };
			return { ready: true };
		},

		async recoveryOff() {
			return messagesPost([['action', 'recovery_off']]);
		},

		// The recovery key back, with the PIN: one of the site's tries. Then historyStep() unlocks
		// this computer's history with it.
		async openRecovery(pin) {
			if (!dme2ee.pin(pin)) throw new ApiError('invalid', 'Your PIN is ' + dme2ee.PIN_MIN + ' or more digits.');
			const key = await ownKey();
			const state = (await messagesGet({ recovery: 1 })).recovery || {};
			if (!state.set) throw new ApiError('not_found', "Message Recovery isn't on for your account.");
			const asked = await dme2ee.recoveryAuth(pin, state.salt, state.iterations);
			const answer = await messagesPost([['action', 'recovery_open'], ['auth', asked.auth]]);
			let recovery;
			try {
				recovery = await dme2ee.openRecovery(answer, asked.wrap);
			} catch (err) {
				throw new ApiError('invalid', "Your message backup couldn't be opened.");
			}
			historyJob = { granter: recovery, target: { device: key.device, key: key.publicKey }, pair: null, after: 0, granted: 0, unopenable: 0 };
			return { ready: true };
		},

		// This computer asks for its history: a code to type on another device of the player's.
		async pairRequest() {
			const key = await ownKey();
			const code = dme2ee.newPairCode();
			await messagesPost([['action', 'register_key'], ['public_key', key.publicKey], ['label', DEVICE_LABEL]]);
			const reply = await messagesPost([['action', 'pair_request'], ['device', key.device], ['tag', await dme2ee.pairTag(code, key.publicKey)]]);
			return { code: dme2ee.formatPairCode(code), link: dme2ee.pairLink(code, SITE), seconds: Number(reply.pair_seconds) || 900 };
		},

		// Where this computer's ask is: 'waiting', 'done', 'expired' or 'none'.
		async pairState() {
			await ownKey();
			const body = await messagesGet({ pairing: 1 });
			return { state: typeof body.state === 'string' ? body.state : 'none' };
		},

		async pairCancel() {
			const key = await ownKey();
			return messagesPost([['action', 'pair_cancel'], ['device', key.device]]);
		},

		// The device showing the code the player typed, which historyStep() then sends this
		// computer's history to. The code proves the key is that device's, not one the site made.
		async pairFind(typed) {
			const code = dme2ee.pairCodeFrom(typed);
			if (!code) throw new ApiError('invalid', 'The code is 10 letters and numbers.');
			const key = await ownKey();
			const body = await messagesGet({ pairing: 1 });
			const asks = (Array.isArray(body.pairing) ? body.pairing : []).filter((a) => a && a.device !== key.device);
			const match = await dme2ee.pairMatch(code, asks);
			if (!match) throw new ApiError('not_found', 'No device is waiting with that code. Check it, or start again on the new device.');
			historyJob = { granter: key, target: { device: match.device, key: match.key }, pair: match.device, after: 0, granted: 0, unopenable: 0 };
			return { label: typeof match.label === 'string' ? match.label : '' };
		},

		// One batch of the history job: what the granter opens and the target doesn't, sealed for
		// it. Answers { granted, unopenable, done, received }; the screen asks again until done.
		// received: this computer got its history, so what it kept sealed is to be fetched again.
		async historyStep() {
			const job = historyJob;
			if (!job) return { granted: 0, unopenable: 0, done: true, received: false };
			const todo = await messagesGet({ grants: 1, for: job.target.device, from: job.granter.device, after: job.after });
			job.unopenable += Number(todo.unopenable) || 0;
			const items = [];
			for (const it of Array.isArray(todo.items) ? todo.items : []) {
				try { items.push({ id: it.id, grant: await dme2ee.grant(it.cipher, job.granter, job.target) }); } catch (err) { job.unopenable++; }
			}
			if (items.length) {
				const reply = await messagesPost([['action', 'grant'], ['for', job.target.device], ['items', JSON.stringify(items)]]);
				job.granted += Array.isArray(reply.granted) ? reply.granted.length : 0;
			}
			const next = messageId(todo.next) || 0;
			const done = !!todo.done || next <= job.after;
			job.after = next;
			if (!done) return { granted: job.granted, unopenable: job.unopenable, done: false, received: false };
			historyJob = null;
			if (job.pair) await messagesPost([['action', 'pair_done'], ['device', job.pair]]).catch(() => {});
			const received = job.target.device === deviceId;
			// What couldn't be opened before can be now: opened again when shown.
			if (received) opened.clear();
			return { granted: job.granted, unopenable: job.unopenable, done: true, received };
		},

		cancelHistory() {
			historyJob = null;
			return { cancelled: true };
		},

		// Another device sent this computer its history: what couldn't be opened is opened again when shown.
		historyReceived() {
			opened.clear();
			return { ready: true };
		},

		// Registers this computer's key with the site, as signing in does.
		prepareMessages: () => ownKey().then(() => ({ ready: true })),

		// Marks what they sent up to message upTo (all of it without one) read.
		async readMessages(id, upTo) {
			const fields = [['action', 'read'], ['with', playerField(id)]];
			if (messageId(upTo)) fields.push(['up_to', messageId(upTo)]);
			return messagesPost(fields);
		},

		blockPlayer: async (id, block) => messagesPost([['action', block ? 'block' : 'unblock'], ['with', playerField(id)]]),

		// The conversation's notifications, for this player only: for seconds, 'forever', or 0 to unmute.
		muteConversation: async (id, length) => messagesPost([['action', 'mute'], ['with', playerField(id)],
			['for', length === 'forever' ? 'forever' : String(Math.max(0, Math.floor(Number(length) || 0)))]]),

		// Out of this player's inbox until a newer message or it is opened again; deleteMine also
		// deletes everything they sent in it, for both of them.
		hideConversation: async (id, deleteMine) => messagesPost([['action', 'hide'], ['with', playerField(id)], ['delete', deleteMine ? '1' : '0']]),

		// text: the message as this computer opened it, since the site can't read it; for a v3 one,
		// the words exactly as sealed and the franking key, so the site can check them.
		async reportMessage(id, reason, note, text = '') {
			const n = messageId(id);
			if (!n) throw new ApiError('invalid');
			const why = ['spam', 'harassment', 'inappropriate', 'other'].includes(reason) ? reason : 'other';
			const sealed = franked.get(n);
			return messagesPost([['action', 'report'], ['message', n], ['reason', why], ['note', codePoints(messageText(note), 500)],
				['text', sealed ? sealed.words : codePoints(messageText(text), MESSAGE_MAX)], ['franking', sealed ? sealed.franking : '']]);
		},

		restoreSavePoint(id) {
			const n = Math.floor(Number(id));
			if (!(n > 0)) return Promise.reject(new ApiError('invalid'));
			return withToken(async (csrf) => {
				const { status, text } = await send(SITE + '/v2/gamehistory.php', {
					method: 'POST', form: [['id', n], ['csrf', csrf]]
				});
				return gameHistoryBody(text, status);
			});
		},

		// One announcement, the request the site's Updates page makes. Public,
		// so it goes without the session's cookies.
		async announcement({ page = 0, id = null, fresh = false } = {}) {
			const url = new URL(API + '/v1/updates.php');
			url.searchParams.set('v', '1');
			url.searchParams.set('page', String(Math.max(0, Math.floor(Number(page) || 0))));
			if (id && /^[A-Za-z0-9_-]{1,32}$/.test(String(id))) url.searchParams.set('post', String(id));
			if (fresh) url.searchParams.set('sc', String(Date.now()));
			const { status, text } = await send(url.href, { credentials: 'omit' });
			if (status !== 200) throw unavailable('HTTP ' + status);
			const reply = parseJson(text);
			if (!reply || typeof reply !== 'object') throw unavailable('unexpected reply');
			return reply;
		},

		// POST /v2/app/signin.php: signs this session in with the code a
		// sign-in in the browser came back with, and the verifier of the
		// request it was for. The site sets the signed-in session's cookies.
		async redeemSignIn(code, verifier) {
			const { status, text } = await sendNative('signin.php', null, {
				method: 'POST', form: [['code', code], ['verifier', verifier]]
			});
			if (status === 429) throw new ApiError('rate_limited', "That's a lot of tries. Wait a minute and try again.");
			const reply = parseJson(text);
			if (!reply || typeof reply.ok !== 'boolean') throw new ApiError('server', 'Something went wrong on our end (HTTP ' + status + '). Try again!');
			if (!reply.ok) {
				const reason = String(reply.reason || '');
				const messages = {
					expired: 'That sign-in took too long or was already used. Try again.',
					deactivated: "That account was deleted. Contact us if you'd like it back.",
					unavailable: 'Accounts are switched off right now. Try again later.'
				};
				throw new ApiError(reason === 'expired' ? 'expired' : 'server',
					messages[reason] || 'Something went wrong on our end (' + (reason || status) + '). Try again!');
			}
			token = null;
			return reply;
		},

		// Does the site still consider this session signed in? null when it
		// could not be asked.
		async isSignedIn() {
			try {
				const { status, text } = await send(SITE + '/v2/getdata.php?type=session');
				if (status !== 200) return null;
				const body = text.trim();
				if (body === '1') return true;
				if (body === 'no_session') return false;
				return null;
			} catch (err) {
				return null;
			}
		},

		async ping() {
			try {
				const { status, text } = await send(SITE + '/v2/ping.php?usingnativeapp=1&_=' + Date.now(), { timeout: 8000 });
				const ok = status >= 200 && status < 300;
				return { ok, status, pong: ok && text.trim().slice(0, 64) === 'Pong!' };
			} catch (err) {
				return { ok: false, status: 0, pong: false };
			}
		},

		// Ends the session on the site. Whatever the answer, the app forgets
		// it too (main.js clears the cookies).
		async signOut() {
			token = null;
			try {
				const { status } = await send(SITE + '/v2/auth/logout.php', { timeout: 8000 });
				return status > 0 && status < 500;
			} catch (err) {
				return false;
			}
		},

		// Signed out, or another account in: its token, key and conversations go.
		forgetToken() {
			token = null;
			deviceKey = null;
			deviceAccount = null;
			deviceId = null;
			oldKeys = null;
			me = null;
			accountIdPromise = null;
			conversationKeys.clear();
			conversationE2ee.clear();
			opened.clear();
			franked.clear();
		},
		get hasToken() { return !!token; },
		// Which address of the native API is in use (the old one only against a
		// site from before the move).
		get nativeApi() { return now() < oldApiUntil ? OLD_NATIVE_API : NATIVE_API; }
	};
}

module.exports = {
	SITE, API, NATIVE_API, OLD_NATIVE_API, OLD_API_RECHECK, MESSAGE_MAX, ApiError, createApi,
	formBody, stripTags, rawPlayerId, isPlayerId, searchTerm, bioLine, isStaleToken, isNativeReply, nativeBody, gameHistoryBody, dailyClaimBody,
	messageText, isMessageNonce, messagesBody
};
