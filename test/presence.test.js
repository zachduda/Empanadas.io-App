'use strict';

const assert = require('assert');
const { createPresence, SEEN_FOR } = require('../lib/presence');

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

function harness(answer) {
	const t = { at: 1_700_000_000_000, here: true, asked: 0 };
	t.answer = answer || (() => t.at);
	t.presence = createPresence({
		isHere: () => t.here,
		markSeen: async () => { t.asked++; return t.answer(); },
		now: () => t.at
	});
	return t;
}

check('the site is told once, and again before it would count the player as gone', async () => {
	const t = harness();
	await t.presence.check();
	t.at += SEEN_FOR - 1;
	await t.presence.check();
	assert.strictEqual(t.asked, 1);
	t.at += 1;
	await t.presence.check();
	assert.strictEqual(t.asked, 2);
	assert.ok(SEEN_FOR < 600 * 1000);
});

check('nothing is said while the player is away', async () => {
	const t = harness();
	t.here = false;
	await t.presence.check();
	assert.strictEqual(t.asked, 0);
	t.here = true;
	await t.presence.check();
	assert.strictEqual(t.asked, 1);
});

check('a failed one is tried at the next check', async () => {
	const t = harness(() => null);
	await t.presence.check();
	t.answer = () => { throw new Error('offline'); };
	await t.presence.check();
	t.answer = () => t.at;
	await t.presence.check();
	await t.presence.check();
	assert.strictEqual(t.asked, 3);
});

check('the next account is not taken for the last one', async () => {
	const answers = [];
	const t = harness(() => new Promise((resolve) => answers.push(resolve)));
	const first = t.presence.check();
	await t.presence.check();
	assert.strictEqual(t.asked, 1, 'one at a time');
	t.presence.forget();
	const second = t.presence.check();
	assert.strictEqual(t.asked, 2);
	answers[0](t.at);
	await first;
	answers[1](null);
	await second;
	t.answer = () => t.at;
	await t.presence.check();
	assert.strictEqual(t.asked, 3);
});

check('a clock set back does not stop it', async () => {
	const t = harness();
	await t.presence.check();
	t.at -= 24 * 3600 * 1000;
	await t.presence.check();
	assert.strictEqual(t.asked, 2);
});

Promise.all(pending).then(() => {
	if (failures.length) {
		console.error('\n' + failures.length + ' presence check(s) failed');
		process.exit(1);
	}
	console.log('presence: all passed');
});
