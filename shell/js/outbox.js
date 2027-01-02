// Messages written here that the site doesn't have yet, by conversation: one queue however often it is opened, so leaving and coming back sends none twice or out of order. They go one at a time, so the site stores them in the order written. What goes again by itself (held) keeps those after it waiting; what waits for the player (failed) doesn't.

// Seconds to the next try after the site's own trouble, and at least that long after one that didn't reach it.
const PAUSES = [5, 15, 45];
// One the site makes wait longer than this waits for the player.
const LONGEST_PAUSE = 300;
// Written longer ago than this, one doesn't arrive out of the blue.
const STALE_UNSENT = 600;
const WAITING = "Waiting for a connection. It sends once you're back online.";
// The site saying no (403).
const CLOSES = ['not_friends', 'blocked', 'unavailable', 'unverified', 'left', 'removed', 'alone'];

// What the player has to agree to before a message goes: as plain text, where this computer saw the conversation encrypted, or to a device added since the friend was verified.
export const CONSENT = ['encryption_off', 'devices_changed'];

// In the order written. One kept by an older version has only its second.
const writtenAt = (m) => m.at || (m.sent || 0) * 1000;
const byWritten = (a, b) => writtenAt(a) - writtenAt(b);

/*
 * kept(id) and keep(id, list): the unsent messages on this computer. post(q, m): sends one, as data.js act().
 * words(error, m, name, id): why it didn't go. letGo(m): its photo isn't needed here any more.
 * The screen (enter()): showing(q), redraw(), say(text), closed(reason), sent(m, message, src), add(message), ask(reason), done().
 */
