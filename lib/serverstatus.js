'use strict';

// The site's server status, as the Updates page and the iOS app's Settings show it: Statuspage's overall indicator, cached for a minute like the site does.
// Fetched by the main process because the screens' CSP keeps them off the network. fetch is injected, as in lib/gamebundle.js.

const PAGE = 'https://empanadas.statuspage.io/';
const API = 'https://9c0yt9mrrj7l.statuspage.io/api/v2/status.json';
const MAX_AGE = 60 * 1000;
const TIMEOUT = 10 * 1000;

const LEVELS = { none: 'operational', minor: 'minor', major: 'major', critical: 'critical' };

// Third-party answer: no assumptions about its shape.
function levelOf(body) {
	const indicator = body && typeof body === 'object' && body.status && typeof body.status === 'object'
		? body.status.indicator : null;
	return Object.prototype.hasOwnProperty.call(LEVELS, indicator) ? LEVELS[indicator] : 'unknown';
}

function createServerStatus({ fetch, now = Date.now, maxAge = MAX_AGE }) {
	let state = { level: 'checking', checkedAt: 0 };
	let inFlight = null;

	async function ask() {
		const controller = new AbortController();
		const timer = setTimeout(() => controller.abort(), TIMEOUT);
		try {
			const res = await fetch(API, {
				headers: { Accept: 'application/json' }, cache: 'no-store', signal: controller.signal
			});
			if (!res || res.status !== 200) return { level: 'unknown', checkedAt: 0 };
			let body = null;
			try {
				body = await res.json();
			} catch (err) {
				body = null;
			}
			return { level: levelOf(body), checkedAt: now() };
		} catch (err) {
			return { level: 'unknown', checkedAt: 0 };
		} finally {
			clearTimeout(timer);
		}
	}

	// One question at a time; the last answer is reused while under a minute old.
	function get(force = false) {
		const fresh = state.level !== 'unknown' && state.checkedAt && now() - state.checkedAt < maxAge;
		if (!force && fresh) return Promise.resolve(Object.assign({}, state));
		if (!inFlight) {
			inFlight = ask().then((next) => {
				state = next;
				inFlight = null;
				return Object.assign({}, state);
			});
		}
		return inFlight;
	}

	return { get, current: () => Object.assign({}, state) };
}

module.exports = { createServerStatus, levelOf, PAGE, API, MAX_AGE };
