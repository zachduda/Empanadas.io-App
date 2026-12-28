'use strict';

// Files are found step by step as the iOS app does (OfflineAssets.swift): each page, what it names, what the stylesheets and scripts name, plus paths Spin builds in script. Any other file a game asks for is kept when first fetched (learn()).
// Kept current with conditional requests (usually a page of 304s). Files are stored by content hash and the index is replaced in one rename, so an interrupted sync leaves a working copy. Plain Node: fetch is injected.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const jsonfile = require('./jsonfile');

const SITE = 'https://empanadas.io';
const APP_HOST = 'empanadas.io';
const FONT_CSS_HOST = 'fonts.googleapis.com';
const FONT_FILE_HOST = 'fonts.gstatic.com';

const INDEX_VERSION = 1;

const GAMES = Object.freeze({ spin: '/spin', flappy: '/flappy', tower: '/tower', goop: '/goop' });

// One key per page however it was asked for (/spin?au=1, /spin.html); as html/sw.js's PAGES.
const PAGES = Object.freeze({
	'/spin': '/spin', '/spin.html': '/spin',
	'/flappy': '/flappy', '/flappy.html': '/flappy',
	'/tower': '/tower', '/tower.html': '/tower',
	'/goop': '/goop', '/goop.html': '/goop'
});

// Files a game builds the path of in script (OfflineAssets.builtInScript) and the rest of the site worker's PRECACHE list (html/sw.js). Missing ones are learnt on first online use.
const SEEDS = Object.freeze([
	'/favicon.ico',
	'/Content/Sounds/button.mp3',
	'/Content/Sounds/error.wav',
	'/Content/Sounds/soundtoggle.mp3',
	'/Content/Sounds/gameoversound.mp3',
	'/Content/Sounds/flappy_ost_mid.mp3',
	'/Content/Sounds/flappy_ost_mid_100.mp3',
	'/Content/Sounds/SpinGame/achievement.mp3',
	'/Content/Sounds/SpinGame/cheating_alert.mp3',
	'/Content/Sounds/SpinGame/cheating_confirmed.mp3',
	'/Content/Sounds/SpinGame/extinguish.mp3',
	'/Content/Sounds/SpinGame/golden.mp3',
	'/Content/Sounds/SpinGame/golden_active.mp3',
	'/Content/Sounds/SpinGame/locked.mp3',
	'/Content/Sounds/SpinGame/menu.mp3',
	'/Content/Sounds/SpinGame/prestige.mp3',
	'/Content/Sounds/SpinGame/smokealarm.mp3',
	'/Content/Sounds/SpinGame/timetravel.mp3',
	'/Content/Sounds/SpinGame/zap.mp3',
	...[1, 2, 3, 4, 5, 6, 7, 8, 9].map((n) => '/Content/Sounds/SpinGame/Speenz/' + n + '.mp3'),
	'/Content/Images/empanada.webp',
	'/Content/Images/blank.png',
	'/Content/Images/SpinGame/burnt_empanada.png',
	'/Content/Images/SpinGame/golden_empanada.png',
	'/Content/Images/SpinGame/fire.png',
	'/Content/Images/SpinGame/smokealarm.png',
	'/Content/Images/SpinGame/extinguisher.png',
	...[1, 2, 3].map((n) => '/Content/Images/SpinGame/Medals/' + n + '.png'),
	...[4, 5, 6].map((n) => '/Content/Images/SpinGame/Medals/' + n + '.gif'),
	'/Content/Images/Jeff/jeff.png',
	'/Content/Images/Jeff/jeff.gif',
	'/Content/Images/Jeff/jeffbigneck.gif',
	'/Content/Images/Jeff/jeffcoffee.gif',
	'/Content/Images/Jeff/jeffhat.gif',
	'/Content/Images/Jeff/jeffhearts.gif',
	'/Content/Icons/pepper.png',
	'/Content/Icons/favicon-32x32.png'
]);

// Response headers kept with a file, including the pages' security headers, so the game runs under the same policy as from the site.
const KEPT_HEADERS = Object.freeze([
	'content-type', 'content-security-policy', 'content-security-policy-report-only',
	'referrer-policy', 'permissions-policy', 'x-content-type-options',
	'cross-origin-opener-policy', 'cross-origin-embedder-policy', 'cross-origin-resource-policy'
]);

