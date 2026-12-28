'use strict';

const assert = require('assert');
const { EventEmitter } = require('events');
const { createCookieBridge } = require('../lib/cookiebridge');

const failures = [];
const flush = () => new Promise((resolve) => setImmediate(resolve));

async function check(what, fn) {
	try {
		await fn();
		console.log('  ok    ' + what);
	} catch (err) {
		failures.push(what + ': ' + err.message);
		console.log('  FAIL  ' + what + ' - ' + err.message);
	}
}

// As Electron's: an event for each change, none for removing what isn't there.
function jar() {
	const cookies = new Map();
	const events = new EventEmitter();
	return Object.assign(events, {
		cookies,
		get: async () => [...cookies.values()],
		set: async (d) => {
			const cookie = { name: d.name, value: d.value, domain: d.domain || new URL(d.url).hostname, path: d.path || '/', hostOnly: !d.domain };
			cookies.set(d.name, cookie);
			events.emit('changed', {}, cookie, 'explicit', false);
		},
		remove: async (_url, name) => {
			const cookie = cookies.get(name);
			if (!cookie) return;
			cookies.delete(name);
			events.emit('changed', {}, cookie, 'explicit', true);
		}
	});
}

const cookie = (value) => ({ url: 'https://empanadas.io/', name: 'UAK', value });

(async () => {
	await check('a change on either side reaches the other, once', async () => {
		const a = jar(), b = jar();
		let sets = 0;
		for (const one of [a, b]) one.on('changed', () => sets++);
		createCookieBridge(a, b).start();
		await a.set(cookie('1'));
		await flush();
		assert.strictEqual(b.cookies.get('UAK').value, '1');
		await b.set(cookie('2'));
		await flush();
		assert.strictEqual(a.cookies.get('UAK').value, '2');
		await a.remove('', 'UAK');
		await flush();
		assert.ok(!b.cookies.has('UAK'));
		assert.strictEqual(sets, 6);
	});

	await check('a removal with nothing to remove does not hide the next one', async () => {
		const a = jar(), b = jar();
		let clock = 1000;
		const bridge = createCookieBridge(a, b, { now: () => clock });
		await a.set(cookie('1'));
		bridge.start();
		await a.remove('', 'UAK');
		await flush();
		clock += 60000;
		await a.set(cookie('2'));
		await flush();
		await b.remove('', 'UAK');
		await flush();
		assert.ok(!a.cookies.has('UAK'), 'signed out in a game, still signed in on the screens');
	});

	if (failures.length) {
		console.error('\n' + failures.length + ' cookie bridge test(s) failed');
		process.exit(1);
	}
})();
