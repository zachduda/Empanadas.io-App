'use strict';

// Answers the games' requests: the handler for protocol.handle('https') in the games' session (persist:play) only.
// Anything else goes to the network unchanged, and a static file the bundle didn't know is kept for next time.
// When the network is known to be down, it gets NETWORK_TIMEOUT instead of a dead connection's minute, so an offline game starts from the local save at once (as the site's html/sw.js does).
// A save (any POST) always gets its full time: the game gives up on it by itself, and cut short on a slow connection none ever landed.
// passThrough(request, signal) is injected (session.fetch() with bypassCustomProtocolHandlers in the app).

const fs = require('fs');

const NETWORK_TIMEOUT = 4000;
const DOWN_FOR = 15000;

function parseRange(header, size) {
	const match = /^bytes=(\d*)-(\d*)$/.exec(String(header || '').trim());
	if (!match || (match[1] === '' && match[2] === '')) return null;
	let start;
	let end;
	if (match[1] === '') {
		const suffix = Number(match[2]);
		if (!suffix) return 'unsatisfiable';
		start = Math.max(0, size - suffix);
		end = size - 1;
	} else {
		start = Number(match[1]);
		end = match[2] === '' ? size - 1 : Math.min(Number(match[2]), size - 1);
	}
	if (start >= size || start > end) return 'unsatisfiable';
	return { start, end };
}

async function readSlice(file, start, length) {
	const handle = await fs.promises.open(file, 'r');
	try {
		const buffer = Buffer.alloc(length);
		let read = 0;
		while (read < length) {
			const { bytesRead } = await handle.read(buffer, read, length - read, start + read);
			if (!bytesRead) break;
			read += bytesRead;
		}
		return buffer.subarray(0, read);
	} finally {
		await handle.close();
	}
}

async function serveEntry(entry, request) {
	let size = entry.size;
	try {
		size = (await fs.promises.stat(entry.path)).size;
	} catch (err) {
		return null;
	}
	const headers = new Headers();
	for (const [name, value] of Object.entries(entry.headers || {})) headers.set(name, value);
	if (!headers.has('content-type') && entry.type) headers.set('content-type', entry.type);
	headers.set('accept-ranges', 'bytes');
	// Disk is current; nothing should cache it as well.
	headers.set('cache-control', 'no-cache');
	headers.set('x-empanadas-app', 'local');

	const head = request.method === 'HEAD';
	const range = request.headers.get('range') ? parseRange(request.headers.get('range'), size) : null;
	if (range === 'unsatisfiable') {
		headers.set('content-range', 'bytes */' + size);
		return new Response(null, { status: 416, headers });
	}
	if (range) {
		const length = range.end - range.start + 1;
		headers.set('content-range', 'bytes ' + range.start + '-' + range.end + '/' + size);
		headers.set('content-length', String(length));
		return new Response(head ? null : await readSlice(entry.path, range.start, length), { status: 206, headers });
	}
	headers.set('content-length', String(size));
	return new Response(head ? null : await fs.promises.readFile(entry.path), { status: 200, headers });
}

const isSite = (url) => {
	try {
		return /(^|\.)empanadas\.io$/.test(new URL(url).hostname);
	} catch (err) {
		return false;
	}
};

function createGameHandler({ bundle, passThrough, online = () => true, now = () => Date.now(), log = () => {} }) {
	let downUntil = 0;

	const networkDown = () => !online() || now() < downUntil;
	const markDown = () => { downUntil = now() + DOWN_FOR; };
	const markUp = () => { downUntil = 0; };

	async function forward(request) {
		const down = networkDown();
		const abort = new AbortController();
		const reading = request.method === 'GET' || request.method === 'HEAD';
		const timer = down && reading ? setTimeout(() => abort.abort(), NETWORK_TIMEOUT) : null;
		let res;
		try {
			res = await passThrough(request, abort.signal);
		} catch (err) {
			// A blocked ad, a request the page gave up on or one cut short here says nothing about the network.
			if (isSite(request.url) && !abort.signal.aborted && !(request.signal && request.signal.aborted)) markDown();
			return Response.error();
		} finally {
			if (timer) clearTimeout(timer);
		}
		markUp();
		if (request.method === 'GET' && res.status === 200 && bundle.isEligible(request.url)) {
			let copy = null;
			try {
				copy = res.clone();
			} catch (err) {
				copy = null;
			}
			if (copy) bundle.learn(request.url, copy).catch((err) => log('[games] could not keep ' + request.url + ': ' + err.message));
		}
		return res;
	}

	return async function handle(request) {
		if (request.method === 'GET' || request.method === 'HEAD') {
			const entry = bundle.lookup(request.url);
			if (entry) {
				try {
					const res = await serveEntry(entry, request);
					if (res) return res;
				} catch (err) {
					log('[games] could not read ' + request.url + ': ' + err.message);
				}
			}
		}
		return forward(request);
	};
}

module.exports = { NETWORK_TIMEOUT, DOWN_FOR, parseRange, serveEntry, createGameHandler };