const MAX_FILE = 25 * 1024 * 1024;
const CONCURRENCY = 6;
const REQUEST_TIMEOUT = 20 * 1000;
// A file nothing names any more is dropped once unused this long (an old spin.css?v=...).
const UNUSED_KEEP = 30 * 24 * 60 * 60 * 1000;

function parse(url) {
	try {
		const parsed = url instanceof URL ? new URL(url.href) : new URL(String(url));
		return parsed.protocol === 'https:' ? parsed : null;
	} catch (err) {
		return null;
	}
}

// Formats a stylesheet lists after woff2 for older browsers.
function isFallbackFont(pathname) {
	return /\.(ttf|otf|eot|woff)$/i.test(pathname);
}

function pageOf(parsed) {
	if (!parsed || parsed.hostname !== APP_HOST) return null;
	return Object.prototype.hasOwnProperty.call(PAGES, parsed.pathname) ? PAGES[parsed.pathname] : null;
}

function isEligible(url) {
	const parsed = parse(url);
	if (!parsed || parsed.username || parsed.password || parsed.port) return false;
	const p = parsed.pathname;
	switch (parsed.hostname) {
	case APP_HOST:
		if (pageOf(parsed)) return true;
		if (p === '/favicon.ico') return true;
		if (p.startsWith('/cdn-cgi/scripts/')) return true;
		return p.startsWith('/Content/') && !p.includes('..') && !isFallbackFont(p);
	case FONT_CSS_HOST:
		return p.startsWith('/css');
	case FONT_FILE_HOST:
		return p.length > 1 && !isFallbackFont(p);
	default:
		return false;
	}
}

// Without the fragment; a page under its one name, without the query.
function keyOf(url) {
	const parsed = parse(url);
	if (!parsed || !isEligible(parsed)) return null;
	parsed.hash = '';
	const page = pageOf(parsed);
	if (page) return SITE + page;
	return parsed.href;
}

function gameOfKey(key) {
	for (const [name, page] of Object.entries(GAMES)) if (key === SITE + page) return name;
	return null;
}

function extensionOf(key) {
	const parsed = parse(key);
	const match = parsed && /\.([a-z0-9]+)$/i.exec(parsed.pathname);
	return match ? match[1].toLowerCase() : '';
}

function kindOf(key, type) {
	const t = String(type || '').toLowerCase();
	if (gameOfKey(key) || t.startsWith('text/html')) return 'page';
	const parsed = parse(key);
	if (t.includes('css') || extensionOf(key) === 'css' || (parsed && parsed.hostname === FONT_CSS_HOST)) return 'css';
	if (t.includes('javascript') || extensionOf(key) === 'js') return 'js';
	return 'file';
}

