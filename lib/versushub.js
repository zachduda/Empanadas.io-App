'use strict';

// The app's socket to the Tower Versus hub (the live service, live/src/hub.ts in the Empanadas-io repo) while signed in:
// friends see the app as online, and challenges and answers to them arrive as notes for main.js to show.
// The Tower page keeps its own socket for the match itself.

const PROTOCOL = 'versus.v1';
const PING = '{"t":"ping"}';
const PING_MS = 30 * 1000;
const RETRY_MS = [2000, 5000, 15000, 30000, 60000];
const OFF_MS = 10 * 60 * 1000;
const NOTES = new Set(['invite', 'invite_cancel', 'invite_expired', 'invite_declined', 'invite_accepted']);
const MATCH_ID = /^[A-Za-z0-9]{16}$/;

function parseNote(data) {
	let msg;
	try {
		msg = JSON.parse(String(data));
	} catch (err) {
		return null;
	}
	if (!msg || typeof msg !== 'object' || !NOTES.has(msg.t) || typeof msg.id !== 'string' || !MATCH_ID.test(msg.id)) return null;
	if (msg.t !== 'invite') return { t: msg.t, id: msg.id };
	const from = msg.from && typeof msg.from === 'object' ? msg.from : {};
	return {
		t: 'invite',
		id: msg.id,
		from: { uuid: String(from.uuid || ''), name: String(from.name || '').slice(0, 32) },
		expires: Number.isFinite(msg.expires) ? msg.expires : 0
	};
}

// ticket(): resolves { ticket, url } (versus.php action=ticket, hub=1), or rejects with an ApiError.
function createVersusHub({ ticket, onNote, WebSocketImpl = globalThis.WebSocket, setTimer = setTimeout, clearTimer = clearTimeout, setTick = setInterval, clearTick = clearInterval }) {
	let wanted = false;
	let ws = null;
	let opening = false;
	let retry = null;
	let ping = null;
	let tries = 0;

	function want(on) {
		on = !!on;
		if (on === wanted) return;
		wanted = on;
		if (on) {
			open();
		} else {
			if (retry) clearTimer(retry);
			retry = null;
			tries = 0;
			drop(1000);
		}
	}

	async function open() {
		if (!wanted || ws || opening || retry || !WebSocketImpl) return;
		opening = true;
		let t = null;
		let off = false;
		try {
			t = await ticket();
		} catch (err) {
			off = !!err && (err.code === 'unavailable' || err.code === 'signed_out');
		}
		opening = false;
		if (!wanted || ws) return;
		if (!t || typeof t.ticket !== 'string' || typeof t.url !== 'string' || !/^wss:\/\//.test(t.url)) {
			later(off ? OFF_MS : null);
			return;
		}
		let sock;
		try {
			sock = new WebSocketImpl(t.url, [PROTOCOL, t.ticket]);
		} catch (err) {
			later();
			return;
		}
		ws = sock;
		let heard = true;
		sock.addEventListener('open', () => {
			if (ws !== sock) return;
			tries = 0;
			ping = setTick(() => {
				if (ws !== sock || sock.readyState !== 1) return;
				// The hub answers every ping, so silence since the last one is a dead connection (after sleep, or another network).
				if (!heard) {
					drop(4000);
					later();
					return;
				}
				heard = false;
				sock.send(PING);
			}, PING_MS);
			if (ping && ping.unref) ping.unref();
		});
		sock.addEventListener('message', (e) => {
			if (ws !== sock) return;
			heard = true;
			const note = parseNote(e.data);
			if (note) onNote(note);
		});
		sock.addEventListener('close', () => {
			if (ws !== sock) return;
			drop();
			later();
		});
		sock.addEventListener('error', () => { /* a close follows */ });
	}

	function drop(code) {
		if (ping) clearTick(ping);
		ping = null;
		const sock = ws;
		ws = null;
		if (sock && code) {
			try {
				sock.close(code);
			} catch (err) {
				// closing already
			}
		}
	}

	function later(ms) {
		if (!wanted || retry) return;
		const wait = ms || RETRY_MS[Math.min(tries, RETRY_MS.length - 1)];
		tries += 1;
		retry = setTimer(() => {
			retry = null;
			open();
		}, wait);
		if (retry && retry.unref) retry.unref();
	}

	return {
		want,
		connected: () => !!ws && ws.readyState === 1
	};
}

module.exports = { createVersusHub, parseNote, PROTOCOL, PING, PING_MS, RETRY_MS, OFF_MS };
