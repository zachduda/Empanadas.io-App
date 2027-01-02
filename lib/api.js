'use strict';

const crypto = require('crypto');
const dme2ee = require('./dme2ee');

// The desktop app's native requests to empanadas.io, via the site's JSON API for native apps (/v2/app/*, shared with the iOS app, see ios/Empanadas/Core/AccountAPI.swift).
// Answers are always JSON, errors included: { "ok": true, "api": 1, ... } or { "ok": false, "api": 1, "reason": "no_session" }.
// Main process only: pages never see a cookie or token. fetch(url, init) is injected and must return a WHATWG Response.

const SITE = 'https://empanadas.io';
const API = 'https://api.empanadas.io';

const NATIVE_API = '/v2/app/';
const OLD_NATIVE_API = '/v2/ios/';
// How long the old address is used before the new one is retried.
const OLD_API_RECHECK = 60 * 60 * 1000;

const TIMEOUT = 15 * 1000;
const MAX_BODY = 4 * 1024 * 1024;
const PHOTO_TIMEOUT = 60 * 1000;
const OPENED_KEPT = 5000;
// Kept in memory once opened.
const OPEN_PHOTOS = 20;

const MESSAGES = {
	signed_out: "You've been signed out.",
	needs_captcha: 'Please complete a quick check on the website first.',
	confirm_identity: "Confirm it's you in the window that opened, then choose Delete Account again.",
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

function multipartBody(form, file, boundary) {
	const parts = (form || []).map(([name, value]) => Buffer.from('--' + boundary + '\r\nContent-Disposition: form-data; name="' + name + '"\r\n\r\n' + value + '\r\n'));
	return Buffer.concat([...parts,
		Buffer.from('--' + boundary + '\r\nContent-Disposition: form-data; name="' + file.name + '"; filename="' + file.name + '"\r\nContent-Type: application/octet-stream\r\n\r\n'),
		file.bytes, Buffer.from('\r\n--' + boundary + '--\r\n')]);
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

// account_edit.php takes the 32 hex digit form without dashes.
function rawPlayerId(id) {
	if (typeof id !== 'string') return null;
	const raw = id.replace(/-/g, '').toLowerCase();
	return /^[0-9a-f]{32}$/.test(raw) ? raw : null;
}

function isPlayerId(id) {
	return rawPlayerId(id) !== null && /^[0-9a-fA-F-]{32,36}$/.test(id);
}

// The site takes 2 to 16 characters (iosSearchTerm()).
function searchTerm(text) {
	const term = String(text || '').replace(/\s+/g, ' ').trim();
	return term.length >= 2 && term.length <= 16 ? term : null;
}

// One line, at most the 200 characters the site keeps.
function bioLine(text) {
	return codePoints(String(text || '').split(/\r\n|\r|\n/).join(' ').replace(/\s+/g, ' ').trim(), 200);
}

function isStaleToken(reason) {
	return reason === 'csrf' || String(reason || '').startsWith('Your request has expired or was invalid');
}

function isMatchId(id) {
	return typeof id === 'string' && /^[A-Za-z0-9]{16}$/.test(id);
}

function isNativeReply(text) {
	const reply = parseJson(text);
	return !!reply && typeof reply === 'object' && typeof reply.ok === 'boolean';
}

function nativeBody(text, status) {
	const reply = parseJson(text);
	if (!reply || typeof reply !== 'object' || typeof reply.ok !== 'boolean') {
		if (status === 429) throw new ApiError('rate_limited');
		if (status >= 500 && status <= 599) throw serverError(status);
		throw unavailable('HTTP ' + status);
	}
	if (reply.ok) return reply;
	if (reply.reason === 'no_session') throw new ApiError('signed_out');
	if (status === 429 || reply.reason === 'rate_limited') throw new ApiError('rate_limited');
	if (reply.reason === 'invalid_search') throw new ApiError('invalid', 'Search for 2 to 16 letters or numbers.');
	throw unavailable(reply.reason || 'HTTP ' + status);
}

// A day already claimed (website, another device) is not an error: it pays nothing and returns the reward as it stands.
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

// A reward already claimed (website, another device) or taken back is not an error: it gives nothing.
function rewardClaimBody(text, status) {
	const reply = parseJson(text);
	const reason = reply && typeof reply === 'object' ? reply.reason : null;
	if (reason === 'csrf') throw new ApiError('stale_token');
	if (reason === 'review') throw new ApiError('server', "This is a demo account for App Review, so rewards aren't saved.");
	if (reason === 'claimed' || reason === 'gone') return { claimed: false, reason, peppers: null };
	const body = nativeBody(text, status);
	return { claimed: true, reason: null, peppers: Number.isFinite(body.peppers) ? body.peppers : null };
}

// What each refusal of /v2/app/messages.php means; the error's code is the site's reason.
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
	not_editable: "Messages with a photo can't be changed, only deleted.",
	photo_limit: "You've sent a lot of photos today. Try again tomorrow.",
	photos_full: "There's no room for more of your photos. Deleting some you've sent makes room after 30 days.",
	photos_off: "Photos can't be sent right now.",
	photo_gone: "That photo couldn't be sent. Try again.",
	too_large: "That photo is too large to send.",
	bad_photo: "That picture couldn't be opened.",
	wrong_pin: "That's not your Backup PIN.",
	locked: 'That was the last try, so your message backup was deleted.',
	recovery_unavailable: "Message Backup isn't available right now.",
	wrong_key: "That passkey doesn't match. Try another, or use your Backup PIN.",
	not_passkey: "That passkey isn't on your account. Add it on your account page first.",
	last_copy: 'This is the only way left to restore your messages. Turn on your Backup PIN first, or turn off Message Backup.',
	no_other_copy: 'Add a passkey first, so something still restores your messages.',
	left: 'You left this group.',
	removed: 'You were removed from this group.',
	alone: 'Nobody else is in this group. Add someone to write here.',
	not_owner: "Only the group's owner can remove people.",
	too_few: 'Pick two or more friends.',
	group_full: 'That is more people than a group can have.',
	groups_full: 'Someone you picked is in as many groups as anyone can be.',
	left_recently: 'They left this group less than a day ago. Try again tomorrow.',
	was_removed: "Only the group's owner can add them back."
};

// As those, said of a group.
const GROUP_REASONS = {
	no_keys: 'Nobody else in this group has a device set up for encrypted messages yet. They need to open Messages on the website or an updated app.',
	keys_changed: "Someone's devices changed. Try again."
};

const PASSKEY_REASONS = {
	cancelled: 'Cancelled.',
	no_prf: "That passkey can't lock or unlock Message Backup. Try one saved in iCloud Keychain, Google Password Manager or 1Password.",
	no_account_passkeys: 'Your account has no passkeys yet. Add one on your account page first.',
	pin_locked: 'Your PIN is locked after too many wrong tries. Use a passkey or another device.',
	handoff_expired: "Your browser didn't finish in time. Try again.",
	no_passkeys: "Your Message Backup has no passkeys yet.",
	no_cloud: "Your Message Backup isn't in iCloud Keychain on this Mac.",
	not_synced: "That passkey is saved only on this device, so it couldn't restore your messages on a new one."
};

function passkeyLinkParts(link) {
	if (typeof link !== 'string' || link.length > 2048) return null;
	let url;
	try { url = new URL(link); } catch (err) { return null; }
	if (url.protocol !== 'empanadas-io:' || url.hostname.toLowerCase() !== 'passkey') return null;
	const t = url.searchParams.get('t') || '', e = url.searchParams.get('e') || '', c = url.searchParams.get('c') || '';
	if (!/^[A-Za-z0-9_-]{43}$/.test(t) || !/^[A-Za-z0-9_-]{87}$/.test(e) || !/^[A-Za-z0-9_-]{40,800}$/.test(c)) return null;
	return { t, e, c };
}

function isPasskeyLink(link) {
	return passkeyLinkParts(link) !== null;
}

// The backup as the screens see it: cloud (also in iCloud Keychain) and passkeys ([{credential, name, created}]) beside the rest.
function recoveryShape(r) {
	r = r && typeof r === 'object' ? r : {};
	return { available: !!r.available, set: !!r.set, attempts_left: Number.isInteger(r.attempts_left) ? r.attempts_left : null, created: r.created || null,
		pin: !!r.set && r.pin !== false, pin_off: !!r.set && r.pin_off === true, cloud: !!r.cloud, device: typeof r.device === 'string' ? r.device : null,
		salt: typeof r.salt === 'string' ? r.salt : null, iterations: Number.isInteger(r.iterations) ? r.iterations : null,
		account_passkeys: (Array.isArray(r.account_passkeys) ? r.account_passkeys : []).filter((id) => typeof id === 'string'),
		passkeys: (Array.isArray(r.passkeys) ? r.passkeys : []).filter((p) => p && typeof p.credential === 'string')
			.map((p) => ({ credential: p.credential, name: typeof p.name === 'string' ? p.name : '', created: Number(p.created) || null })) };
}

const DEVICE_LABEL = process.platform === 'darwin' ? 'Mac app' : process.platform === 'win32' ? 'Windows app' : 'Linux app';

// dmReactions() on the site.
const REACTIONS = ['\u{1F44D}', '\u{2764}\u{FE0F}', '\u{1F602}', '\u{1F62E}', '\u{1F622}', '\u{1F525}'];

const SEALED_TEXT = '\u{1F512} Can\'t be read on this computer';
const DELETED_TEXT = 'Message deleted';
const PHOTO_GONE = "This photo isn't here any more.";
const PHOTO_BROKEN = "This photo can't be shown.";
const PHOTO_LOST = "This photo isn't on this computer any more. Pick it again.";
const PHOTO_NO_KEYS = 'Photos are always encrypted, and they have no device set up for that yet. They need to open Messages on the website or an updated app.';

// The site states it with each answer (max_length).
const MESSAGE_MAX = 1000;

// Counted as the site does, never half an emoji.
const codePoints = (text, n) => Array.from(String(text)).slice(0, n).join('');

function messageText(text) {
	return dme2ee.tidy(text);
}

function isMessageNonce(nonce) {
	return typeof nonce === 'string' && /^[A-Za-z0-9_-]{8,32}$/.test(nonce);
}

function messageId(id) {
	const n = Number(id);
	return Number.isSafeInteger(n) && n > 0 ? n : 0;
}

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
			: (reply.group && GROUP_REASONS[reason]) || MESSAGE_REASONS[reason];
		const error = new ApiError(reason, message);
		// Only a 403 is the site refusing; 'unavailable' from a 5xx (a site from before server_error) is its own trouble.
		error.status = status;
		if (reply.keys) error.keys = reply.keys;
		if (reply.group && typeof reply.group === 'object') error.group = reply.group;
		if (Array.isArray(reply.who)) error.who = reply.who;
		if (reply.e2ee) error.e2ee = reply.e2ee;
		if (reply.sealed) error.sealed = true;
		if (Number.isInteger(reply.attempts_left)) error.attemptsLeft = reply.attempts_left;
		if (Number.isInteger(reply.retry_after) && reply.retry_after > 0) error.retryAfter = reply.retry_after;
		if (reason === 'locked' && reply.kept) {
			error.kept = true;
			error.message = 'Too many wrong PINs, so your PIN no longer opens the backup. A passkey or iCloud Keychain still does.';
		}
		throw error;
	}
	if (status >= 500 && status <= 599) throw serverError(status);
	throw unavailable(reason || 'HTTP ' + status);
}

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