function decodeEntities(value) {
	return value.replace(/&amp;/g, '&').replace(/&#38;/g, '&').replace(/&quot;/g, '"');
}

function firstGroups(regex, text) {
	const out = [];
	regex.lastIndex = 0;
	let match;
	while ((match = regex.exec(text)) !== null) {
		for (let i = 1; i < match.length; i++) {
			if (match[i] !== undefined) {
				out.push(match[i]);
				break;
			}
		}
	}
	return out;
}

function resolved(references, base) {
	const seen = new Set();
	const out = [];
	for (const raw of references) {
		const reference = String(raw).trim();
		if (!reference || /^(data|blob|javascript|mailto):/i.test(reference)) continue;
		let url;
		try {
			url = new URL(reference, base);
		} catch (err) {
			continue;
		}
		const key = keyOf(url);
		if (key && !seen.has(key)) {
			seen.add(key);
			out.push(key);
		}
	}
	return out;
}

const ATTRIBUTE = /\b(?:src|href)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/gi;
const CSS_URL = /url\(\s*(?:"([^"]*)"|'([^']*)'|([^\s"'()]+))\s*\)/gi;
const CSS_IMPORT = /@import\s+(?:"([^"]*)"|'([^']*)')/gi;
// A whole path under /Content/ with a picture, sound or font extension, in quotes; not a folder a script appends to.
const SCRIPT_PATH = /["'`](\/Content\/[A-Za-z0-9_\-./]+\.(?:png|gif|webp|jpe?g|svg|ico|mp3|wav|ogg|m4a|woff2|json))["'`]/gi;

function namedInPage(html, base) {
	return resolved(firstGroups(ATTRIBUTE, html).map(decodeEntities), base);
}

function namedInStylesheet(css, base) {
	const refs = firstGroups(CSS_URL, css).concat(firstGroups(CSS_IMPORT, css)).filter((reference) =>
		!reference.startsWith('#') && !(reference.includes('#') && /\.svg/i.test(reference)));
	return resolved(refs, base);
}

function namedInScript(js, base) {
	return resolved(firstGroups(SCRIPT_PATH, js), base);
}

function namedIn(key, type, text) {
	switch (kindOf(key, type)) {
	case 'page': return namedInPage(text, key);
	case 'css': return namedInStylesheet(text, key);
	case 'js': return namedInScript(text, key);
	default: return [];
	}
}

// What a game can't start without: its page and the site's scripts and stylesheets it names. Pictures and sounds are fetched online if missing.
function requiredBy(pageKey, html) {
	return namedInPage(html, pageKey).filter((key) => {
		const parsed = parse(key);
		const kind = kindOf(key, '');
		return parsed && parsed.hostname === APP_HOST && (kind === 'js' || kind === 'css');
	});
}

function sha256(buffer) {
	return crypto.createHash('sha256').update(buffer).digest('hex');
}

function keptHeaders(headers) {
	const out = {};
	for (const name of KEPT_HEADERS) {
		const value = headers && typeof headers.get === 'function' ? headers.get(name) : null;
		if (value) out[name] = value;
	}
	return out;
}

function createBundle({ dir, fetch, userAgent = () => '', now = () => Date.now(), log = () => {} }) {
	const filesDir = path.join(dir, 'files');
	const indexFile = path.join(dir, 'index.json');

	function emptyIndex() {
		return { version: INDEX_VERSION, files: {}, pages: {}, gone: [], syncedAt: 0, complete: false };
	}

	function loadIndex() {
		const saved = jsonfile.read(indexFile);
		if (!saved || saved.version !== INDEX_VERSION || typeof saved.files !== 'object') return emptyIndex();
		const index = Object.assign(emptyIndex(), saved);
		// A file the index names that is missing from disk is forgotten rather than served as an error.
		for (const [key, entry] of Object.entries(index.files)) {
			if (!entry || typeof entry.file !== 'string' || !/^[0-9a-f]{64}$/.test(entry.file) ||
				!fs.existsSync(path.join(filesDir, entry.file))) {
				delete index.files[key];
			}
		}
		return index;
	}

	let index = loadIndex();
	let syncing = null;
	let progress = { done: 0, total: 0 };
	let lastError = null;
	let triedAt = 0;
	let saveTimer = null;
	const listeners = new Set();

	function emit() {
		for (const fn of listeners) {
			try { fn(); } catch (err) { /* a listener's problem */ }
		}
	}

	function saveIndex() {
		if (saveTimer) {
			clearTimeout(saveTimer);
			saveTimer = null;
		}
		jsonfile.write(indexFile, index);
	}

	// Usage times change on every play, so write a little later in one go.
	function saveIndexSoon() {
		if (saveTimer) return;
		saveTimer = setTimeout(() => {
			saveTimer = null;
			jsonfile.write(indexFile, index);
		}, 5000);
		if (saveTimer.unref) saveTimer.unref();
	}

	// What learn() is storing and hasn't named in the index yet: collectGarbage() leaves it.
	const learning = new Set();

	async function storeBlob(buffer, hash = sha256(buffer)) {
		const target = path.join(filesDir, hash);
		if (!fs.existsSync(target)) {
			await fs.promises.mkdir(filesDir, { recursive: true });
			const temp = target + '.' + process.pid + '.' + crypto.randomBytes(4).toString('hex') + '.tmp';
			await fs.promises.writeFile(temp, buffer);
			await fs.promises.rename(temp, target);
		}
		return hash;
	}

	function entryFor(key, res, hash, size, extra) {
		return Object.assign({
			file: hash,
			size,
			type: res.headers.get('content-type') || '',
			headers: keptHeaders(res.headers),
			etag: res.headers.get('etag') || null,
			lastModified: res.headers.get('last-modified') || null,
			fetchedAt: now(),
			checkedAt: now()
		}, extra || {});
	}

	async function readText(entry) {
		try {
			return await fs.promises.readFile(path.join(filesDir, entry.file), 'utf8');
		} catch (err) {
			return '';
		}
	}

	const hasBlob = (hash) => fs.promises.access(path.join(filesDir, hash)).then(() => true, () => false);

	async function get(key, previous) {
		const headers = {};
		const ua = userAgent();
		if (ua) headers['User-Agent'] = ua;
		if (previous && previous.etag) headers['If-None-Match'] = previous.etag;
		if (previous && previous.lastModified) headers['If-Modified-Since'] = previous.lastModified;
		const abort = new AbortController();
		const timer = setTimeout(() => abort.abort(), REQUEST_TIMEOUT);
		try {
			const res = await fetch(key, {
				method: 'GET', headers, cache: 'no-store', credentials: 'omit', redirect: 'follow', signal: abort.signal
			});
			if (res.status !== 200) return { res, body: null };
			const length = Number(res.headers.get('content-length') || 0);
			if (length > MAX_FILE) return { res, body: null, tooBig: true };
			const body = Buffer.from(await res.arrayBuffer());
			if (body.length > MAX_FILE) return { res, body: null, tooBig: true };
			return { res, body };
		} finally {
			clearTimeout(timer);
		}
	}

	async function run() {
		const started = now();
		triedAt = started;
		const before = index;
		const files = {};
		const pages = {};
		const queue = [];
		const queued = new Set();
		// What the site answered 404 for: not ready-blocking, as it wouldn't be online either.
		const gone = new Set();
		let failed = 0;
		let answered = 0;
		let reachedPages = 0;

		const enqueue = (key) => {
			if (key && !queued.has(key)) {
				queued.add(key);
				queue.push(key);
			}
		};
		for (const page of Object.values(GAMES)) enqueue(SITE + page);
		for (const seed of SEEDS) enqueue(keyOf(SITE + seed));
		// Every kept file is rechecked, except one unused for a long while, which goes unless the crawl finds it named again.
		const stale = (entry) => now() - Math.max(entry.usedAt || 0, entry.fetchedAt || 0) > UNUSED_KEEP;
		for (const [key, entry] of Object.entries(before.files)) {
			if (!stale(entry)) enqueue(key);
		}

		progress = { done: 0, total: queue.length };
		emit();

		const handle = async (key) => {
			const kept = before.files[key];
			// One whose file has gone is fetched whole.
			const previous = kept && await hasBlob(kept.file) ? kept : null;
			let entry = null;
			let text = null;
			try {
				const { res, body } = await get(key, previous);
				if (res.status === 304 || res.status === 200 || res.status === 404 || res.status === 410) answered++;
				if (res.status === 304 && previous) {
					entry = Object.assign({}, previous, { checkedAt: now() });
					if (kindOf(key, entry.type) !== 'file') text = await readText(entry);
				} else if (res.status === 200 && body) {
					const hash = await storeBlob(body);
					entry = entryFor(key, res, hash, body.length);
					if (kept && kept.learnt) entry.learnt = true;
					if (kept && kept.usedAt) entry.usedAt = kept.usedAt;
					if (kindOf(key, entry.type) !== 'file') text = body.toString('utf8');
				} else if (res.status === 404 || res.status === 410) {
					gone.add(key);
					return;
				} else {
					failed++;
					entry = previous || null;
					if (entry && kindOf(key, entry.type) !== 'file') text = await readText(entry);
				}
			} catch (err) {
				failed++;
				entry = previous || null;
				if (entry && kindOf(key, entry.type) !== 'file') text = await readText(entry);
			}
			if (!entry) return;
			files[key] = entry;
			if (text) {
				for (const named of namedIn(key, entry.type, text)) enqueue(named);
				const game = gameOfKey(key);
				if (game) {
					pages[game] = requiredBy(key, text);
					reachedPages++;
				}
			}
		};

		let next = 0;
		const workers = Array.from({ length: CONCURRENCY }, async () => {
			while (next < queue.length) {
				const key = queue[next++];
				await handle(key);
				progress = { done: progress.done + 1, total: queue.length };
				if (progress.done % 10 === 0) emit();
			}
		});
		await Promise.all(workers);

		for (const [key, entry] of Object.entries(index.files)) {
			if (files[key]) continue;
			// The crawl didn't get everywhere, so it can't say what is still named.
			if (entry.learnt && (entry.fetchedAt || 0) >= started || failed && stale(entry) && !gone.has(key)) files[key] = entry;
		}

		const live = Object.values(GAMES).filter((page) => !gone.has(SITE + page)).length;
		index = {
			version: INDEX_VERSION,
			files,
			pages: Object.assign({}, before.pages, pages),
			gone: [...gone],
			// No answer at all isn't a check: it's still due.
			syncedAt: answered ? now() : before.syncedAt || 0,
			complete: failed === 0 && reachedPages > 0 && reachedPages >= live
		};
		saveIndex();
		lastError = failed ? failed + ' file' + (failed === 1 ? '' : 's') + " couldn't be updated" : null;
		await collectGarbage();
		log('[games] synced ' + Object.keys(files).length + ' files' + (failed ? ', ' + failed + ' failed' : ''));
		return status();
	}

	async function collectGarbage() {
		let names;
		try {
			names = await fs.promises.readdir(filesDir);
		} catch (err) {
			return;
		}
		const wanted = new Set(Object.values(index.files).map((e) => e.file));
		await Promise.all(names.map(async (name) => {
			if (wanted.has(name) || learning.has(name)) return;
			// A blob being written by learn() is still a .tmp.
			if (name.endsWith('.tmp')) {
				try {
					const stat = await fs.promises.stat(path.join(filesDir, name));
					if (now() - stat.mtimeMs < 60 * 1000) return;
				} catch (err) {
					return;
				}
			}
			await fs.promises.rm(path.join(filesDir, name), { force: true }).catch(() => {});
		}));
	}

	function gameReady(name) {
		const page = SITE + GAMES[name];
		if (!index.files[page]) return false;
		const required = index.pages && index.pages[name];
		if (!Array.isArray(required)) return false;
		const gone = new Set(Array.isArray(index.gone) ? index.gone : []);
		return required.every((key) => !!index.files[key] || gone.has(key));
	}

	function status() {
		const games = {};
		for (const name of Object.keys(GAMES)) games[name] = { ready: gameReady(name) };
		let bytes = 0;
		const blobs = new Set();
		for (const entry of Object.values(index.files)) {
			if (!blobs.has(entry.file)) {
				blobs.add(entry.file);
				bytes += entry.size || 0;
			}
		}
		return {
			games,
			files: Object.keys(index.files).length,
			bytes,
			syncedAt: index.syncedAt || 0,
			triedAt,
			complete: !!index.complete,
			syncing: !!syncing,
			progress: Object.assign({}, progress),
			lastError
		};
	}

	return {
		isEligible,
		keyOf,

		lookup(url) {
			const key = keyOf(url);
			if (!key) return null;
			const entry = index.files[key];
			if (!entry) return null;
			entry.usedAt = now();
			saveIndexSoon();
			return Object.assign({ key, path: path.join(filesDir, entry.file) }, entry);
		},

		// res is the game's answer (a clone).
		async learn(url, res) {
			const key = keyOf(url);
			if (!key || index.files[key] || !res || res.status !== 200) return false;
			const length = Number(res.headers.get('content-length') || 0);
			if (length > MAX_FILE) return false;
			const body = Buffer.from(await res.arrayBuffer());
			if (!body.length || body.length > MAX_FILE) return false;
			const hash = sha256(body);
			learning.add(hash);
			try {
				await storeBlob(body, hash);
				index.files[key] = entryFor(key, res, hash, body.length, { learnt: true, usedAt: now() });
			} finally {
				learning.delete(hash);
			}
			if (gameOfKey(key)) index.pages[gameOfKey(key)] = requiredBy(key, body.toString('utf8'));
			saveIndexSoon();
			emit();
			return true;
		},

		// A second call while one runs gets the same one.
		sync() {
			if (!syncing) {
				syncing = run().catch((err) => {
					lastError = err.code === 'ENOSPC' ? 'not enough space on this computer' : "the last check didn't finish";
					log('[games] sync failed: ' + err.message);
					return status();
				}).finally(() => {
					syncing = null;
					emit();
				});
				emit();
			}
			return syncing;
		},

		get syncing() { return syncing; },

		status,
		gameReady,

		async clear() {
			if (syncing) await syncing.catch(() => {});
			index = emptyIndex();
			if (saveTimer) clearTimeout(saveTimer);
			saveTimer = null;
			await fs.promises.rm(dir, { recursive: true, force: true }).catch(() => {});
			lastError = null;
			progress = { done: 0, total: 0 };
			emit();
		},

		onChange(fn) {
			listeners.add(fn);
			return () => listeners.delete(fn);
		},

		flush() { saveIndex(); }
	};
}

module.exports = {
	SITE, GAMES, PAGES, SEEDS, KEPT_HEADERS,
	isEligible, keyOf, gameOfKey, kindOf,
	namedInPage, namedInStylesheet, namedInScript, requiredBy,
	createBundle
};
