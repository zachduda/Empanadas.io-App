'use strict';

// shell/js/outbox.js and messagechecks.js: ES modules for the app's page, loaded here from source.

const assert = require('assert');
const fs = require('fs');
const path = require('path');

const failures = [];

async function check(what, fn) {
	try {
		await fn();
		console.log('  ok    ' + what);
	} catch (err) {
		failures.push(what + ': ' + err.message);
		console.log('  FAIL  ' + what + ' - ' + err.message);
	}
}

const load = (name) => import('data:text/javascript,' + encodeURIComponent(fs.readFileSync(path.join(__dirname, '..', 'shell', 'js', name), 'utf8')));
const settled = () => new Promise((resolve) => setImmediate(resolve));

(async () => {
	const { createOutbox } = await load('outbox.js');
	const { covers, noteText, notesOf } = await load('messagechecks.js');

	// A conversation that shows, a site that answers as `site` says, and a clock moved by tick().
	function setup({ kept = {}, open = true } = {}) {
		const t = { now: 1.8e12, timers: [], posts: [], said: [], sent: [], messages: [], asked: [], dropped: [], kept, closed: null, agree: true, open };
		t.site = (m) => ({ ok: true, data: { message: { id: 100 + t.posts.length, from_me: true, nonce: m.nonce, text: m.text } } });
		t.box = createOutbox({
			kept: (id) => t.kept[id] || [],
			keep: (id, list) => { t.kept[id] = list.map((m) => ({ nonce: m.nonce, text: m.text, sent: m.sent, at: m.at, refused: m.refused })); },
			post: async (q, m) => { t.posts.push([m.text, q.plainOk]); return t.site(m); },
			words: (error) => 'why ' + error.code,
			letGo: (m) => t.dropped.push(m.nonce),
			now: () => t.now,
			later: (fn, ms) => { const timer = { fn, at: t.now + ms }; t.timers.push(timer); return timer; },
			cancel: (timer) => { t.timers = t.timers.filter((x) => x !== timer); }
		});
		t.box.enter({
			showing: (q) => t.open && q.id === 'a', redraw() {}, say: (words) => t.said.push(words), closed: (reason) => { t.closed = reason; },
			sent: (m, message) => t.sent.push([m.text, message.id]), add: (m) => t.messages.push(m.text), ask: async (reason) => { t.asked.push(reason); await settled(); await settled(); return t.agree; }, done() {}
		});
		t.q = t.box.of('a');
		t.write = (text, nonce = text) => t.box.add(t.q, { id: 0, nonce, from_me: true, text, sent: Math.floor(t.now / 1000), at: t.now++, state: 'pending' });
		t.tick = async (seconds) => {
			t.now += seconds * 1000;
			const due = t.timers.filter((x) => x.at <= t.now);
			t.timers = t.timers.filter((x) => !due.includes(x));
			for (const timer of due) timer.fn();
			await settled();
		};
		t.states = () => t.q.list.map((m) => [m.text, m.state]);
		return t;
	}
	const refuse = (code, status, retryAfter) => () => ({ ok: false, error: { code, status, retryAfter } });

	await check('they go one at a time, in the order written', async () => {
		const t = setup();
		for (const words of ['one', 'two', 'three']) t.write(words);
		let going = 0;
		const site = t.site;
		t.site = async (m) => { assert.strictEqual(++going, 1, 'two at once'); await settled(); going--; return site(m); };
		t.box.start(t.q, 'A', 'Ana');
		for (let i = 0; i < 12; i++) await settled();
		assert.deepStrictEqual(t.messages, ['one', 'two', 'three']);
		assert.deepStrictEqual([t.q.list, t.kept.a], [[], []]);
	});

	await check('one sent too quickly goes by itself once the site says, and those after it wait', async () => {
		const t = setup();
		t.write('one');
		t.write('two');
		const site = t.site;
		t.site = refuse('rate_limited', 429, 7);
		t.box.start(t.q, 'A', 'Ana');
		await settled();
		assert.deepStrictEqual([t.posts.length, t.states()], [1, [['one', 'pending'], ['two', 'pending']]]);
		assert.deepStrictEqual(t.box.waiting(t.q).map((m) => m.text), ['one', 'two']);
		assert.match(t.q.held, /too quickly/);
		t.box.resumeWaiting(Infinity);
		await t.tick(6);
		assert.strictEqual(t.posts.length, 1, 'before its time');
		t.site = site;
		await t.tick(1);
		await settled();
		assert.deepStrictEqual([t.messages, t.box.waiting(t.q)], [['one', 'two'], []]);
	});

	await check('one the site makes wait longer than that waits for the player, and holds up nothing', async () => {
		const t = setup();
		t.write('one');
		t.write('two');
		const site = t.site;
		t.site = (m) => (m.text === 'one' ? refuse('rate_limited', 429, 3600)() : site(m));
		t.box.start(t.q, 'A', 'Ana');
		await settled();
		await settled();
		assert.deepStrictEqual([t.states(), t.messages, t.timers.length], [[['one', 'failed']], ['two'], 0]);
		assert.strictEqual(t.kept.a[0].refused, undefined, 'it can still go another day');
	});

	await check('the site\'s own trouble is tried again after 5, 15 and 45 seconds, then left to the player', async () => {
		const t = setup();
		t.write('one');
		t.site = refuse('server', 503);
		t.box.start(t.q, 'A', 'Ana');
		await settled();
		for (const pause of [5, 15, 45]) {
			assert.strictEqual(t.timers[0].at - t.now, pause * 1000);
			await t.tick(pause);
		}
		assert.deepStrictEqual([t.posts.length, t.states(), t.timers.length], [4, [['one', 'failed']], 0]);
	});

	await check('without a connection it waits for one, and longer each time when only this fails', async () => {
		const t = setup();
		t.write('one');
		const site = t.site;
		t.site = refuse('network');
		t.box.start(t.q, 'A', 'Ana');
		await settled();
		assert.match(t.q.held, /Waiting for a connection/);
		for (const pause of [5, 15, 45, 45]) {
			const { length } = t.posts;
			t.now += pause * 1000 - 1;
			t.box.resumeWaiting(t.now);
			await settled();
			assert.strictEqual(t.posts.length, length, 'too soon');
			t.now++;
			t.box.resumeWaiting(t.now);
			await settled();
			assert.strictEqual(t.posts.length, length + 1);
		}
		t.site = site;
		t.box.resumeWaiting(Infinity);
		await settled();
		assert.deepStrictEqual(t.messages, ['one'], 'at once when the system says there is one');
	});

	await check('left and come back to, nothing is sent twice; one from long ago isn\'t sent with the conversation closed', async () => {
		const t = setup();
		t.write('one');
		t.site = refuse('network');
		t.box.start(t.q, 'A', 'Ana');
		await settled();
		t.open = false;
		t.box.gather(t.q);
		assert.strictEqual(t.q.list.length, 1);
		t.now += 601000;
		t.box.resumeWaiting(Infinity);
		await settled();
		assert.deepStrictEqual([t.posts.length, t.states()], [1, [['one', 'failed']]]);
		assert.strictEqual(t.kept.a.length, 1, 'still kept');
	});

	await check('one to a group the player is no longer in waits, and closes the conversation', async () => {
		for (const reason of ['left', 'removed', 'alone']) {
			const t = setup();
			t.site = refuse(reason, 403);
			t.write('hello');
			t.box.start(t.q, 'A', 'Lunch');
			for (let i = 0; i < 4; i++) await settled();
			assert.deepStrictEqual([t.states(), t.q.list[0].refused, t.closed], [[['hello', 'failed']], reason, reason]);
		}
	});

	await check('what was kept joins in as written: refused and old ones wait for the player', async () => {
		const s = 1.8e9;
		const t = setup({ kept: { a: [{ nonce: 'n1', text: 'old', sent: s - 700, at: (s - 700) * 1000 }, { nonce: 'n2', text: 'refused', sent: s - 20, refused: 'blocked' }, { nonce: 'n3', text: 'recent', sent: s - 10, at: (s - 10) * 1000 }] } });
		t.write('now');
		t.box.gather(t.q);
		assert.deepStrictEqual(t.states(), [['old', 'failed'], ['refused', 'failed'], ['recent', 'pending'], ['now', 'pending']]);
		assert.strictEqual(t.q.list[1].error, 'why blocked');
		t.box.start(t.q, 'A', 'Ana');
		for (let i = 0; i < 4; i++) await settled();
		assert.deepStrictEqual(t.messages, ['recent', 'now']);
	});

	await check('one the site has already is shown once, though its answer was lost or is still on its way', async () => {
		const t = setup();
		t.write('one');
		let answer;
		t.site = () => new Promise((resolve) => { answer = resolve; });
		t.box.start(t.q, 'A', 'Ana');
		await settled();
		t.box.arrived(t.q, [{ id: 7, from_me: true, nonce: 'one' }, { id: 8, from_me: false, nonce: 'other' }]);
		assert.deepStrictEqual([t.q.list, t.kept.a, t.sent], [[], [], [['one', 7]]]);
		answer({ ok: true, data: { message: { id: 7, from_me: true, nonce: 'one' } } });
		await settled();
		assert.deepStrictEqual(t.messages, [], 'added again');
		const later = setup({ kept: { a: [{ nonce: 'n1', text: '📷 Photo', sent: 1.8e9, photo: { width: 1 } }] } });
		later.box.arrived(later.q, [{ id: 9, from_me: true, nonce: 'n1' }]);
		assert.deepStrictEqual([later.kept.a, later.dropped], [[], ['n1']]);
	});

	await check('what needs the player\'s say-so is asked once, for all of them', async () => {
		for (const reason of ['encryption_off', 'devices_changed']) {
			const t = setup();
			const site = t.site;
			t.agree = false;
			t.site = refuse(reason);
			t.write('one');
			t.write('two');
			t.box.start(t.q, 'A', 'Ana');
			for (let i = 0; i < 4; i++) await settled();
			assert.deepStrictEqual([t.asked, t.states()], [[reason], [['one', 'failed'], ['two', 'failed']]]);
			t.site = (m) => (m.text === 'one' && t.posts.length < 4 ? refuse(reason)() : site(m));
			t.agree = true;
			t.box.retry(t.q, t.q.list[0]);
			for (let i = 0; i < 9; i++) await settled();
			assert.deepStrictEqual(t.messages, ['one', 'two'], reason);
			assert.deepStrictEqual(t.posts.slice(-2).map((p) => p[1]), reason === 'encryption_off' ? [true, false] : [false, false], 'plain text only as agreed to');
		}
	});

	await check('the site saying no closes the box and keeps the message to read', async () => {
		const t = setup();
		t.write('one');
		t.site = refuse('not_friends', 403);
		t.box.start(t.q, 'A', 'Ana');
		await settled();
		assert.deepStrictEqual([t.closed, t.kept.a[0].refused, t.said], ['not_friends', 'not_friends', ['Not sent. why not_friends']]);
		const csrf = setup();
		csrf.write('one');
		csrf.site = refuse('csrf', 403);
		csrf.box.start(csrf.q, 'A', 'Ana');
		await settled();
		assert.deepStrictEqual([csrf.closed, csrf.kept.a[0].refused], [null, undefined]);
	});

	await check('deleted, erased or signed out, nothing comes back or goes', async () => {
		const t = setup();
		t.write('one');
		t.write('two');
		t.site = refuse('network');
		t.box.start(t.q, 'A', 'Ana');
		await settled();
		t.box.discard(t.q, t.q.list[0]);
		assert.deepStrictEqual([t.states(), t.kept.a.map((m) => m.text)], [[['two', 'pending']], ['two']]);
		t.box.empty('a');
		assert.deepStrictEqual([t.q.list, t.kept.a], [[], []]);
		t.write('three');
		let answer;
		t.site = () => new Promise((resolve) => { answer = resolve; });
		t.box.resumeWaiting(Infinity);
		await settled();
		t.box.clear();
		t.kept = {};
		answer({ ok: false, error: { code: 'network' } });
		await settled();
		assert.deepStrictEqual([t.kept, t.timers], [{}, []], 'kept for whoever signs in next');
	});

	await check('opened without a connection, those kept show waiting, and go once the conversation is there', async () => {
		const t = setup({ kept: { a: [{ nonce: 'n1', text: 'one', sent: 1.8e9, at: 1.8e12 }] } });
		t.box.gather(t.q);
		t.box.wait(t.q);
		t.box.resumeWaiting(Infinity);
		assert.deepStrictEqual([t.box.waiting(t.q).length, t.posts.length], [1, 0]);
		t.box.start(t.q, 'A', 'Ana');
		t.box.resumeWaiting(t.now);
		await settled();
		assert.deepStrictEqual(t.messages, ['one']);
	});

	await check('what doesn\'t add up about a message is said', () => {
		const at = 1.8e9;
		const m = (id, more) => Object.assign({ id, sent: at + id, ref: 1000 + id, encrypted: true, stamp: { time: at + id, own: 0, other: 0 } }, more);
		const notes = (list, on = true) => [...notesOf(list, on)];
		assert.deepStrictEqual(notes([m(1), m(2, { stamp: { time: at + 2, own: 1001, other: 1 } }), m(3, { stamp: null })]), []);
		assert.deepStrictEqual(notes([m(1, { encrypted: undefined, stamp: undefined }), m(2)]), [[1, ['plain']]]);
		assert.deepStrictEqual(notes([m(1, { encrypted: undefined, stamp: undefined })], false), []);
		assert.deepStrictEqual(notes([m(1, { stamp: { time: at + 601, own: 0, other: 0 } }), m(2, { stamp: { time: at + 603, own: 0, other: 0 } })]), [[2, ['time']]], 'only past a clock\'s drift');
		assert.deepStrictEqual(notes([m(1, { stamp: { time: at, own: 0, other: 1002 } }), m(2)]), [[1, ['order']]]);
		assert.deepStrictEqual(notes([m(1, { kind: 'e2ee_on', encrypted: undefined }), m(2, { deleted: true, encrypted: undefined })]), []);
		const [late, soon, other] = [3000, 2950, 9000].map((ago, i) => m(i + 1, { stamp: { time: at - ago, own: 0, other: 0 } }));
		const said = notesOf([late, soon, other], true);
		assert.deepStrictEqual([covers(said, late, soon), covers(said, soon, other)], [true, false], 'the same time is said once, another one too');
		assert.strictEqual(noteText('time', m(1), 'Ana', 'Friday'), "Ana's device says this was sent Friday.");
		assert.strictEqual(noteText('time', m(1, { from_me: true }), 'Ana', 'Friday'), 'Your device says this was sent Friday.');
	});

	if (failures.length) {
		console.error('\n' + failures.length + ' outbox check(s) failed:');
		for (const failure of failures) console.error('  ' + failure);
		process.exit(1);
	}
	console.log('\nAll outbox tests passed.');
})();
