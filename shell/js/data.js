// A screen's data: the kept copy first, then the site's answer; render(result) gets each: { ok: true, data, savedAt, fresh } or { ok: false, error, data?, savedAt? } (data is the kept copy, if any).

import { h, icon, button } from './dom.js';
import { ago } from './format.js';

const WIDTHS = [90, 78, 66, 84, 72, 60];
const FAILED = { ok: false, error: { code: 'unknown', message: 'Something went wrong. Try again.' } };

// As native.data's, but always answers: a call that breaks is { ok: false } too, so nothing is left waiting.
export const get = (key, params) => window.native.data.load(key, params || {}).catch(() => FAILED);
export const act = (action, params) => window.native.data.act(action, params).catch(() => FAILED);

export async function load(key, params, render, { cached = true } = {}) {
	let shown = false;
	if (cached) {
		const kept = await window.native.data.cached(key, params || {}).catch(() => null);
		if (kept && kept.ok && kept.data) {
			render(kept, false);
			shown = true;
		}
	}
	const result = await get(key, params);
	render(result, shown);
	return result;
}

export function staleBanner(result, retry) {
	if (!result || result.ok || !result.data) return null;
	const offline = result.error && result.error.code === 'network';
	return h('div', { class: 'banner warn' },
		icon(offline ? 'offline' : 'alert'),
		h('span', null, (offline ? "You're offline. " : result.error.message + ' ') + 'Showing what was saved ' + ago(result.savedAt) + '.'),
		retry ? h('div', { class: 'actions' }, button('Try Again', retry, { kind: 'small' })) : null);
}

export function errorState(result, retry) {
	const error = (result && result.error) || {};
	const offline = error.code === 'network';
	return h('div', { class: 'empty-state' },
		h('h2', null, offline ? "You're offline" : "Couldn't load this"),
		h('p', null, error.message || 'Something went wrong.'),
		retry ? h('div', { class: 'actions' }, button('Try Again', retry, { kind: 'primary' })) : null);
}

export function skeleton(lines = 3, height = 18) {
	return h('div', { class: 'stack', 'aria-hidden': 'true' },
		Array.from({ length: lines }, (_, i) => h('div', { class: 'skeleton', style: { height: height + 'px', width: WIDTHS[i % WIDTHS.length] + '%' } })));
}

export function skeletonCards(count = 3, height = 120) {
	return h('div', { class: 'grid three', 'aria-hidden': 'true' },
		Array.from({ length: count }, () => h('div', { class: 'skeleton', style: { height: height + 'px', borderRadius: '12px' } })));
}