// dmKeys: lib/dmkeys.js's store. deviceBook: remembers each conversation's devices between launches, so a new one can be announced. searchIndex: lib/dmsearch.js's.
// openExternal: opens a site page in the player's browser (the passkey handoff). macPasskeys: lib/macpasskeys.js on a Mac that can ask passkeys and iCloud Keychain itself, else null.
function createApi({ fetch, userAgent = () => '', onSignedOut = () => {}, now = () => Date.now(), dmKeys = null, deviceBook = null, searchIndex = null,
	openExternal = null, macPasskeys = null }) {
	let token = null;
	// Made or read once a launch, and handed to the site (registered: that, once it is on its way).
	let deviceKey = null;
	let registered = null;
	let deviceAccount = null;
	// Every GET of messages.php names it so the site keeps it fresh.
	let deviceId = null;
	let oldKeys = null;
	// As envelopes name players (messages.php's `me`).
	let me = null;
	const conversationKeys = new Map();
	const conversationE2ee = new Map();
	// Groups: one's id goes where a player's would. By it: what its messages are sealed as being for (context), everyone named in it so far (people) with the devices they had, and who is in it now with their keys, as of `tag`.
	const groups = new Map();
	// By message id and edit. The oldest go past a few thousand, and are opened again if needed.
	const opened = new Map();
	const keepOpened = (k, got) => {
		opened.set(k, got);
		if (opened.size > OPENED_KEPT) opened.delete(opened.keys().next().value);
	};
	// By message id, for a report: the words as sealed and the franking key the site checks them with (v3), and what it checks a photo with.
	const franked = new Map();
	// By message id: what opens its photo (dme2ee.opening()), never handed to the screens, and its picture while it is among the last few opened.
	const photos = new Map();
	let openPhotos = [];
	function forgetPhoto(n) {
		if (photos.has(n)) photos.get(n).picture = null;
		photos.delete(n);
	}
	// Photos on their way out, by their message's nonce, until the site has it: { sealed, info, picture, width, height, upload }.
	const outgoing = new Map();
	// Those being sent and sent, so one asked for twice (its conversation opened again meanwhile) goes once.
	const photoSends = new Map();
	let oldApiUntil = 0;
	// Set up this launch: no note about them in conversations.
	const ownRecovery = new Set();
	let historyJob = null;
	// A backup this computer started and hasn't finished, kept with the device book: { device, key }. Never a key the site names.
	const BACKUP_LEFT = 'backup-unfinished';
	const backupLeft = () => (deviceBook && deviceAccount && deviceBook.get(deviceAccount, BACKUP_LEFT)) || null;
	const setBackupLeft = (target) => { if (deviceBook && deviceAccount && (target || backupLeft())) deviceBook.set(deviceAccount, BACKUP_LEFT, target); };
	const backupUnfinished = (r) => { const left = backupLeft(); return !!(left && r && r.set && left.device === r.device); };
	function backupJob(granter, target) {
		setBackupLeft(target);
		return Object.assign(newJob(granter, target, null), { backup: true });
	}
	// restore: the other player whose device asked for this player's copy of their conversation (only its messages, restore_grants).
	const newJob = (granter, target, pair, restore = null) => ({ granter, target, pair, restore, before: 0, walked: 0, total: 0, granted: 0, unopenable: 0 });
	// The ask each conversation's other player made of this one, as the site last said: what restoreStart() sends to.
	const conversationAsks = new Map();

	// binary: `bytes` too. file: { name, bytes }, posted beside the form.
	async function send(url, { method = 'GET', form = null, file = null, credentials = 'include', timeout = TIMEOUT, binary = false } = {}) {
		const headers = { Accept: 'application/json, text/plain, */*' };
		const ua = userAgent();
		if (ua) headers['User-Agent'] = ua;
		const init = { method, headers, cache: 'no-store', redirect: 'follow', credentials };
		if (file) {
			const boundary = 'empanadas-' + crypto.randomBytes(16).toString('hex');
			headers['Content-Type'] = 'multipart/form-data; boundary=' + boundary;
			init.body = multipartBody(form, file, boundary);
		} else if (form) {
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
				const type = (res.headers.get('content-type') || '').split(';')[0].trim().toLowerCase();
				if (binary && res.status === 200 && type === 'application/octet-stream') return { status: 200, text: '', bytes: buffer };
				return { status: res.status, text: buffer.toString('utf8') };
			} finally {
				clearTimeout(timer);
			}
		};

		try {
			return await attempt();
		} catch (err) {
			if (err instanceof ApiError) throw err;
			// Just after launch or waking the connection is often still coming up.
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

	// Falls back to /v2/ios/ for OLD_API_RECHECK after a plain 404 from /v2/app/. Safe for a POST: a path the site lacks changed nothing.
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

	async function change(action, fields, csrf) {
		const { status, text } = await send(SITE + '/v2/account_edit.php', {
			method: 'POST',
			form: [['account_change', action], ...fields, ['csrf', csrf]]
		});
		if (status === 429) throw new ApiError('rate_limited');
		if (status !== 200) throw serverError(status);
		const reply = parseJson(text) || {};
		if (Number(reply.result) === 1) return reply;
		const reason = typeof reply.reason === 'string' ? reply.reason : '';
		if (reason === 'no_session') {
			onSignedOut();
			throw new ApiError('signed_out');
		}
		if (reason === 'needs_captcha') throw new ApiError('needs_captcha');
		if (reply.reauth_required) throw new ApiError('confirm_identity');
		if (isStaleToken(reason)) throw new ApiError('stale_token');
		throw new ApiError('server', stripTags(reason) || undefined);
	}

	// Tower Versus. Only ever at /v2/app/, so never the old address.
	function versusPost(fields) {
		return withToken(async (csrf) => {
			const { status, text } = await send(SITE + NATIVE_API + 'versus.php', { method: 'POST', form: [...fields, ['csrf', csrf]] });
			const reply = parseJson(text);
			if (reply && reply.reason === 'bad_csrf') throw new ApiError('stale_token');
			try {
				return nativeBody(text, status);
			} catch (err) {
				if (err.code === 'signed_out') onSignedOut();
				throw err;
			}
		});
	}

	function playerField(id) {
		const raw = rawPlayerId(id);
		if (!raw) throw new ApiError('invalid', "That player couldn't be found.");
		return raw;
	}

	function playerFields(ids) {
		return (Array.isArray(ids) ? ids : []).map(playerField).join(',');
	}

	async function messagesGet(query) {
		const { status, text } = await sendNative('messages.php', Object.assign(deviceId ? { device: deviceId } : {}, query, { groups: 1 }));
		try {
			const body = messagesBody(text, status);
			remember(body.csrf);
			if (typeof body.me === 'string' && /^[0-9a-f]{32}$/.test(body.me)) me = body.me;
			if (body.device_known === false && deviceKey) {
				registered = null;
				await ownKey().catch(() => {});
			}
			return body;
		} catch (err) {
			if (err.code === 'signed_out') onSignedOut();
			throw err;
		}
	}

	// This computer's key, whether the site has it yet or not: what is kept here opens without a connection.
	async function localKey() {
		const account = await accountId();
		if (deviceKey && deviceAccount === account) return deviceKey;
		deviceAccount = account;
		oldKeys = null;
		registered = null;
		const opening = deviceKey = (async () => {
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
				// dmkeys.js keeps the old key as retired rather than writing over it.
				key = await dme2ee.newDeviceKey(true);
				if (dmKeys) dmKeys.save(account, { jwk: await dme2ee.exportPrivate(key.privateKey), publicKey: key.publicKey, device: key.device });
			}
			if (deviceKey === opening) deviceId = key.device;
			return key;
		})();
		opening.catch(() => { if (deviceKey === opening) deviceKey = null; });
		return opening;
	}

	const register = (key) => messagesPost([['action', 'register_key'], ['public_key', key.publicKey], ['label', DEVICE_LABEL]]);

	// The site has it too, so messages are sealed for it.
	async function ownKey() {
		const key = await localKey();
		if (!registered) {
			const asked = registered = register(key);
			asked.catch(() => { if (registered === asked) registered = null; });
		}
		await registered;
		return key;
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

	// shape: the site's `group`. members and keys are left out while they are as they were (tag), and then put back in it.
	async function noteGroup(raw, shape) {
		if (!raw || !shape || typeof shape !== 'object') return null;
		if (!groups.has(raw)) {
			const context = await dme2ee.groupContext(raw);
			if (!groups.has(raw)) groups.set(raw, { context, people: new Map(), devices: new Map(), members: null, keys: null, tag: null });
		}
		const g = groups.get(raw);
		const list = (v) => (Array.isArray(v) ? v : []);
		const had = (who, ids) => { if (who) g.devices.set(who, [...new Set((g.devices.get(who) || []).concat(ids.filter((d) => typeof d === 'string' && d)))]); };
		for (const p of list(shape.members).concat(list(shape.people))) if (p && rawPlayerId(p.id)) g.people.set(rawPlayerId(p.id), String(p.username || ''));
		for (const p of list(shape.people)) if (p) had(rawPlayerId(p.id), list(p.devices));
		if (typeof shape.tag === 'string') {
			// Not members alone: put back below, they come through here again.
			if (shape.keys && typeof shape.keys === 'object') {
				g.members = list(shape.members);
				g.keys = new Map(Object.entries(shape.keys).map(([who, keys]) => [rawPlayerId(who), list(keys)]).filter(([who]) => who));
				g.tag = shape.tag;
				for (const [who, keys] of g.keys) had(who, keys.map((k) => k && k.device));
			} else if (g.members) shape.members = g.members;
		}
		return g;
	}
	const groupKeys = (g) => {
		const all = g.keys ? [...g.keys] : [];
		return { mine: all.filter(([who]) => who === me).flatMap(([, keys]) => keys), theirs: all.filter(([who]) => who !== me).flatMap(([, keys]) => keys) };
	};
	// An answer about a group itself. Its keys stay here.
	async function groupReply(reply) {
		await noteGroup(rawPlayerId(reply.with && reply.with.id), reply.group);
		if (reply.group) delete reply.group.keys;
		return reply;
	}
	const groupNames = (raw) => (groups.has(raw) ? Object.fromEntries(groups.get(raw).people) : null);

	// Who the site says sent a message to whom, and when: what its envelope must have been sealed as.
	function contextOf(m, playerRaw) {
		const g = groups.get(playerRaw);
		// No sent: nothing from before v3 was in a group.
		if (g) return { sender: m.from_me ? me : rawPlayerId(m.sender) || '', recipient: g.context, nonce: String(m.nonce || ''), sent: 0 };
		return { sender: m.from_me ? me : playerRaw, recipient: m.from_me ? playerRaw : me, nonce: String(m.nonce || ''), sent: m.sent };
	}

	const openedKey = (cipher, ctx) => cipher + '|' + ctx.sender + '|' + ctx.recipient + '|' + ctx.nonce + (dme2ee.takesOld(ctx.sent) ? '|old' : '');

	// The newest message this computer has from each side of a conversation: what the next one sealed here says it follows.
	const newestIn = new Map();
	function follow(playerRaw, m) {
		const both = newestIn.get(playerRaw) || {};
		const side = m.from_me ? 'own' : 'other';
		if (m.id > (both[side] ? both[side].id : 0)) newestIn.set(playerRaw, Object.assign(both, { [side]: { id: m.id, ref: m.ref } }));
	}
	function stampFor(playerRaw) {
		const { own, other } = newestIn.get(playerRaw) || {};
		return { time: Math.floor(Date.now() / 1000), own: own ? own.ref : 0, other: other ? other.ref : 0 };
	}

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

	// playerRaw: the other player, which with from_me and the nonce is what a v2 envelope must say it is. passing: only read for the search index, so not remembered.
	async function reveal(m, key, playerRaw, passing = false) {
		if (!m || typeof m !== 'object') return m;
		// Said here, never by the site.
		for (const said of ['encrypted', 'sealed', 'sealer', 'granter', 'late', 'photo', 'stamp', 'ref']) delete m[said];
		if (messageId(m.id) && m.nonce && !m.kind && me && playerRaw) {
			m.ref = await dme2ee.reference(contextOf(m, playerRaw));
			follow(playerRaw, m);
		}
		if (m.deleted) {
			m.text = DELETED_TEXT;
			forgetPhoto(messageId(m.id));
			if (searchIndex && deviceAccount && messageId(m.id)) searchIndex.remove(deviceAccount, playerRaw, messageId(m.id));
		} else if (typeof m.cipher === 'string') {
			// Keyed by envelope and what it is said to be: an edit is a new envelope, and one shown as something else is opened again. Without a key yet, unreadable for now rather than remembered.
			const ctx = contextOf(m, playerRaw);
			const k = openedKey(m.cipher, ctx);
			let got = opened.get(k);
			if (!got) {
				got = { text: SEALED_TEXT, sealed: true };
				for (const tryKey of key ? [key].concat(await retiredKeys()) : []) {
					try {
						const o = await dme2ee.opening(m.cipher, tryKey, ctx);
						got = { text: o.text, sealed: false, words: o.words, franking: o.franking, granter: o.granter || '', late: !!o.resealed, photo: o.photo || null, stamp: o.stamp || null };
						break;
					} catch (err) { /* the next key, or sealed */ }
				}
				if (key && !passing) keepOpened(k, got);
			}
			m.text = got.text;
			m.sealed = got.sealed;
			// '' for v1, which doesn't say; Messages checks it against the sender's devices (knownDevices()).
			if (!got.sealed) m.sealer = (await dme2ee.sealedBy(m.cipher)) || '';
			// Opened through a grant: the granting key must be one of this player's.
			if (!got.sealed && got.granter) m.granter = got.granter;
			// A reseal (sent before encryption, sealed later by its sender): its words are as the site had them.
			if (!got.sealed && got.late) m.late = true;
			// When its sender's device says it was sent, and after which messages (ref).
			if (got.stamp) m.stamp = got.stamp;
			if (got.franking && messageId(m.id) && !passing) franked.set(messageId(m.id), { words: got.words, franking: got.franking, photo: got.photo, stamp: got.stamp });
			// Its text stays the words, for screens from before photos.
			if (got.photo) {
				m.photo = Object.assign({ caption: dme2ee.photoCaption(got.text) }, got.photo.broken ? { broken: true } : { width: got.photo.width, height: got.photo.height });
				if (messageId(m.id) && !passing) photos.set(messageId(m.id), got.photo);
			}
			m.encrypted = true;
			if (searchIndex && deviceAccount && messageId(m.id) && (key || opened.has(k))) {
				if (got.sealed) searchIndex.unreadable(deviceAccount, playerRaw, messageId(m.id));
				else searchIndex.add(deviceAccount, playerRaw, { id: messageId(m.id), text: got.text, sent: m.sent, from_me: !!m.from_me, sender: groups.has(playerRaw) && !m.from_me ? rawPlayerId(m.sender) : null });
			}
		}
		delete m.cipher;
		return m;
	}

	// Returns new devices since the last time, by count ({theirs, mine}), or null; and remembers what is seen now.
	function newDevices(playerRaw, keys) {
		if (!deviceBook || !deviceAccount || !keys || !Array.isArray(keys.mine) || !Array.isArray(keys.theirs)) return null;
		const was = deviceBook.get(deviceAccount, playerRaw);
		const now = { theirs: keys.theirs.map((k) => k && k.device), mine: keys.mine.map((k) => k && k.device).filter((d) => d && d !== deviceId) };
		const union = (a, b) => [...new Set([].concat(a || [], b))].slice(-40);
		// Until this computer's own key is known, it would count itself.
		deviceBook.set(deviceAccount, playerRaw, Object.assign({}, was, { theirs: union(was && was.theirs, now.theirs), mine: deviceId ? union(was && was.mine, now.mine) : was && was.mine }));
		if (!was) return null;
		// Only called while encryption is on, so one added while it was off is said once it is on again.
		// A Message Backup key is announced; one this computer set up itself, not.
		const added = (list, seen, recovery) => list.filter((k) => k && !!k.recovery === recovery && k.device !== deviceId
			&& !ownRecovery.has(k.device) && !(seen || []).includes(k.device)).length;
		const mine = deviceId && was.mine;
		const fresh = { theirs: added(keys.theirs, was.theirs, false), mine: mine ? added(keys.mine, was.mine, false) : 0,
			theirsRecovery: added(keys.theirs, was.theirs, true) > 0, mineRecovery: !!mine && added(keys.mine, was.mine, true) > 0 };
		// Yours are said too: one you didn't add can read what you send.
		return fresh.theirs || fresh.theirsRecovery || fresh.mine || fresh.mineRecovery ? fresh : null;
	}

	// As newDevices(), for everyone in a group: { names: whose, theirs, mine, mineRecovery }. Not for someone just added.
	function newGroupDevices(raw, g) {
		if (!deviceBook || !deviceAccount || !g || !g.keys || !me) return null;
		const was = deviceBook.get(deviceAccount, raw);
		const union = (a, b) => [...new Set([].concat(a || [], b))].slice(-40);
		const who = Object.assign({}, was && was.who);
		const names = [];
		for (const [id, keys] of g.keys) {
			if (id === me) continue;
			const now = idsOf(keys);
			if (who[id] && now.some((d) => !who[id].includes(d))) names.push(g.people.get(id) || 'Someone');
			who[id] = union(who[id], now);
		}
		const own = groupKeys(g).mine.filter((k) => k && k.device && k.device !== deviceId);
		deviceBook.set(deviceAccount, raw, Object.assign({}, was, { who, mine: deviceId ? union(was && was.mine, own.map((k) => k.device)) : was && was.mine }));
		if (!was || !was.who) return null;
		const fresh = deviceId && was.mine ? own.filter((k) => !ownRecovery.has(k.device) && !was.mine.includes(k.device)) : [];
		const mine = fresh.filter((k) => !k.recovery).length;
		return names.length || fresh.length ? { names, theirs: names.length, mine, mineRecovery: fresh.length > mine } : null;
	}

	// Conversations this computer has seen encrypted (kept in the device book). Whether one is on is the site's word, so the first plain-text send after it was turned off elsewhere needs the player's say-so (plainOk).
	function wasEncrypted(playerRaw) {
		const book = deviceBook && deviceAccount ? deviceBook.get(deviceAccount, playerRaw) : null;
		return !!(book && book.encrypted);
	}
	function setWasEncrypted(playerRaw, on) {
		if (!deviceBook || !deviceAccount || wasEncrypted(playerRaw) === on) return;
		const next = Object.assign({}, deviceBook.get(deviceAccount, playerRaw));
		if (on) next.encrypted = true;
		else delete next.encrypted;
		deviceBook.set(deviceAccount, playerRaw, next);
	}
	function noteE2ee(playerRaw, on) {
		conversationE2ee.set(playerRaw, !!on);
		if (on) setWasEncrypted(playerRaw, true);
	}

	// The device book goes by account, which a conversation can be opened before.
	async function openBook() {
		if (deviceBook && !deviceAccount) deviceAccount = await accountId().catch(() => null);
	}
	function bookOf(playerRaw) {
		return (deviceBook && deviceAccount && deviceBook.get(deviceAccount, playerRaw)) || {};
	}
	// Friends whose code this player compared here (verifyFriend()): { theirs, mine }, every device and backup messages were sealed for then.
	function setVerified(playerRaw, devices) {
		if (!deviceBook || !deviceAccount) return;
		const next = Object.assign({}, bookOf(playerRaw), { verified: devices });
		if (!devices) delete next.verified;
		deviceBook.set(deviceAccount, playerRaw, next);
	}
	const idsOf = (list) => [...new Set((Array.isArray(list) ? list : []).map((k) => k && k.device).filter((d) => typeof d === 'string' && d))];
	// null: they aren't verified. Else ok, or whose have one that wasn't there then.
	function checkOf(playerRaw) {
		const then = bookOf(playerRaw).verified;
		if (!then || !Array.isArray(then.theirs) || !Array.isArray(then.mine)) return null;
		const keys = conversationKeys.get(playerRaw) || {};
		const theirs = idsOf(keys.theirs).some((d) => !then.theirs.includes(d));
		const mine = idsOf(keys.mine).some((d) => d !== deviceId && !then.mine.includes(d));
		return { ok: !theirs && !mine, theirs, mine };
	}
	// This player's own, let in by them: for every friend they verified.
	function trustOwn(devices) {
		if (!deviceBook || !deviceBook.players || !deviceAccount) return;
		for (const playerRaw of deviceBook.players(deviceAccount)) {
			const { verified } = bookOf(playerRaw);
			if (verified && Array.isArray(verified.mine)) setVerified(playerRaw, Object.assign({}, verified, { mine: [...new Set(verified.mine.concat(devices))] }));
		}
	}
	// What both friends compare, so neither takes the site's word for whose devices read their messages: made of those it lists now, and this computer's.
	async function codeWith(playerRaw) {
		const key = await ownKey();
		const body = await messagesGet({ with: playerRaw, after: Number.MAX_SAFE_INTEGER });
		if (body.keys) conversationKeys.set(playerRaw, body.keys);
		const devices = { theirs: idsOf(body.keys && body.keys.theirs), mine: [...new Set(idsOf(body.keys && body.keys.mine).concat(key.device))] };
		const code = await dme2ee.verifyCode({ player: me, devices: devices.mine }, { player: playerRaw, devices: devices.theirs });
		if (!code) throw new ApiError('no_keys', MESSAGE_REASONS.no_keys);
		return { code, devices };
	}
	// Before anything is sealed for them.
	function needSameDevices(playerRaw) {
		const check = checkOf(playerRaw);
		if (check && !check.ok) throw new ApiError('devices_changed', 'Not sent: a device was added since you verified them.');
	}

	// Registration may have failed or the site forgot it: handed over again so messages are sealed for it.
	const REREGISTER_MS = 10 * 60 * 1000;
	let lastListedRegister = 0;
	async function registerIfForgotten(keys) {
		if (!deviceKey || !keys || !Array.isArray(keys.mine)) return;
		let key;
		try { key = await deviceKey; } catch (err) { return; }
		if (keys.mine.some((k) => k && k.device === key.device)) return;
		if (Date.now() - lastListedRegister < REREGISTER_MS) return;
		lastListedRegister = Date.now();
		try { await register(key); } catch (err) { /* the next answer tries again */ }
	}

	// To open with. The site is told of it beside, which opening doesn't wait for.
	async function keyOrNull() {
		ownKey().catch(() => {});
		try { return await localKey(); } catch (err) { return null; }
	}

	const hasCipher = (list) => list.some((m) => m && typeof m.cipher === 'string');

	// Includes this computer's own and retired keys: a message sealed on any other device could have been made by the site.
	async function knownDevices(playerRaw, keys) {
		const book = deviceBook && deviceAccount ? deviceBook.get(deviceAccount, playerRaw) : null;
		const ids = (list) => (Array.isArray(list) ? list : []).map((k) => (k && typeof k === 'object' ? k.device : k)).filter((d) => typeof d === 'string' && d);
		const own = (deviceId ? [deviceId] : []).concat((await retiredKeys()).map((k) => k.device));
		const g = groups.get(playerRaw);
		if (g) {
			const of = Object.fromEntries(g.devices);
			for (const [who, list] of Object.entries((book && book.who) || {})) of[who] = [...new Set(ids(list).concat(of[who] || []))];
			return { mine: [...new Set(ids(book && book.mine).concat((me && of[me]) || [], own))], theirs: [], of };
		}
		return {
			mine: [...new Set(ids(book && book.mine).concat(ids(keys && keys.mine), own))],
			theirs: [...new Set(ids(book && book.theirs).concat(ids(keys && keys.theirs)))]
		};
	}

	async function readPhoto(n, about, kept) {
		const copy = kept ? await kept.read(n) : null;
		if (copy) {
			try { return Buffer.from(await dme2ee.openPhoto(copy, about)); } catch (err) { /* damaged: the site's instead */ }
		}
		const { status, text, bytes } = await sendNative('messages.php', { photo: n, groups: 1 }, { binary: true, timeout: PHOTO_TIMEOUT });
		if (!bytes) {
			try {
				messagesBody(text, status);
			} catch (err) {
				if (err.code === 'signed_out') onSignedOut();
				throw err.code === 'not_found' ? new ApiError('not_found', PHOTO_GONE) : err;
			}
			throw unavailable('not a photo');
		}
		let picture;
		try { picture = Buffer.from(await dme2ee.openPhoto(bytes, about)); } catch (err) { throw new ApiError('bad_photo', PHOTO_BROKEN); }
		if (kept) await kept.write(n, bytes);
		return picture;
	}

	// For the screens: this app can send photos (sendPhoto()), and whether the other player has a device to open one.
	function sayPhotos(body, keys) {
		if (!body.photos || typeof body.photos !== 'object') return;
		body.photos.here = true;
		if (keys && Array.isArray(keys.theirs)) body.photos.opens = keys.theirs.some((k) => k && !k.recovery);
	}

	async function revealThread(body, playerRaw, passing = false) {
		const key = hasCipher([].concat(body.messages || [], body.changed || [])) ? await keyOrNull() : null;
		await openBook();
		const g = body.group ? await noteGroup(playerRaw, body.group) : null;
		if (g) {
			const keys = groupKeys(g);
			sayPhotos(body, keys);
			if (body.group.state === 'member') await registerIfForgotten(keys);
			const fresh = passing ? null : newGroupDevices(playerRaw, g);
			if (fresh) body.new_devices = fresh;
			delete body.group.keys;
		} else sayPhotos(body, body.keys);
		if (body.keys && !g) {
			conversationKeys.set(playerRaw, body.keys);
			await registerIfForgotten(body.keys);
			// Left for when the conversation is opened, or nobody would be told.
			const fresh = !passing && body.e2ee && body.e2ee.on ? newDevices(playerRaw, body.keys) : null;
			if (fresh) body.new_devices = fresh;
		}
		if (body.e2ee && !g) noteE2ee(playerRaw, body.e2ee.on);
		for (const m of [].concat(body.messages || [], body.changed || [])) await reveal(m, key, playerRaw, passing);
		if (searchIndex && deviceAccount && body.with) searchIndex.person(deviceAccount, playerRaw, body.with, groupNames(playerRaw));
		body.known_devices = await knownDevices(playerRaw, body.keys || conversationKeys.get(playerRaw));
		saySecurity(body, playerRaw);
		delete body.keys;
		withRestoreCodes(body, playerRaw);
		return body;
	}

	// For the screens: whether this computer has seen the conversation encrypted, and checkOf().
	function saySecurity(body, playerRaw) {
		body.was_encrypted = wasEncrypted(playerRaw);
		body.verified = checkOf(playerRaw);
	}

	// Mine with the asking device's code (dme2ee.deviceCode()), to read out; theirs without, so it is typed as read out (restoreStart). The key stays here.
	function withRestoreCodes(body, playerRaw) {
		if (!body || !('restore' in body)) return;
		const r = body.restore && typeof body.restore === 'object' ? body.restore : {};
		const theirs = r.theirs && typeof r.theirs.device === 'string' && typeof r.theirs.key === 'string' ? r.theirs : null;
		const mine = r.mine && typeof r.mine.device === 'string' ? r.mine : null;
		if (theirs) conversationAsks.set(playerRaw, { device: theirs.device, key: theirs.key });
		else conversationAsks.delete(playerRaw);
		body.restore = {
			mine: mine ? { state: String(mine.state || 'waiting'), code: dme2ee.formatDeviceCode(dme2ee.deviceCode(mine.device)),
				progress: { done: Math.max(0, Number(mine.progress && mine.progress.done) || 0), total: Math.max(0, Number(mine.progress && mine.progress.total) || 0) } } : null,
			theirs: theirs ? { device: theirs.device, label: typeof theirs.label === 'string' ? theirs.label : '', created: Number(theirs.created) || null,
				started: !!theirs.started } : null
		};
	}

	// Words said to be theirs but sealed on a device this computer hasn't seen aren't shown in the inbox; the conversation says why.
	async function untracedPreview(last, playerRaw) {
		const book = deviceBook && deviceAccount ? deviceBook.get(deviceAccount, playerRaw) : null;
		if (groups.has(playerRaw)) {
			const sender = rawPlayerId(last.sender);
			if (last.from_me || !book || !book.who || !book.who[sender]) return false;
			const seen = await knownDevices(playerRaw, null);
			return !!(last.granter && !seen.mine.includes(last.granter)) || !(seen.of[sender] || []).includes(last.sealer);
		}
		if (!book || !Array.isArray(book.theirs) || last.from_me) return false;
		const known = await knownDevices(playerRaw, null);
		const either = (d) => known.mine.includes(d) || known.theirs.includes(d);
		if (last.granter && !either(last.granter)) return true;
		return !(last.resealed && !last.late ? either(last.sealer) : known.theirs.includes(last.sealer));
	}

	async function revealInbox(body) {
		const key = hasCipher((Array.isArray(body.conversations) ? body.conversations : []).map((c) => c && c.last)) ? await keyOrNull() : null;
		for (const c of Array.isArray(body.conversations) ? body.conversations : []) {
			if (c && c.group) await noteGroup(rawPlayerId(c.with && c.with.id), c.group);
			const last = c && c.last;
			if (!last) continue;
			if (last.deleted) last.preview = DELETED_TEXT;
			else if (typeof last.cipher === 'string') {
				const playerRaw = rawPlayerId(c.with && c.with.id);
				await reveal(last, key, playerRaw);
				last.preview = last.blocked ? 'Message from someone you blocked' : last.sealed || await untracedPreview(last, playerRaw) ? '\u{1F512} Encrypted message' : String(last.text).replace(/\s+/g, ' ').trim();
				delete last.text;
			}
			delete last.cipher;
		}
		return body;
	}

	// The other player's devices and whether it is encrypted, when it hasn't been opened this launch.
	async function learnAbout(playerRaw) {
		// wasEncrypted() needs the account, which a reply from a notification can come before.
		if (!deviceAccount) deviceAccount = await accountId();
		const known = groups.get(playerRaw);
		if (me && (known ? known.keys : conversationE2ee.has(playerRaw))) return;
		const fresh = await messagesGet({ with: playerRaw, after: Number.MAX_SAFE_INTEGER });
		if (await noteGroup(playerRaw, fresh.group)) return;
		if (fresh.keys) conversationKeys.set(playerRaw, fresh.keys);
		noteE2ee(playerRaw, fresh.e2ee && fresh.e2ee.on);
	}

	// Sealed for both players' devices (and this one) once encrypted, again if the site says it was turned on meanwhile or a device is new. Returns the reply and whether it went sealed.
	// seal: an edit of an encrypted message stays encrypted. nonce: the message's own, which its envelope is bound to. photo: what opens its photo (dme2ee.sealPhoto()'s info). stamp: an edited message's own; a new one's is now.
	async function wordsPost(playerRaw, text, fields, seal = false, nonce = '', plainOk = false, photo = null, stamp = null) {
		await learnAbout(playerRaw);
		const group = groups.get(playerRaw);
		for (let attempt = 0; ; attempt++) {
			const sealed = seal || !!group || conversationE2ee.get(playerRaw);
			let form = [...fields, ['text', text]];
			if (!sealed && !plainOk && wasEncrypted(playerRaw)) throw new ApiError('encryption_off', 'End-to-end encryption was turned off in this conversation.');
			if (sealed) {
				const key = await ownKey();
				const keys = group ? groupKeys(group) : conversationKeys.get(playerRaw);
				needSameDevices(playerRaw);
				const all = [].concat((keys && keys.mine) || [], (keys && keys.theirs) || [], [{ device: key.device, key: key.publicKey }]);
				let cipher;
				try {
					cipher = await dme2ee.seal(text, all, { from: key, sender: me, recipient: group ? group.context : playerRaw, nonce, photo, stamp: stamp || stampFor(playerRaw) });
				} catch (err) {
					if (err.message === 'empty') throw new ApiError('empty', MESSAGE_REASONS.empty);
					throw new ApiError('no_keys', (group ? GROUP_REASONS : MESSAGE_REASONS).no_keys);
				}
				form = [...fields, ['cipher', cipher]];
			}
			try {
				const reply = await messagesPost(form);
				if (!sealed) setWasEncrypted(playerRaw, false);
				return { reply, sealed };
			} catch (err) {
				if (group && err instanceof ApiError && err.group) {
					await noteGroup(playerRaw, err.group);
					if (attempt < 2 && err.code === 'keys_changed') continue;
				}
				const again = err instanceof ApiError && attempt < 2 && err.keys && (err.code === 'keys_changed' || (err.code === 'encryption_required' && err.e2ee));
				if (!again) throw err;
				conversationKeys.set(playerRaw, err.keys);
				if (err.e2ee) noteE2ee(playerRaw, err.e2ee.on);
				if (err.sealed) seal = true;
			}
		}
	}

	/*
	 * A passkey's PRF output: {credential, prf (32 bytes)}. On a Mac that can, the system's own
	 * passkey sheet (lib/macpasskeys.js); anywhere else, or when it can't here, the player's
	 * browser, on a page of the site's. The page seals its answer to a one-time key only this
	 * process holds, and it comes back as an empanadas-io://passkey link
	 * (passkeyLink()). allow: the credentials to offer, or none for any of the account's.
	 */
	let pendingHandoff = null;
	function endHandoff(error, answer) {
		const pending = pendingHandoff;
		if (!pending) return;
		pendingHandoff = null;
		clearTimeout(pending.timer);
		if (error) pending.reject(error); else pending.resolve(answer);
	}
	async function passkeyAnswer(mode, allow) {
		if (macPasskeys && macPasskeys.canAsk()) {
			try {
				return await macPasskeys.ask(allow);
			} catch (err) {
				if (err && (err.code === 'cancelled' || err.code === 'no_prf')) throw new ApiError(err.code, PASSKEY_REASONS[err.code]);
				// Anything else (no entitlement, too old a macOS): the browser.
			}
		}
		if (typeof openExternal !== 'function') throw new ApiError('unavailable', "Passkeys can't be used here.");
		endHandoff(new ApiError('cancelled', PASSKEY_REASONS.cancelled));
		const key = await dme2ee.newHandoffKey();
		const reply = await messagesPost([['action', 'passkey_handoff'], ['mode', mode], ['app_key', key.publicKey]]);
		const ticket = typeof reply.ticket === 'string' && /^[A-Za-z0-9_-]{43}$/.test(reply.ticket) ? reply.ticket : null;
		if (!ticket || typeof reply.url !== 'string' || !reply.url.startsWith('/v2/messages_passkey?')) throw unavailable('passkey handoff');
		const seconds = Math.min(900, Math.max(60, Number(reply.seconds) || 600));
		const answer = new Promise((resolve, reject) => {
			pendingHandoff = { ticket, key, resolve, reject,
				timer: setTimeout(() => endHandoff(new ApiError('handoff_expired', PASSKEY_REASONS.handoff_expired)), seconds * 1000) };
		});
		await openExternal(SITE + reply.url);
		return answer;
	}
	function needNewPin(pin) {
		const said = dme2ee.pin(pin);
		if (!said || said.length < dme2ee.PIN_SUGGESTED) throw new ApiError('invalid', 'Use ' + dme2ee.PIN_SUGGESTED + ' or more digits.');
	}
	async function unlockRecovery(pin, keepRaw, known) {
		if (!dme2ee.pin(pin)) throw new ApiError('invalid', 'Your PIN is ' + dme2ee.PIN_MIN + ' or more digits.');
		const state = known || (await messagesGet({ recovery: 1 })).recovery || {};
		if (!state.set) throw new ApiError('not_found', "Message Backup isn't on for your account.");
		const asked = await dme2ee.recoveryAuth(pin, state.salt, state.iterations);
		const answer = await messagesPost([['action', 'recovery_open'], ['auth', asked.auth]]);
		try {
			return await dme2ee.openRecovery(answer, asked.wrap, keepRaw);
		} catch (err) {
			throw new ApiError('invalid', "Your message backup couldn't be opened.");
		}
	}
	// The iOS app's iCloud Keychain secret for this account (32 bytes), on a Mac that can read it.
	async function cloudSecret() {
		if (!macPasskeys || !macPasskeys.canReadCloud()) return null;
		try {
			const secret = macPasskeys.cloudSecret(await accountId());
			return secret && secret.length === 32 ? new Uint8Array(secret) : null;
		} catch (err) {
			return null;
		}
	}
	async function cloudReady(r) {
		return !!(r && r.set && r.cloud && (await cloudSecret()));
	}
	function unlockError(err) {
		return err instanceof ApiError ? err : new ApiError('invalid', "Your message backup couldn't be opened.");
	}
	// The site's 'invalid' is about a message by default: for the backup, say what it was.
	async function backupPost(fields, what) {
		try {
			return await messagesPost(fields);
		} catch (err) {
			if (err && err.code === 'invalid') throw new ApiError('invalid', what + " Try again.");
			throw err;
		}
	}
	// The recovery key with its private half (raw), opened with one of its passkeys: no PIN try.
	async function passkeyRecovery(state) {
		if (!state.set || !state.device) throw new ApiError('not_found', "Message Backup isn't on for your account.");
		if (!state.passkeys.length) throw new ApiError('no_passkeys', PASSKEY_REASONS.no_passkeys);
		const answer = await passkeyAnswer('open', state.passkeys.map((p) => p.credential));
		let asked;
		try { asked = await dme2ee.passkeyAuth(answer.prf, state.device); } finally { answer.prf.fill(0); }
		let reply;
		try {
			reply = await messagesPost([['action', 'recovery_passkey_open'], ['credential', answer.credential], ['auth', asked.auth]]);
		} catch (err) {
			if (err && err.code === 'not_found') throw new ApiError('wrong_key', MESSAGE_REASONS.wrong_key);
			throw err;
		}
		try { return await dme2ee.openRecovery(reply, asked.wrap, true); } catch (err) { throw unlockError(); }
	}

	function messagesPost(fields, file = null) {
		return withToken(async (csrf) => {
			const { status, text } = await sendNative('messages.php', null, Object.assign({ method: 'POST', form: [...fields, ['groups', 1], ['csrf', csrf]] }, file ? { file, timeout: PHOTO_TIMEOUT } : null));
			try {
				return messagesBody(text, status);
			} catch (err) {
				if (err.code === 'signed_out') onSignedOut();
				throw err;
			}
		});
	}

	// store: lib/dmcache.js unsent, for one from an earlier launch.
	async function outgoingPhoto(nonce, store) {
		if (!isMessageNonce(nonce)) throw new ApiError('invalid');
		if (outgoing.has(nonce)) return outgoing.get(nonce);
		const kept = store ? store.read(nonce) : null;
		let photo = null;
		try {
			const about = JSON.parse(kept.info);
			photo = { sealed: kept.sealed, info: kept.info, picture: Buffer.from(await dme2ee.openPhoto(kept.sealed, about)), width: about.width, height: about.height, upload: '' };
		} catch (err) {
			throw Object.assign(new ApiError('photo_lost', PHOTO_LOST), { status: 400 });
		}
		outgoing.set(nonce, photo);
		return photo;
	}

	function dropPhoto(nonce, store) {
		outgoing.delete(nonce);
		if (store && isMessageNonce(nonce)) store.drop(nonce);
	}

	async function sendPhoto(id, caption, nonce, replyTo, store, kept) {
		const to = playerField(id);
		const words = dme2ee.photoWords(messageText(caption));
		if (dme2ee.length(words) > MESSAGE_MAX) throw new ApiError('too_long', MESSAGE_REASONS.too_long);
		const photo = await outgoingPhoto(nonce, store);
		await learnAbout(to);
		needSameDevices(to);
		let reply = null;
		for (let attempt = 0; !reply; attempt++) {
			try {
				if (!photo.upload) photo.upload = String((await messagesPost([['action', 'photo'], ['to', to]], { name: 'photo', bytes: photo.sealed })).photo || '');
				const fields = [['action', 'send'], ['to', to], ['nonce', nonce], ['photo', photo.upload]];
				if (messageId(replyTo)) fields.push(['reply_to', messageId(replyTo)]);
				reply = (await wordsPost(to, words, fields, true, nonce, false, photo.info)).reply;
			} catch (err) {
				if (err instanceof ApiError && err.code === 'no_keys') throw groups.has(to) ? err : new ApiError('no_keys', PHOTO_NO_KEYS);
				if (!(err instanceof ApiError) || err.code !== 'photo_gone') throw err;
				photo.upload = '';
				if (attempt) throw err;
			}
		}
		await reveal(reply.message, await keyOrNull(), to);
		const n = reply.message ? messageId(reply.message.id) : 0;
		if (kept && photos.has(n) && !photos.get(n).broken) await kept.write(n, photo.sealed);
		dropPhoto(nonce, store);
		return reply;
	}

	return {
		account,
		dashboard: () => nativeGet('dashboard.php', { groups: 1 }),
		// friends: only the player and their friends (scope says which an answer is).
		leaderboard: ({ friends = false } = {}) => nativeGet('leaderboard.php', friends ? { friends: 1 } : undefined),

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
		removeFriend: (id) => withToken((csrf) => change('delete_friend', [['uuid', playerField(id)], ['r', 0]], csrf)),
		updateBio: (text) => withToken((csrf) => change('bio', [['m', bioLine(text)]], csrf)),

		versusHubTicket: () => versusPost([['action', 'ticket'], ['hub', 1], ['where', 'app']]),
		answerChallenge(id, accept) {
			if (!isMatchId(id)) return Promise.reject(new ApiError('invalid'));
			return versusPost([['action', 'respond'], ['id', id], ['accept', accept ? 1 : 0]]);
		},

		updateSetting(field, value) {
			if (!/^[a-z]{2,24}$/.test(String(field))) return Promise.reject(new ApiError('invalid'));
			const v = Math.floor(Number(value));
			if (!Number.isFinite(v) || v < 0 || v > 9) return Promise.reject(new ApiError('invalid'));
			return withToken((csrf) => change('settings', [[field, v]], csrf));
		},

		deleteAccount: (confirmation) => withToken((csrf) =>
			change('delete_account', [['cp', String(confirmation || '')]], csrf)),

		async savePoints(before) {
			const url = new URL(SITE + '/v2/gamehistory.php');
			const id = Math.floor(Number(before));
			if (id > 0) url.searchParams.set('before', String(id));
			const { status, text } = await send(url.href);
			return gameHistoryBody(text, status);
		},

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

		claimReward(id) {
			const reward = Math.floor(Number(id));
			if (!(reward > 0)) return Promise.reject(new ApiError('invalid'));
			return withToken(async (csrf) => {
				const { status, text } = await sendNative('rewards.php', null, { method: 'POST', form: [['csrf', csrf], ['id', reward]] });
				try {
					return rewardClaimBody(text, status);
				} catch (err) {
					if (err.code === 'signed_out') onSignedOut();
					throw err;
				}
			});
		},

		// before: the last page's `next`. The first inbox of a launch also hands this computer's key over, so friends can seal for it before anything encrypted arrives.
		conversations: async ({ before } = {}) => {
			if (!registered && dmKeys) keyOrNull();
			return revealInbox(await messagesGet(messageId(before) ? { before: messageId(before) } : {}));
		},

		// since: the last answer's `now`, so a poll also returns edits and deletions. around: the page with that message in the middle. peek: walked back to search, not opened, so a removed conversation stays out of the inbox. keep: gets a copy of the answer before it is opened (lib/dmcache.js).
		async thread(id, { before, after, since, around, peek, keep } = {}) {
			const raw = playerField(id);
			const tag = (groups.get(raw) || {}).tag || undefined;
			const body = await messagesGet({ with: raw, before: messageId(before) || undefined, after: messageId(after) || undefined,
				since: messageId(since) || undefined, around: messageId(around) || undefined, peek: peek ? 1 : undefined, tag });
			for (let page = 0; body.changed_more && Array.isArray(body.changed) && body.changed.length && page < 20; page++) {
				const lowest = Math.min(...body.changed.map((m) => Number(m.id) || Infinity));
				if (!Number.isFinite(lowest)) break;
				const more = await messagesGet({ with: raw, after: messageId(after) || undefined, since: messageId(since) || undefined, changed_before: lowest, tag });
				body.changed = body.changed.concat(Array.isArray(more.changed) ? more.changed : []);
				body.changed_more = !!more.changed_more;
				if (body.group && more.group) body.group.people = (body.group.people || []).concat(more.group.people || []);
			}
			if (body.group) await noteGroup(raw, body.group);
			if (typeof keep === 'function') {
				try {
					const copy = JSON.parse(JSON.stringify(body));
					if (copy.group) delete copy.group.keys;
					keep(copy);
				} catch (err) { /* only a copy */ }
			}
			return revealThread(body, raw, !!peek);
		},

		// A message's photo, a JPEG or WebP, once its message has been shown. kept: lib/dmcache.js photos(), this computer's copies, sealed as the site has them.
		async photo(id, kept = null) {
			const n = messageId(id);
			const about = photos.get(n);
			if (!about) throw new ApiError('not_found', PHOTO_GONE);
			if (about.broken) throw new ApiError('bad_photo', PHOTO_BROKEN);
			if (!about.picture) {
				const opening = readPhoto(n, about, kept);
				opening.catch(() => { if (about.picture === opening) about.picture = null; });
				about.picture = opening;
			}
			openPhotos = [about].concat(openPhotos.filter((p) => p !== about));
			for (const old of openPhotos.splice(OPEN_PHOTOS)) old.picture = null;
			return about.picture;
		},

		// Leaves the conversation's devices and encryption as the site last said: a kept copy may be old.
		async revealCached(id, body) {
			const raw = playerField(id);
			const out = JSON.parse(JSON.stringify(body));
			const list = Array.isArray(out.messages) ? out.messages : [];
			const key = hasCipher(list) ? await keyOrNull() : null;
			await openBook();
			// Kept without its keys, so not as the site's last word (tag).
			const g = out.group ? await noteGroup(raw, Object.assign({}, out.group, { tag: null })) : null;
			for (const m of list) await reveal(m, key, raw);
			sayPhotos(out, g ? g.keys && groupKeys(g) : conversationKeys.get(raw));
			out.known_devices = await knownDevices(raw, conversationKeys.get(raw));
			saySecurity(out, raw);
			withRestoreCodes(out, raw);
			return out;
		},

		// id: only the conversation with that player. Its `encrypted` says which conversations to search on this computer (lib/dmsearch.js).
		async searchMessages(text, { id, before } = {}) {
			const q = dme2ee.tidy(text);
			if (!q) throw new ApiError('invalid', 'Type something to search for.');
			const body = await messagesGet({ search: q, with: id ? playerField(id) : undefined, before: messageId(before) || undefined });
			for (const r of Array.isArray(body.results) ? body.results : []) {
				if (r && r.with && r.with.relation === 'group') await noteGroup(rawPlayerId(r.with.id), r.group || {});
				if (r && r.message) await reveal(r.message, null, rawPlayerId(r.with && r.with.id));
			}
			return body;
		},

		// So what is kept opens offline without asking the site who is signed in. player: `me` of the kept inbox.
		knowAccount(id, player) {
			if (!accountIdPromise && id) accountIdPromise = Promise.resolve(String(id));
			if (!me && typeof player === 'string' && /^[0-9a-f]{32}$/.test(player)) me = player;
		},

		// What both players compare (dme2ee.verifyCode()), and as a link for its QR code.
		async friendCode(id) {
			const { code } = await codeWith(playerField(id));
			const half = code.length / 2;
			return { code, link: dme2ee.verifyLink(code, SITE), lines: [code.slice(0, half), code.slice(half)].map(dme2ee.formatDeviceCode) };
		},

		// The code the player found on the friend's screen too. One made of other devices than the site lists now verifies nothing.
		async verifyFriend(id, code) {
			const raw = playerField(id);
			const now = await codeWith(raw);
			if (code !== now.code) throw new ApiError('codes_differ', "The codes don't match.");
			setVerified(raw, now.devices);
			return { verified: checkOf(raw) };
		},

		async unverifyFriend(id) {
			setVerified(playerField(id), null);
			return { verified: null };
		},

		// Sent to new devices all the same: a friend with one is no longer verified; this player's own are taken as theirs.
		async takeDevices(id) {
			const raw = playerField(id);
			const check = checkOf(raw);
			if (check && check.theirs) setVerified(raw, null);
			else if (check && check.mine) trustOwn(idsOf((conversationKeys.get(raw) || {}).mine));
			return { verified: checkOf(raw) };
		},

		// plainOk: the player agreed to send as plain text where this computer saw it encrypted ('encryption_off' otherwise).
		async sendMessage(id, text, nonce, replyTo, plainOk = false) {
			const body = messageText(text);
			if (!body || !dme2ee.visible(body)) throw new ApiError('empty', MESSAGE_REASONS.empty);
			if (dme2ee.length(body) > MESSAGE_MAX) throw new ApiError('too_long', 'That message is too long. Keep it under ' + MESSAGE_MAX.toLocaleString('en-US') + ' characters.');
			const to = playerField(id);
			const n = isMessageNonce(nonce) ? nonce : crypto.randomBytes(16).toString('hex');
			const fields = [['action', 'send'], ['to', to], ['nonce', n]];
			if (messageId(replyTo)) fields.push(['reply_to', messageId(replyTo)]);
			const { reply } = await wordsPost(to, body, fields, false, n, plainOk === true);
			if (reply.message) await reveal(reply.message, await keyOrNull(), to);
			return reply;
		},

		// A picture the screens made ready (shell/js/dm_photo.js), sealed for the message with this nonce.
		async holdPhoto(nonce, bytes) {
			if (!isMessageNonce(nonce) || !(bytes instanceof Uint8Array)) throw new ApiError('invalid');
			const picture = Buffer.from(bytes);
			let made;
			try {
				made = await dme2ee.sealPhoto(picture);
			} catch (err) {
				const code = err.message === 'too_large' ? 'too_large' : 'bad_photo';
				throw new ApiError(code, MESSAGE_REASONS[code]);
			}
			const { width, height } = JSON.parse(made.info);
			outgoing.set(nonce, { sealed: Buffer.from(made.sealed), info: made.info, picture, width, height, upload: '' });
			return { width, height };
		},
		outgoingPhoto,
		async keepPhoto(nonce, store) {
			const { info, sealed } = await outgoingPhoto(nonce, store);
			return store.write(nonce, { info, sealed });
		},
		dropPhoto,

		// Uploaded once, then sent with what opens it, sealed whatever the conversation is; uploaded again if the site let it go meanwhile. store: as outgoingPhoto()'s. kept: photo()'s, so it isn't fetched back.
		sendPhoto(id, caption, nonce, replyTo, store = null, kept = null) {
			if (!photoSends.has(nonce)) {
				const sending = sendPhoto(id, caption, nonce, replyTo, store, kept);
				photoSends.set(nonce, sending);
				sending.catch(() => photoSends.delete(nonce));
			}
			return photoSends.get(nonce);
		},

		// Within a minute of sending (editable_until). encrypted: the message was, so the edit is too. nonce: the message's own, which the edit is bound to.
		async editMessage(id, message, text, encrypted = false, nonce = '', plainOk = false) {
			const n = messageId(message);
			if (!n) throw new ApiError('invalid');
			const body = messageText(text);
			if (!body || !dme2ee.visible(body)) throw new ApiError('empty', MESSAGE_REASONS.empty);
			const raw = playerField(id);
			const bound = isMessageNonce(nonce) ? nonce : '';
			// Its place is as it was.
			const stamp = (franked.get(n) || {}).stamp || { time: Math.floor(Date.now() / 1000), own: 0, other: 0 };
			const { reply } = await wordsPost(raw, body, [['action', 'edit'], ['message', n]], encrypted === true, bound, plainOk === true, null, stamp);
			if (reply.message) await reveal(reply.message, await keyOrNull(), raw);
			return reply;
		},

		// id: the player the conversation is with, which an encrypted message is bound to.
		async reactMessage(message, emoji, id) {
			const n = messageId(message);
			const e = String(emoji || '');
			if (!n || (e && !REACTIONS.includes(e))) throw new ApiError('invalid');
			const reply = await messagesPost([['action', 'react'], ['message', n], ['emoji', e]]);
			if (reply.message) await reveal(reply.message, await keyOrNull(), id == null ? null : playerField(id));
			return reply;
		},

		typingMessage: (id, on) => messagesPost([['action', 'typing'], ['with', playerField(id)], ['on', on ? '1' : '0']]),

		// id: so the message also leaves this computer's search.
		async deleteMessage(message, id) {
			const n = messageId(message);
			if (!n) throw new ApiError('invalid');
			const reply = await messagesPost([['action', 'delete'], ['message', n]]);
			if (reply.message) await reveal(reply.message, null, rawPlayerId(id));
			return reply;
		},

		// encrypt: new conversations are encrypted once both players have it on.
		// photoDays: photos the player sent go after this long, those already older now; 0 keeps them.
		async messageSettings({ readReceipts, typing, encrypt, photoDays } = {}) {
			const fields = [['action', 'settings']];
			if (typeof readReceipts === 'boolean') fields.push(['read_receipts', readReceipts ? '1' : '0']);
			if (typeof typing === 'boolean') fields.push(['typing', typing ? '1' : '0']);
			if (typeof encrypt === 'boolean') fields.push(['encrypt', encrypt ? '1' : '0']);
			if (Number.isInteger(photoDays) && photoDays >= 0) fields.push(['photo_days', String(photoDays)]);
			return messagesPost(fields);
		},

		// What the photos the player sent take up on the site, in bytes, and how long they are kept; null from a site from before it.
		async messageStorage() {
			const body = await messagesGet({ storage: 1 });
			const s = body.storage;
			if (!s || typeof s !== 'object') return null;
			const n = (v) => Math.max(0, Number(v) || 0);
			return { used: n(s.used), limit: n(s.limit), photos: n(s.photos), clearing: n(s.clearing), days: n(body.settings && body.settings.photo_days) };
		},

		// Every photo the player sent, or everything they sent (and their inbox emptied), for both players.
		clearPhotos: () => messagesPost([['action', 'clear_photos']]),
		eraseMessages: () => messagesPost([['action', 'erase_all']]),

		// Settings > Encrypted Messages: the player's devices (own: this computer's), and the backup.
		async messageDevices() {
			const key = await ownKey();
			const body = await messagesGet({ devices: 1 });
			const r = body.recovery || {};
			const devices = (Array.isArray(body.devices) ? body.devices : []).filter((d) => d && typeof d.device === 'string').map((d) => ({
				device: d.device, label: typeof d.label === 'string' ? d.label : '', seen: Number(d.seen) || null, created: Number(d.created) || null }));
			return { devices, own: key.device, recovery: Object.assign(recoveryShape(r), { cloudReady: await cloudReady(r), unfinished: backupUnfinished(r) }) };
		},

		// Another of the player's devices: no more is sealed for it. Never this computer's (forgetMessageKey()).
		async forgetDevice(device) {
			const key = await ownKey();
			if (typeof device !== 'string' || !/^[0-9a-f]{32}$/.test(device) || device === key.device) throw new ApiError('invalid');
			return messagesPost([['action', 'forget_key'], ['device', device]]);
		},

		// The player's other devices asking for their messages, by name, for the approval prompt; pairFind() matches the code.
		async pairAsks() {
			const key = await ownKey();
			const body = await messagesGet({ pairing: 1 });
			const asks = (Array.isArray(body.pairing) ? body.pairing : []).filter((a) => a && typeof a.device === 'string' && a.device !== key.device && !a.granted)
				.map((a) => ({ device: a.device, label: typeof a.label === 'string' ? a.label : '' }));
			return { asks };
		},

		// Also deletes the key (and retired ones) here, so nothing sent after can be read.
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
			registered = null;
			deviceId = null;
			oldKeys = null;
			return { forgotten: true };
		},

		// This computer's key goes first, so there is one to seal for.
		async setEncrypted(id, on) {
			const raw = playerField(id);
			await ownKey();
			const reply = await messagesPost([['action', 'e2ee'], ['with', raw], ['on', on ? '1' : '0']]);
			if (reply.keys) conversationKeys.set(raw, reply.keys);
			if (reply.e2ee) {
				conversationE2ee.set(raw, !!reply.e2ee.on);
				setWasEncrypted(raw, !!reply.e2ee.on);
			}
			delete reply.keys;
			return reply;
		},

		async sealHistory(id, after = 0) {
			const raw = playerField(id);
			const key = await ownKey();
			const batch = await messagesGet({ with: raw, plain: 1, after: messageId(after) || 0 });
			const plain = Array.isArray(batch.plain) ? batch.plain : [];
			let left = Math.max(0, Number(batch.plain_left) || 0);
			if (batch.keys) conversationKeys.set(raw, batch.keys);
			if (batch.e2ee) noteE2ee(raw, batch.e2ee.on);
			if (!me || !plain.length || !(batch.e2ee && batch.e2ee.on)) return { plain_left: left, after: messageId(after) || 0, done: true };
			const keys = batch.keys || conversationKeys.get(raw) || {};
			const all = [].concat(keys.mine || [], keys.theirs || [], [{ device: key.device, key: key.publicKey }]);
			const items = [];
			for (const m of plain) {
				// Only this player's own words: never seal what the site says the other player wrote.
				if (!m.from_me) continue;
				const ctx = contextOf(m, raw);
				try {
					const made = await dme2ee.reseal(m.text, all, { from: key, sender: ctx.sender, recipient: ctx.recipient, nonce: ctx.nonce });
					const o = await dme2ee.opening(made.cipher, key, ctx);
					keepOpened(openedKey(made.cipher, ctx), { text: o.text, sealed: false, words: o.words, franking: o.franking, late: true });
					items.push({ id: m.id, cipher: made.cipher, key: made.key });
				} catch (err) { /* left in plain text; the next batch goes on past it */ }
			}
			const last = messageId(plain[plain.length - 1].id) || 0;
			if (!items.length) return { plain_left: left, after: last, done: false };
			const done = await messagesPost([['action', 'seal_history'], ['with', raw], ['items', JSON.stringify(items)]]);
			if (done.keys) conversationKeys.set(raw, done.keys);
			left = Math.max(0, Number(done.plain_left) || 0);
			// A new device of theirs: sealed again for it next time. Anything else refused: skipped.
			const again = Object.values(done.refused || {}).includes('keys_changed');
			return { plain_left: left, after: again ? messageId(after) || 0 : last, done: left === 0 };
		},

		async recoveryState() {
			await ownKey();
			const body = await messagesGet({ recovery: 1 });
			const r = body.recovery || {};
			return Object.assign(recoveryShape(r), { cloudReady: await cloudReady(r), unfinished: backupUnfinished(r) });
		},

		// Carries on with a backup that stopped part way: historyStep() seals what the backup doesn't have yet.
		async finishBackup() {
			const key = await ownKey();
			const r = (await messagesGet({ recovery: 1 })).recovery || {};
			if (!backupUnfinished(r)) throw new ApiError('not_found', 'Your backup changed on another device.');
			historyJob = backupJob(key, backupLeft());
			return { ready: true };
		},

		// Message Backup on (or a new PIN): a new recovery key, its private half sealed under the
		// PIN, handed to the site. Then historyStep() backs up what this computer can read.
		async setUpRecovery(pin) {
			needNewPin(pin);
			const key = await ownKey();
			const made = await dme2ee.newRecovery(pin);
			const fields = Object.entries(made.request).map(([k, v]) => [k, String(v)]);
			// On a Mac with the iCloud Keychain secret, a backup that was there stays there.
			const secret = await cloudSecret();
			if (secret && (await messagesGet({ recovery: 1 }).catch(() => ({}))).recovery?.cloud) {
				const raw = dme2ee.fromB64u((await dme2ee.exportPrivate(made.key.privateKey)).d);
				try {
					fields.push(...Object.entries(await dme2ee.cloudRequest(Object.assign({ raw }, made.key), secret)));
				} finally { raw.fill(0); }
			}
			await backupPost([['action', 'recovery_set'], ...fields], "Message Backup couldn't be saved.");
			ownRecovery.add(made.key.device);
			trustOwn([made.key.device]);
			historyJob = backupJob(key, { device: made.key.device, key: made.key.publicKey });
			return { ready: true };
		},

		async changeRecoveryPin(by, pin) {
			needNewPin(pin);
			await ownKey();
			const state = recoveryShape((await messagesGet({ recovery: 1 })).recovery);
			let recovery;
			if (by && by.passkey) recovery = await passkeyRecovery(state);
			else if (!state.pin) throw new ApiError('pin_locked', PASSKEY_REASONS.pin_locked);
			else recovery = await unlockRecovery(by && by.pin, true, state);
			try {
				const request = await dme2ee.rewrapRecovery(recovery, pin);
				const reply = await backupPost([['action', 'recovery_set'], ...Object.entries(request).map(([k, v]) => [k, String(v)])], "Your new PIN couldn't be saved.");
				return { recovery: recoveryShape(reply.recovery) };
			} finally {
				if (recovery.raw) recovery.raw.fill(0);
			}
		},

		async recoveryOff() {
			return messagesPost([['action', 'recovery_off']]);
		},

		async recoveryCloudOff() {
			const reply = await messagesPost([['action', 'recovery_cloud_off']]);
			return { recovery: recoveryShape(reply.recovery) };
		},

		// The backup opened with its PIN. Then historyStep() unlocks this computer's history with it.
		async openRecovery(pin) {
			const key = await ownKey();
			const recovery = await unlockRecovery(pin, false);
			historyJob = newJob(recovery, { device: key.device, key: key.publicKey }, null);
			return { ready: true };
		},

		// Message Backup on with only a synced passkey: no PIN at all.
		async setUpPasskeyRecovery() {
			const key = await ownKey();
			const state = recoveryShape((await messagesGet({ recovery: 1 })).recovery);
			if (!state.account_passkeys.length) throw new ApiError('no_account_passkeys', PASSKEY_REASONS.no_account_passkeys);
			const answer = await passkeyAnswer('add', state.account_passkeys);
			let made, sealed, raw = null;
			try {
				if (answer.synced === false) throw new ApiError('not_synced', PASSKEY_REASONS.not_synced);
				made = await dme2ee.newDeviceKey(true);
				raw = dme2ee.fromB64u((await dme2ee.exportPrivate(made.privateKey)).d);
				sealed = await dme2ee.passkeyRequest({ device: made.device, publicKey: made.publicKey, raw }, answer.prf);
			} finally {
				answer.prf.fill(0);
				if (raw) raw.fill(0);
			}
			let reply;
			try {
				reply = await backupPost([['action', 'recovery_set'], ['public_key', made.publicKey], ['credential', answer.credential],
					['passkey_auth', sealed.auth], ['passkey_sealed', sealed.sealed]], "Message Backup couldn't be saved.");
			} catch (err) {
				if (err && err.code === 'not_found') throw new ApiError('not_passkey', MESSAGE_REASONS.not_passkey);
				throw err;
			}
			ownRecovery.add(made.device);
			trustOwn([made.device]);
			historyJob = backupJob(key, { device: made.device, key: made.publicKey });
			return { ready: true, recovery: recoveryShape(reply.recovery) };
		},

		async recoveryPinOff() {
			const reply = await messagesPost([['action', 'recovery_pin_off']]);
			return { recovery: recoveryShape(reply.recovery) };
		},

		// by: { pin } or { passkey: true } (one the backup already has). A synced passkey turns the PIN off.
		async addBackupPasskey(by) {
			if (typeof by === 'string') by = { pin: by };
			await ownKey();
			const state = recoveryShape((await messagesGet({ recovery: 1 })).recovery);
			if (!state.account_passkeys.length) throw new ApiError('no_account_passkeys', PASSKEY_REASONS.no_account_passkeys);
			let recovery;
			if (by && by.passkey) recovery = await passkeyRecovery(state);
			else if (!state.pin) throw new ApiError('pin_locked', PASSKEY_REASONS.pin_locked);
			else recovery = await unlockRecovery(by && by.pin, true, state);
			try {
				const answer = await passkeyAnswer('add', state.account_passkeys);
				const synced = answer.synced !== false;
				let made;
				try { made = await dme2ee.passkeyRequest(recovery, answer.prf); } finally { answer.prf.fill(0); }
				let reply;
				try {
					reply = await backupPost([['action', 'recovery_passkey_set'], ['credential', answer.credential],
						['device', made.device], ['auth', made.auth], ['sealed', made.sealed]], "That passkey couldn't be added.");
				} catch (err) {
					if (err && err.code === 'not_found') throw new ApiError('not_found', 'Your backup changed on another device. Open Encrypted Messages again and try again.');
					throw err;
				}
				let shaped = recoveryShape(reply.recovery), pinOff = false;
				if (synced && state.pin) {
					try {
						const off = await messagesPost([['action', 'recovery_pin_off']]);
						shaped = off.recovery ? recoveryShape(off.recovery) : Object.assign({}, shaped, { pin: false, pin_off: true });
						pinOff = true;
					} catch (err) { /* the PIN stays on */ }
				}
				return { recovery: shaped, synced, pinOff };
			} finally {
				if (recovery.raw) recovery.raw.fill(0);
			}
		},

		async removeBackupPasskey(credential) {
			if (typeof credential !== 'string' || !/^[A-Za-z0-9_-]{16,255}$/.test(credential)) throw new ApiError('invalid');
			const reply = await messagesPost([['action', 'recovery_passkey_off'], ['credential', credential]]);
			return { recovery: recoveryShape(reply.recovery) };
		},

		// The backup opened with one of its passkeys, no PIN try. Then historyStep() unlocks this computer's history with it.
		async openPasskeyRecovery() {
			const key = await ownKey();
			const recovery = await passkeyRecovery(recoveryShape((await messagesGet({ recovery: 1 })).recovery));
			if (recovery.raw) recovery.raw.fill(0);
			historyJob = newJob(recovery, { device: key.device, key: key.publicKey }, null);
			return { ready: true };
		},

		// On a Mac whose iCloud Keychain has the iOS app's secret for this account, and a backup saved there: no PIN.
		async openCloudRecovery() {
			const key = await ownKey();
			const state = recoveryShape((await messagesGet({ recovery: 1 })).recovery);
			const secret = await cloudSecret();
			if (!state.set || !state.cloud || !state.device || !secret) throw new ApiError('no_cloud', PASSKEY_REASONS.no_cloud);
			const asked = await dme2ee.cloudAuth(secret, state.device);
			let reply;
			try {
				reply = await messagesPost([['action', 'recovery_cloud_open'], ['auth', asked.auth]]);
			} catch (err) {
				if (err && (err.code === 'wrong_key' || err.code === 'not_found')) {
					throw new ApiError(err.code, 'The copy in iCloud Keychain is out of date. Use your Backup PIN or another device.');
				}
				throw err;
			}
			let recovery;
			try { recovery = await dme2ee.openRecovery(reply, asked.wrap); } catch (err) { throw unlockError(); }
			historyJob = newJob(recovery, { device: key.device, key: key.publicKey }, null);
			return { ready: true };
		},

		// The browser's answer to passkeyAnswer(): only for the ticket this process is waiting on, so any other link does nothing.
		async passkeyLink(link) {
			const parts = passkeyLinkParts(link);
			const pending = pendingHandoff;
			if (!parts || !pending || parts.t !== pending.ticket) return { handled: false };
			try {
				endHandoff(null, await dme2ee.handoffOpen(pending.key.privateKey, parts.t, parts.e, parts.c));
			} catch (err) {
				endHandoff(new ApiError('invalid', "The passkey answer couldn't be read. Try again."));
			}
			return { handled: true };
		},

		async passkeyCancel() {
			endHandoff(new ApiError('cancelled', PASSKEY_REASONS.cancelled));
			return { cancelled: true };
		},

		// This computer asks for its history: a code to type on another device of the player's.
		async pairRequest() {
			const key = await ownKey();
			const code = dme2ee.newPairCode();
			await messagesPost([['action', 'register_key'], ['public_key', key.publicKey], ['label', DEVICE_LABEL]]);
			const reply = await messagesPost([['action', 'pair_request'], ['device', key.device], ['tag', await dme2ee.pairTag(code, key.publicKey)]]);
			return { code: dme2ee.formatPairCode(code), link: dme2ee.pairLink(code, SITE), seconds: Number(reply.pair_seconds) || 900 };
		},

		// Where this computer's ask is: 'waiting', 'sending' (with progress: { done, total }, messages walked so far), 'done' (with result:
		// { sent, unopenable }, unopenable null from a device that doesn't say), 'expired' or 'none'.
		async pairState() {
			await ownKey();
			const body = await messagesGet({ pairing: 1, progress: 1 });
			const p = body.progress && typeof body.progress === 'object' ? body.progress : null;
			const r = body.result && typeof body.result === 'object' ? body.result : null;
			return { state: typeof body.state === 'string' ? body.state : 'none',
				progress: p ? { done: Math.max(0, Number(p.done) || 0), total: Math.max(0, Number(p.total) || 0) } : null,
				result: r ? { sent: Math.max(0, Number(r.sent) || 0), unopenable: r.unopenable === null || r.unopenable === undefined ? null : Math.max(0, Number(r.unopenable) || 0) } : null };
		},

		async pairCancel() {
			const key = await ownKey();
			return messagesPost([['action', 'pair_cancel'], ['device', key.device]]);
		},

		// This computer asks the player `id` for their copy of the conversation: their device grants it what it opens.
		async restoreAsk(id) {
			const raw = playerField(id);
			const key = await ownKey();
			const reply = await messagesPost([['action', 'restore_request'], ['with', raw], ['device', key.device]]);
			const body = { restore: { mine: reply.restore || null, theirs: null } };
			withRestoreCodes(body, raw);
			conversationAsks.delete(raw);
			return { restore: body.restore.mine };
		},

		async restoreCancel(id) {
			return messagesPost([['action', 'restore_cancel'], ['with', playerField(id)]]);
		},

		async restoreDecline(id, device) {
			const raw = playerField(id);
			if (typeof device !== 'string' || !/^[0-9a-f]{32}$/.test(device)) throw new ApiError('invalid');
			const reply = await messagesPost([['action', 'restore_decline'], ['with', raw], ['device', device]]);
			conversationAsks.delete(raw);
			return reply;
		},

		// The player sends their copy to the device of `id`'s that asked (as the site last listed it): historyStep() then walks it.
		// `code`: what the other player read out from the asking device, so the key is that device's, not one the site made.
		async restoreStart(id, device, code) {
			const raw = playerField(id);
			const ask = conversationAsks.get(raw);
			if (!ask || ask.device !== device) throw new ApiError('not_found', 'That ask was taken back. Open the conversation again.');
			if (!dme2ee.deviceCodeMatches(code, ask.device)) {
				throw new ApiError('wrong_code', "That isn't the code on the device that asked. Don't send your copy unless it matches.");
			}
			const key = await ownKey();
			await messagesPost([['action', 'restore_approve'], ['with', raw], ['device', device]]);
			historyJob = newJob(key, { device: ask.device, key: ask.key }, null, raw);
			return { ready: true };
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
			historyJob = newJob(key, { device: match.device, key: match.key }, match.device);
			return { label: typeof match.label === 'string' ? match.label : '' };
		},

		// One batch of the history job, newest first: what the granter opens and the target doesn't,
		// sealed for it. Answers { granted, unopenable, walked, total, done, received }; the screen
		// asks again until done. A device that asked (pair) is told how far this has got.
		// received: this computer got its history, so what it kept sealed is to be fetched again.
		async historyStep() {
			const job = historyJob;
			if (!job) return { granted: 0, unopenable: 0, walked: 0, total: 0, done: true, received: false };
			// Let in by the player, who typed its code and approved it.
			if (job.pair && !job.walked) trustOwn([job.pair]);
			const todo = await messagesGet(Object.assign(job.restore ? { restore_grants: 1, with: job.restore } : { grants: 1, newest: 1 },
				{ for: job.target.device, from: job.granter.device }, job.before ? { before: job.before } : {}));
			if (Number.isInteger(todo.total)) job.total = todo.total;
			job.walked += Number(todo.read) || 0;
			job.unopenable += Number(todo.unopenable) || 0;
			const items = [];
			for (const it of Array.isArray(todo.items) ? todo.items : []) {
				// For a friend, only what was sealed as this conversation's, whatever the site lists.
				const ctx = job.restore ? contextOf(it, job.restore) : null;
				try { items.push({ id: it.id, grant: await dme2ee.grant(it.cipher, job.granter, job.target, ctx) }); } catch (err) { job.unopenable++; }
			}
			if (job.restore) {
				const reply = await messagesPost([['action', 'restore_grant'], ['with', job.restore], ['for', job.target.device], ['items', JSON.stringify(items)],
					['progress', String(Math.max(1, job.walked))], ['total', String(job.total)]]);
				job.granted += Array.isArray(reply.granted) ? reply.granted.length : 0;
			} else if (items.length || (job.pair && job.walked)) {
				const fields = [['action', 'grant'], ['for', job.target.device], ['items', JSON.stringify(items)]];
				if (job.pair) fields.push(['progress', String(job.walked)], ['total', String(job.total)]);
				const reply = await messagesPost(fields);
				job.granted += Array.isArray(reply.granted) ? reply.granted.length : 0;
			}
			if (historyJob !== job) throw new ApiError('cancelled', 'That was stopped.');
			const next = messageId(todo.next) || 0;
			const done = !!todo.done || !next || (job.before > 0 && next >= job.before);
			job.before = next;
			if (!done) return { granted: job.granted, unopenable: job.unopenable, walked: job.walked, total: job.total, done: false, received: false };
			historyJob = null;
			if (job.backup) setBackupLeft(null);
			if (job.pair) await messagesPost([['action', 'pair_done'], ['device', job.pair], ['unopenable', String(job.unopenable)]]).catch(() => {});
			if (job.restore) {
				await messagesPost([['action', 'restore_done'], ['with', job.restore], ['device', job.target.device]]).catch(() => {});
				conversationAsks.delete(job.restore);
			}
			const received = job.target.device === deviceId;
			// What couldn't be opened before can be now: opened again when shown.
			if (received) opened.clear();
			return { granted: job.granted, unopenable: job.unopenable, walked: job.walked, total: job.total, done: true, received };
		},

		cancelHistory() {
			historyJob = null;
			return { cancelled: true };
		},

		historyReceived() {
			opened.clear();
			return { ready: true };
		},

		prepareMessages: () => ownKey().then(() => ({ ready: true })),

		async readMessages(id, upTo) {
			const fields = [['action', 'read'], ['with', playerField(id)]];
			if (messageId(upTo)) fields.push(['up_to', messageId(upTo)]);
			return messagesPost(fields);
		},

		unreadMessages: async (id) => messagesPost([['action', 'unread'], ['with', playerField(id)]]),

		blockPlayer: async (id, block) => messagesPost([['action', block ? 'block' : 'unblock'], ['with', playerField(id)]]),

		// Seconds, 'forever', or 0 to unmute.
		muteConversation: async (id, length) => messagesPost([['action', 'mute'], ['with', playerField(id)],
			['for', length === 'forever' ? 'forever' : String(Math.max(0, Math.floor(Number(length) || 0)))]]),

		// The player's friends, in it right away. nonce: the same one again is the same group.
		createGroup: async (members, name, nonce) => groupReply(await messagesPost([['action', 'group_create'], ['members', playerFields(members)],
			['name', dme2ee.tidy(name || '')], ['nonce', isMessageNonce(nonce) ? nonce : crypto.randomBytes(16).toString('hex')]])),
		addToGroup: async (id, members) => groupReply(await messagesPost([['action', 'group_add'], ['with', playerField(id)], ['members', playerFields(members)]])),
		// Only its owner.
		removeFromGroup: async (id, member) => groupReply(await messagesPost([['action', 'group_remove'], ['with', playerField(id)], ['member', playerField(member)]])),
		// '' to call it after who is in it.
		renameGroup: async (id, name) => groupReply(await messagesPost([['action', 'group_rename'], ['with', playerField(id)], ['name', dme2ee.tidy(name || '')]])),
		leaveGroup: async (id) => groupReply(await messagesPost([['action', 'group_leave'], ['with', playerField(id)]])),

		// Hidden until a newer message or reopened; deleteMine also deletes everything they sent in it, for both.
		hideConversation: async (id, deleteMine) => messagesPost([['action', 'hide'], ['with', playerField(id)], ['delete', deleteMine ? '1' : '0']]),

		// text: the message as opened here, since the site can't read it; for v3, the words as sealed plus the franking key so the site can check them.
		async reportMessage(id, reason, note, text = '') {
			const n = messageId(id);
			if (!n) throw new ApiError('invalid');
			const why = ['spam', 'harassment', 'inappropriate', 'harmful', 'other'].includes(reason) ? reason : 'other';
			const sealed = franked.get(n);
			const photo = sealed && sealed.photo && !sealed.photo.broken ? sealed.photo : null;
			return messagesPost([['action', 'report'], ['message', n], ['reason', why], ['note', codePoints(messageText(note), 500)],
				['text', sealed ? sealed.words : codePoints(messageText(text), MESSAGE_MAX)], ['franking', sealed ? sealed.franking : '']]
				.concat(photo ? [['photo_seed', photo.seed], ['photo_info', photo.info]] : []));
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

		// Public: sent without the session's cookies.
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

		// null when it could not be asked.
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

		// When the site last had the player online (it keeps one from the last five minutes), or null when it could not be told.
		async markSeen() {
			try {
				const { status, text } = await send(SITE + '/v2/account_edit.php', { method: 'POST', form: [['account_change', 'ping']], timeout: 8000 });
				const reply = (status === 200 && parseJson(text)) || {};
				if (Number(reply.result) === 1) return now();
				return Number.isFinite(reply.last) ? now() - (reply.last + 1) * 60000 : null;
			} catch (err) {
				return null;
			}
		},

		// The app forgets the session whatever the answer (main.js clears cookies).
		async signOut() {
			token = null;
			try {
				const { status } = await send(SITE + '/v2/auth/logout.php', { timeout: 8000 });
				return status > 0 && status < 500;
			} catch (err) {
				return false;
			}
		},

		// Signed out or another account in.
		forgetToken() {
			token = null;
			deviceKey = null;
			registered = null;
			deviceAccount = null;
			deviceId = null;
			oldKeys = null;
			me = null;
			accountIdPromise = null;
			conversationKeys.clear();
			conversationE2ee.clear();
			groups.clear();
			newestIn.clear();
			opened.clear();
			franked.clear();
			photos.clear();
			openPhotos = [];
			outgoing.clear();
			photoSends.clear();
			conversationAsks.clear();
			ownRecovery.clear();
			historyJob = null;
			endHandoff(new ApiError('cancelled', PASSKEY_REASONS.cancelled));
		},
		get hasToken() { return !!token; },
		get nativeApi() { return now() < oldApiUntil ? OLD_NATIVE_API : NATIVE_API; }
	};
}

module.exports = {
	isPasskeyLink,
	recoveryShape,
	SITE, API, NATIVE_API, OLD_NATIVE_API, OLD_API_RECHECK, MESSAGE_MAX, ApiError, createApi,
	formBody, stripTags, rawPlayerId, isPlayerId, isMatchId, searchTerm, bioLine, isStaleToken, isNativeReply, nativeBody, gameHistoryBody, dailyClaimBody, rewardClaimBody,
	messageText, isMessageNonce, messagesBody
};