export function createOutbox({ kept, keep, post, words, letGo, now = Date.now, later = (fn, ms) => setTimeout(fn, ms), cancel = (timer) => clearTimeout(timer) }) {
	const queues = new Map();
	let screen = null;
	const showing = (q) => !!screen && screen.showing(q);
	const isOld = (m) => (m.sent || 0) < now() / 1000 - STALE_UNSENT;

	function of(id) {
		if (!queues.has(id)) queues.set(id, { id, raw: id, name: '', list: [], ready: false, busy: false, held: null, timer: null, after: 0, lost: 0, tries: 0, asking: false, plainOk: false });
		return queues.get(id);
	}
	const save = (q, m) => keep(q.id, kept(q.id).filter((x) => x.nonce !== m.nonce).concat([m]).sort(byWritten));
	const forget = (q, m) => keep(q.id, kept(q.id).filter((x) => x.nonce !== m.nonce));

	function add(q, m) {
		q.list.push(m);
		save(q, m);
	}

	// What was kept from before joins in.
	function gather(q) {
		for (const m of kept(q.id)) {
			if (q.list.some((x) => x.nonce === m.nonce)) continue;
			const error = m.refused ? words({ code: m.refused }, m, q.name, q.id) : isOld(m) ? 'Not sent yet.' : null;
			q.list.push({ id: 0, nonce: m.nonce, from_me: true, text: m.text, sent: m.sent, at: m.at, reply_to: m.reply_to || null, photo: m.photo,
				state: error ? 'failed' : 'pending', error, stale: !!error, refused: m.refused });
		}
		q.list.sort(byWritten);
	}

	// Those the site has, though its answer was lost or is still on its way: shown once, not sent again.
	function arrived(q, messages) {
		const there = new Map(messages.filter((m) => m.from_me && m.nonce).map((m) => [m.nonce, m]));
		const unsent = new Map(kept(q.id).concat(q.list).map((m) => [m.nonce, m]));
		for (const [nonce, m] of unsent) {
			if (!there.has(nonce)) continue;
			settle(q, m, there.get(nonce));
			if (m.photo) letGo(m);
		}
	}
	function settle(q, m, message, src) {
		m.dropped = true;
		q.list = q.list.filter((x) => x !== m);
		forget(q, m);
		if (showing(q)) screen.sent(m, message, src);
	}

	async function send(q) {
		if (q.busy || !q.ready) return;
		q.busy = true;
		try {
			for (let m; !q.held && (m = q.list.find((x) => x.state === 'pending'));) {
				if (!showing(q) && isOld(m)) Object.assign(m, { state: 'failed', error: 'Not sent yet.', stale: true });
				else await deliver(q, m);
			}
		} finally {
			q.busy = false;
		}
	}

	async function deliver(q, m) {
		const result = (await post(q, m).catch(() => null)) || {};
		if (m.dropped) return;
		const message = result.ok && result.data && result.data.message;
		const error = result.error || {};
		if (message || error.code !== 'network') q.lost = 0;
		if (message) {
			q.tries = 0;
			q.plainOk = false;
			settle(q, m, message, result.data.src);
			if (showing(q)) screen.add(message);
			if (screen) screen.done();
		} else notSent(q, m, error);
		if (showing(q)) screen.redraw();
	}

	function notSent(q, m, error) {
		if (error.code === 'network') {
			q.after = now() + PAUSES[Math.min(q.lost++, PAUSES.length - 1)] * 1000;
			return hold(q, null, WAITING);
		}
		const tooMany = error.code === 'rate_limited';
		const pause = pauseAfter(error, m, q.tries);
		if (pause) {
			if (!tooMany) q.tries++;
			return hold(q, pause, tooMany ? "You're sending messages too quickly. It sends by itself in a moment." : 'Something went wrong on our end. Trying again soon.');
		}
		q.tries = 0;
		// Only the site saying no closes the box.
		const closes = error.status === 403 && CLOSES.includes(error.code);
		// refused: for good, so kept to read or delete but not sent again by itself.
		Object.assign(m, { state: 'failed', stale: false, asked: CONSENT.includes(error.code) ? error.code : null,
			refused: closes || [400, 404, 413].includes(error.status) ? error.code : undefined, error: words(error, m, q.name, q.id) });
		save(q, m);
		if (!showing(q)) return;
		if (closes) screen.closed(error.code);
		screen.say(m.error.startsWith('Not sent') ? m.error : 'Not sent. ' + m.error);
		if (m.asked) ask(q, m.asked);
	}

	// Seconds until one that didn't go goes again by itself, or null: it waits for the player.
	function pauseAfter(error, m, tries) {
		if (isOld(m)) return null;
		if (error.code === 'rate_limited') {
			const wait = Math.max(1, Number(error.retryAfter) || 60);
			return wait <= LONGEST_PAUSE ? wait : null;
		}
		return (error.status >= 500 || error.code === 'server') && tries < PAUSES.length ? PAUSES[tries] : null;
	}

	// Again in `seconds`, or once there's a connection (null): the system says so, or something else gets an answer, though not at once, as only this may be failing (after).
	function hold(q, seconds, why) {
		cancel(q.timer);
		q.held = why;
		q.timer = seconds === null ? null : later(() => resume(q), seconds * 1000);
		if (showing(q)) screen.say(why);
	}
	function resume(q) {
		cancel(q.timer);
		q.timer = q.held = null;
		send(q);
		if (showing(q)) screen.redraw();
	}

	// Asked once for every message refused for it, while their conversation shows.
	async function ask(q, reason) {
		if (q.asking || !showing(q)) return;
		q.asking = true;
		let agreed = false;
		try { agreed = await screen.ask(reason); } finally { q.asking = false; }
		if (!agreed) return;
		if (reason === 'encryption_off') q.plainOk = true;
		release(q, reason);
	}
	function release(q, reason) {
		for (const m of q.list) if (m.asked === reason) Object.assign(m, { state: 'pending', asked: null });
		send(q);
		if (showing(q)) screen.redraw();
	}

	return {
		of, add, gather, arrived, release,
		// The conversation is open and up to date: raw and name of who it is with.
		start(q, raw, name) {
			Object.assign(q, { raw, name: name || q.name, ready: true });
			send(q);
		},
		// It couldn't be reached, so there is nothing to try yet.
		wait(q) {
			if (q.busy || q.held || !q.list.some((m) => m.state === 'pending')) return;
			hold(q, null, WAITING);
			if (showing(q)) screen.redraw();
		},
		// In its place, and now, whatever it waited for.
		retry(q, m) {
			Object.assign(m, { state: 'pending', stale: false, asked: null });
			q.ready = true;
			resume(q);
		},
		discard(q, m) {
			m.dropped = true;
			q.list = q.list.filter((x) => x !== m);
			forget(q, m);
			if (m.photo) letGo(m);
		},
		// Deleted with their conversation.
		empty(id) {
			for (const m of kept(id)) if (m.photo) letGo(m);
			for (const m of of(id).list.splice(0)) m.dropped = true;
			keep(id, []);
		},
		// at: when the site last answered something else, or Infinity once the system says there is a connection.
		resumeWaiting(at) {
			for (const q of queues.values()) if (q.ready && q.held && !q.timer && q.after <= at) resume(q);
		},
		waiting: (q) => (q.held ? q.list.filter((m) => m.state === 'pending') : []),
		enter(next) { screen = next; },
		leave(was) { if (screen === was) screen = null; },
		// Signed out.
		clear() {
			for (const q of queues.values()) {
				cancel(q.timer);
				for (const m of q.list.splice(0)) m.dropped = true;
			}
			queues.clear();
		}
	};
}
