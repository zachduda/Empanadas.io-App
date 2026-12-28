'use strict';

// Games play in their own session (persist:play) but save to the account signed in on the main session, so the account's cookies are mirrored:
// copied across before a game starts, then every change on either side is copied to the other.
// a and b are Electron Cookies objects, or anything with get/set/remove and a 'changed' event.

const APP_HOST = 'empanadas.io';

function bareDomain(domain) {
	return String(domain || '').toLowerCase().replace(/^\./, '');
}

function isSiteCookie(cookie) {
	if (!cookie || typeof cookie.name !== 'string') return false;
	const domain = bareDomain(cookie.domain);
	if (domain !== APP_HOST && !domain.endsWith('.' + APP_HOST)) return false;
	const name = cookie.name.toLowerCase();
	return !name.startsWith('__cf') && !name.startsWith('cf_');
}

function cookieUrl(cookie) {
	return 'https://' + bareDomain(cookie.domain) + (cookie.path || '/');
}

function setDetails(cookie) {
	const details = {
		url: cookieUrl(cookie),
		name: cookie.name,
		value: cookie.value,
		path: cookie.path || '/',
		secure: !!cookie.secure,
		httpOnly: !!cookie.httpOnly
	};
	// A host-only cookie has no Domain; setting one would widen it to subdomains.
	if (!cookie.hostOnly && cookie.domain) details.domain = cookie.domain;
	if (typeof cookie.expirationDate === 'number' && !cookie.session) details.expirationDate = cookie.expirationDate;
	if (cookie.sameSite && cookie.sameSite !== 'unspecified') details.sameSite = cookie.sameSite;
	return details;
}

function signature(cookie, removed) {
	return [removed ? '-' : '+', cookie.name, bareDomain(cookie.domain), cookie.path || '/', removed ? '' : cookie.value].join('|');
}

// How long a copy's own event can take. One that never comes (removing a cookie already gone) mustn't hide a later change.
const ECHO_MS = 5000;
const REMOVALS = new Set(['explicit', 'expired-overwrite', 'expired_overwrite']);

function createCookieBridge(a, b, { log = () => {}, now = () => Date.now() } = {}) {
	// Changes made by this bridge, so their event on the other side isn't copied back.
	const echoes = new Map([[a, new Map()], [b, new Map()]]);
	const listeners = [];

	async function copy(cookie, removed, to) {
		const sig = signature(cookie, removed);
		const due = echoes.get(to);
		for (const [old, until] of due) if (until < now()) due.delete(old);
		due.set(sig, Infinity);
		try {
			if (removed) {
				await to.remove(cookieUrl(cookie), cookie.name);
			} else {
				await to.set(setDetails(cookie));
			}
			if (due.has(sig)) due.set(sig, now() + ECHO_MS);
		} catch (err) {
			due.delete(sig);
			log('[cookies] could not copy ' + cookie.name + ': ' + err.message);
		}
	}

	function watch(from, to) {
		const listener = (_event, cookie, cause, removed) => {
			if (!isSiteCookie(cookie)) return;
			const sig = signature(cookie, removed);
			const until = echoes.get(from).get(sig);
			if (echoes.get(from).delete(sig) && until >= now()) return;
			// An overwrite reports the old cookie going and the new arriving: only the arrival is copied.
			if (removed && !REMOVALS.has(cause)) return;
			copy(cookie, removed, to);
		};
		from.on('changed', listener);
		listeners.push(() => from.removeListener('changed', listener));
	}

	return {
		async syncAtoB() {
			const [mine, theirs] = await Promise.all([a.get({}), b.get({})]);
			const wanted = mine.filter(isSiteCookie);
			const key = (c) => c.name + '|' + bareDomain(c.domain) + '|' + (c.path || '/');
			const have = new Map(theirs.filter(isSiteCookie).map((c) => [key(c), c]));
			const jobs = [];
			for (const cookie of wanted) {
				const there = have.get(key(cookie));
				have.delete(key(cookie));
				if (!there || there.value !== cookie.value) jobs.push(copy(cookie, false, b));
			}
			for (const extra of have.values()) jobs.push(copy(extra, true, b));
			await Promise.all(jobs);
		},
		start() {
			if (listeners.length) return;
			watch(a, b);
			watch(b, a);
		},
		stop() {
			while (listeners.length) listeners.pop()();
		}
	};
}

async function clearSiteCookies(cookies) {
	const all = await cookies.get({});
	await Promise.all(all.filter(isSiteCookie).map((cookie) =>
		cookies.remove(cookieUrl(cookie), cookie.name).catch(() => {})));
}

module.exports = { isSiteCookie, cookieUrl, setDetails, createCookieBridge, clearSiteCookies };
