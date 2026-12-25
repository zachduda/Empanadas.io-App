'use strict';

// Profile and other pictures for the screens, kept on disk so they draw at once and offline. Screens ask for app://shell/__img?u=<address>;
// answered from disk under a day old, else from the site, else from the stale copy.
// Only pictures from empanadas.io and its subdomains: this must not become a way to fetch anything.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const MAX_AGE = 24 * 60 * 60 * 1000;
const MAX_SIZE = 8 * 1024 * 1024;
// One shown again is fetched again within a day, so one this old isn't used any more.
const KEEP = 60 * 24 * 60 * 60 * 1000;
const SITE = 'https://empanadas.io';

function pictureUrl(value) {
	if (typeof value !== 'string' || !value || value.length > 2048) return null;
	let url;
	try {
		url = new URL(value, SITE);
	} catch (err) {
		return null;
	}
	if (url.protocol !== 'https:' || url.username || url.password || url.port) return null;
	const host = url.hostname.toLowerCase();
	if (host !== 'empanadas.io' && !host.endsWith('.empanadas.io')) return null;
	url.hash = '';
	return url.href;
}

function createImageCache({ dir, fetch, userAgent = () => '', now = () => Date.now() }) {
	const inFlight = new Map();
	const fileOf = (url) => path.join(dir, crypto.createHash('sha256').update(url).digest('hex'));

	async function readKept(url) {
		const base = fileOf(url);
		try {
			const meta = JSON.parse(await fs.promises.readFile(base + '.json', 'utf8'));
			const body = await fs.promises.readFile(base + '.bin');
			return { body, type: meta.type, fetchedAt: meta.fetchedAt };
		} catch (err) {
			return null;
		}
	}

	async function fetchAndKeep(url) {
		const headers = { Accept: 'image/avif,image/webp,image/png,image/*;q=0.8' };
		const ua = userAgent();
		if (ua) headers['User-Agent'] = ua;
		const abort = new AbortController();
		const timer = setTimeout(() => abort.abort(), 15000);
		try {
			const res = await fetch(url, { headers, credentials: 'omit', cache: 'no-store', signal: abort.signal });
			const type = (res.headers.get('content-type') || '').split(';')[0].trim().toLowerCase();
			if (res.status !== 200 || !type.startsWith('image/')) return null;
			const body = Buffer.from(await res.arrayBuffer());
			if (!body.length || body.length > MAX_SIZE) return null;
			const base = fileOf(url);
			await fs.promises.mkdir(dir, { recursive: true });
			await fs.promises.writeFile(base + '.bin', body);
			await fs.promises.writeFile(base + '.json', JSON.stringify({ type, fetchedAt: now(), url }));
			return { body, type, fetchedAt: now() };
		} catch (err) {
			return null;
		} finally {
			clearTimeout(timer);
		}
	}

	return {
		async get(value, { fresh = false } = {}) {
			const url = pictureUrl(value);
			if (!url) return null;
			const kept = await readKept(url);
			if (kept && !fresh && now() - kept.fetchedAt < MAX_AGE) return kept;
			if (!inFlight.has(url)) {
				inFlight.set(url, fetchAndKeep(url).finally(() => inFlight.delete(url)));
			}
			return (await inFlight.get(url)) || kept;
		},

		async prune() {
			const names = await fs.promises.readdir(dir).catch(() => []);
			await Promise.all(names.map(async (name) => {
				const file = path.join(dir, name);
				const stat = await fs.promises.stat(file).catch(() => null);
				if (stat && now() - stat.mtimeMs > KEEP) await fs.promises.rm(file, { force: true }).catch(() => {});
			}));
		},

		async clear() {
			await fs.promises.rm(dir, { recursive: true, force: true }).catch(() => {});
		},

		async size() {
			let total = 0;
			try {
				for (const name of await fs.promises.readdir(dir)) {
					total += (await fs.promises.stat(path.join(dir, name))).size;
				}
			} catch (err) {
				// Nothing kept.
			}
			return total;
		}
	};
}

module.exports = { pictureUrl, createImageCache };
