'use strict';

const assert = require('assert');
const { createVersusHub, parseNote, PROTOCOL, PING, PING_MS, RETRY_MS, OFF_MS } = require('../lib/versushub');

const failures = [];
const pending = [];

function check(what, fn) {
	pending.push(Promise.resolve().then(fn).then(() => {
		console.log('  ok    ' + what);
	}, (err) => {
		failures.push(what + ': ' + err.message);
		console.log('  FAIL  ' + what + ' - ' + err.message);
	}));
}

const ID = 'AbCdEfGh12345678';
const flush = () => new Promise((resolve) => setImmediate(resolve));

function harness({ tickets } = {}) {
	const sockets = [];
	const timers = [];
	const ticks = [];
	const notes = [];
	let asked = 0;
	class FakeSocket {
		constructor(url, protocols) {
			this.url = url;
			this.protocols = protocols;
			this.readyState = 0;
			this.sent = [];
			this.closed = null;
			this.listeners = {};
			sockets.push(this);
		}
		addEventListener(type, fn) { (this.listeners[type] = this.listeners[type] || []).push(fn); }
		emit(type, e) { (this.listeners[type] || []).forEach((fn) => fn(e || {})); }
		send(text) { this.sent.push(text); }
		close(code) { this.closed = code; this.readyState = 3; }
		up() { this.readyState = 1; this.emit('open'); }
		down() { this.readyState = 3; this.emit('close', { code: 1006 }); }
	}
	const hub = createVersusHub({
		ticket: () => {
			const next = (tickets || [])[asked] || { ticket: 't' + asked, url: 'wss://empanadas.io/live/hub' };
			asked += 1;
			return next instanceof Error ? Promise.reject(next) : Promise.resolve(next);
		},
		onNote: (n) => notes.push(n),
		WebSocketImpl: FakeSocket,
		setTimer: (fn, ms) => { const t = { fn, ms, on: true }; timers.push(t); return t; },
		clearTimer: (t) => { t.on = false; },
		setTick: (fn, ms) => { const t = { fn, ms, on: true }; ticks.push(t); return t; },
		clearTick: (t) => { t.on = false; }
	});
	const fire = () => {
		const t = timers.filter((x) => x.on).pop();
		t.on = false;
		t.fn();
		return t.ms;
	};
	return { hub, sockets, timers, ticks, notes, fire, asked: () => asked };
}

check('it connects with a hub ticket on the Versus subprotocol only when wanted', async () => {
	const t = harness();
	await flush();
	assert.strictEqual(t.sockets.length, 0);
	t.hub.want(true);
	await flush();
	assert.strictEqual(t.sockets.length, 1);
	assert.deepStrictEqual(t.sockets[0].protocols, [PROTOCOL, 't0']);
	t.hub.want(true);
	await flush();
	assert.strictEqual(t.sockets.length, 1, 'asking twice opens one socket');
	t.sockets[0].up();
	assert.ok(t.hub.connected());
});

check('it pings to stay on, and stops when not wanted', async () => {
	const t = harness();
	t.hub.want(true);
	await flush();
	t.sockets[0].up();
	const ping = t.ticks.find((x) => x.on);
	assert.strictEqual(ping.ms, PING_MS);
	ping.fn();
	assert.deepStrictEqual(t.sockets[0].sent, [PING]);
	t.hub.want(false);
	assert.strictEqual(t.sockets[0].closed, 1000);
	assert.ok(!ping.on && !t.hub.connected());
	t.sockets[0].down();
	assert.strictEqual(t.timers.filter((x) => x.on).length, 0, 'a socket it closed is not retried');
});

check('a socket the hub stopped answering is dropped and opened again', async () => {
	const t = harness();
	t.hub.want(true);
	await flush();
	const s = t.sockets[0];
	s.up();
	const ping = t.ticks.find((x) => x.on);
	ping.fn();
	s.emit('message', { data: '{"t":"pong"}' });
	ping.fn();
	assert.ok(t.hub.connected(), 'dropped though the hub answered');
	ping.fn();
	assert.ok(s.closed && !ping.on && !t.hub.connected());
	s.down();
	assert.strictEqual(t.fire(), RETRY_MS[0]);
	await flush();
	assert.strictEqual(t.sockets.length, 2);
	assert.strictEqual(t.timers.filter((x) => x.on).length, 0, 'its close is retried too');
});

check('a dropped socket comes back, slower each time, and from the start once up', async () => {
	const t = harness();
	t.hub.want(true);
	await flush();
	t.sockets[0].down();
	assert.strictEqual(t.fire(), RETRY_MS[0]);
	await flush();
	t.sockets[1].down();
	assert.strictEqual(t.fire(), RETRY_MS[1]);
	await flush();
	t.sockets[2].up();
	t.sockets[2].down();
	assert.strictEqual(t.fire(), RETRY_MS[0]);
	await flush();
	assert.strictEqual(t.sockets.length, 4);
});

check('no ticket waits; Versus off or signed out waits long', async () => {
	const off = Object.assign(new Error('off'), { code: 'unavailable' });
	const t = harness({ tickets: [new Error('network'), off, { ticket: 'x', url: 'https://not-a-socket' }] });
	t.hub.want(true);
	await flush();
	assert.strictEqual(t.fire(), RETRY_MS[0]);
	await flush();
	assert.strictEqual(t.fire(), OFF_MS);
	await flush();
	assert.strictEqual(t.sockets.length, 0, 'only a wss:// address is opened');
	t.hub.want(false);
	assert.strictEqual(t.timers.filter((x) => x.on).length, 0);
});

check('not wanted any more while the ticket is on its way: nothing opens', async () => {
	const t = harness();
	t.hub.want(true);
	t.hub.want(false);
	await flush();
	assert.strictEqual(t.sockets.length, 0);
});

check('the notes it passes on, and only those', async () => {
	const t = harness();
	t.hub.want(true);
	await flush();
	const s = t.sockets[0];
	s.up();
	s.emit('message', { data: JSON.stringify({ t: 'invite', id: ID, from: { uuid: 'ab', name: 'ana', pfp: '/x.png' }, expires: 99 }) });
	s.emit('message', { data: JSON.stringify({ t: 'invite_cancel', id: ID, extra: 1 }) });
	s.emit('message', { data: JSON.stringify({ t: 'presence', u: 'ab', on: true }) });
	s.emit('message', { data: JSON.stringify({ t: 'invite', id: 'nope' }) });
	s.emit('message', { data: '{"t":"pong"}' });
	s.emit('message', { data: 'junk' });
	assert.deepStrictEqual(t.notes, [
		{ t: 'invite', id: ID, from: { uuid: 'ab', name: 'ana' }, expires: 99 },
		{ t: 'invite_cancel', id: ID }
	]);
});

check('parseNote is careful with what it is given', () => {
	assert.strictEqual(parseNote(null), null);
	assert.strictEqual(parseNote('[]'), null);
	assert.deepStrictEqual(parseNote(JSON.stringify({ t: 'invite', id: ID, from: 5 })), { t: 'invite', id: ID, from: { uuid: '', name: '' }, expires: 0 });
	assert.strictEqual(parseNote(JSON.stringify({ t: 'invite', id: ID, from: { name: 'x'.repeat(80) } })).from.name.length, 32);
	for (const t of ['invite_expired', 'invite_declined', 'invite_accepted']) assert.deepStrictEqual(parseNote(JSON.stringify({ t, id: ID })), { t, id: ID });
});

Promise.all(pending).then(() => {
	if (failures.length) {
		console.error('\n' + failures.length + ' versus hub test(s) failed');
		process.exit(1);
	}
});
