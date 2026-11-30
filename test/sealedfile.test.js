'use strict';

// lib/sealedfile.js and what lib/dmcache.js keeps with it: locked on disk where the keychain is.

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { createSealer } = require('../lib/sealedfile');
const { createMessageCache } = require('../lib/dmcache');

const failures = [];
function check(what, fn) {
	try {
		fn();
		console.log('  ok    ' + what);
	} catch (err) {
		failures.push(what + ': ' + err.message);
		console.log('  FAIL  ' + what + ' - ' + err.message);
	}
}

// Reversible, and nothing like the words: enough to tell sealed from plain.
const keychain = (on = true) => ({
	isEncryptionAvailable: () => on,
	encryptString: (text) => Buffer.from(Buffer.from(text, 'utf8').toString('hex').split('').reverse().join(''), 'utf8'),
	decryptString: (buf) => Buffer.from(buf.toString('utf8').split('').reverse().join(''), 'hex').toString('utf8')
});

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'sealed-'));
const ME = 'ab'.repeat(16), YOU = 'cd'.repeat(16);

check('written sealed, read back', () => {
	const s = createSealer(keychain());
	const file = path.join(dir, 'a.json');
	assert.ok(s.write(file, { hi: 'secret words' }));
	const raw = fs.readFileSync(file, 'utf8');
	assert.ok(!raw.includes('secret'));
	assert.deepStrictEqual(Object.keys(JSON.parse(raw)), ['sealed']);
	assert.deepStrictEqual(s.read(file), { hi: 'secret words' });
});

check('no keychain: plain, and a plain file from before still reads', () => {
	const file = path.join(dir, 'b.json');
	createSealer(keychain(false)).write(file, { hi: 1 });
	assert.deepStrictEqual(JSON.parse(fs.readFileSync(file, 'utf8')), { hi: 1 });
	assert.deepStrictEqual(createSealer(keychain()).read(file), { hi: 1 });
});

check('sealed but the keychain is away now: the fallback, not garbage', () => {
	const file = path.join(dir, 'c.json');
	createSealer(keychain()).write(file, { hi: 1 });
	assert.strictEqual(createSealer(keychain(false)).read(file, 'none'), 'none');
});

check('conversations kept sealed', () => {
	const cache = createMessageCache(path.join(dir, 'Messages'), createSealer(keychain()));
	cache.record(ME, YOU, { messages: [{ id: 1, text: 'hello there' }], has_more: false });
	const raw = fs.readFileSync(path.join(dir, 'Messages', ME, YOU + '.json'), 'utf8');
	assert.ok(!raw.includes('hello'));
	const again = createMessageCache(path.join(dir, 'Messages'), createSealer(keychain()));
	assert.strictEqual(again.thread(ME, YOU).messages[0].text, 'hello there');
});

check('drafts and unsent kept, only their keys, gone at clear', () => {
	const cache = createMessageCache(path.join(dir, 'Kept'), createSealer(keychain()));
	cache.keep({ ['dm-drafts:' + ME]: '{"x":"draft words"}', 'dm-unsent': '{}', other: 'no', 'dm-drafts:bad': 'no' });
	assert.ok(!fs.readFileSync(path.join(dir, 'Kept', 'kept.json'), 'utf8').includes('draft words'));
	assert.deepStrictEqual(Object.keys(cache.kept()).sort(), ['dm-drafts:' + ME, 'dm-unsent']);
	cache.clear();
	assert.deepStrictEqual(cache.kept(), {});
});

check('once every earlier message is sealed, a copy still holding plain text goes', () => {
	const cache = createMessageCache(path.join(dir, 'Plain'), createSealer(keychain()));
	cache.record(ME, YOU, { messages: [{ id: 1, text: 'old words', cipher: null }, { id: 2, text: 'more', cipher: null }], has_more: false });
	cache.record(ME, YOU, { messages: [{ id: 2, cipher: '{"v":3}' }], has_more: true, e2ee: { on: true }, plain_left: 3 });
	assert.strictEqual(cache.thread(ME, YOU).messages.length, 2, 'kept while some are still plain on the site');
	cache.record(ME, YOU, { messages: [{ id: 2, cipher: '{"v":3}' }], has_more: true, e2ee: { on: true }, plain_left: 0 });
	const kept = cache.thread(ME, YOU).messages;
	assert.deepStrictEqual(kept.map((m) => m.id), [2]);
	assert.ok(!JSON.stringify(kept).includes('old words'));
});

fs.rmSync(dir, { recursive: true, force: true });
if (failures.length) {
	console.log('\n' + failures.length + ' failed');
	process.exit(1);
}
console.log('\nAll sealed file tests passed.');
