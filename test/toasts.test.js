'use strict';

const assert = require('assert');
const { toastXml, tagOf, createKept, HELD, KEEP } = require('../lib/toasts');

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

function memory() {
	let state = {};
	return { get: () => JSON.parse(JSON.stringify(state)), set: (p) => { state = Object.assign({}, state, p); }, reset: () => { state = {}; } };
}

const unescape = (s) => s.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&amp;/g, '&');
const attrs = (xml, name) => [...xml.matchAll(new RegExp(' ' + name + '="([^"]*)"', 'g'))].map((m) => unescape(m[1]));

check('a click says which notification it was, and so do its answers', () => {
	const xml = toastXml({ id: 'friend-ab12', title: 'Friend Request', body: 'Ana wants to be your friend.', actions: ['Accept', 'Decline'] });
	assert.deepStrictEqual(attrs(xml, 'launch'), ['type=click&tag=friend-ab12']);
	assert.deepStrictEqual(attrs(xml, 'arguments'), ['type=action&action=0&tag=friend-ab12', 'type=action&action=1&tag=friend-ab12']);
	assert.ok([...attrs(xml, 'launch'), ...attrs(xml, 'arguments')].every((args) => tagOf(args) === 'friend-ab12'));
	assert.ok(!xml.includes('<input'));
});

check('a reply has its box, under the name Electron reads', () => {
	const xml = toastXml({ id: 'n1', title: 'Ana', body: 'hi', actions: ['Mark as Read'], reply: true });
	assert.ok(xml.includes('<input id="reply" type="text"') && xml.includes('hint-inputId="reply"'));
	assert.ok(attrs(xml, 'arguments').includes('type=reply&tag=n1'));
});

check('words from players stay words', () => {
	const xml = toastXml({ id: 'n1', title: '"A" & <b>', body: '</text><action/>\u0000\u0007\ud800 ok', picture: "C:\\Users\\O'Neil & Co\\p.png" });
	assert.ok(xml.includes('<text>&quot;A&quot; &amp; &lt;b&gt;</text>'));
	assert.ok(xml.includes('<text>&lt;/text&gt;&lt;action/&gt;\ufffd ok</text>'));
	assert.deepStrictEqual(attrs(xml, 'src'), ["C:\\Users\\O'Neil & Co\\p.png"]);
});

check('what is not one of ours has no name', () => {
	assert.strictEqual(tagOf(''), null);
	assert.strictEqual(tagOf(undefined), null);
	assert.strictEqual(tagOf('type=click'), null);
});

check('what one was about is there after a restart, once, for as long as Windows keeps it', () => {
	const store = memory();
	const clock = { at: 1000 };
	const make = () => createKept({ store, now: () => clock.at });
	make().keep('a', { route: { screen: 'friends' }, about: { friend: { id: '1', name: 'Ana' } } });
	make().keep('b', { route: { screen: 'home' } });
	assert.deepStrictEqual(make().take('a').about, { friend: { id: '1', name: 'Ana' } });
	assert.strictEqual(make().take('a'), null);
	clock.at += KEEP;
	assert.strictEqual(make().take('b'), null);
	for (let i = 0; i < HELD + 5; i++) make().keep('n' + i, {});
	assert.strictEqual(store.get().notes.length, HELD);
	make().clear();
	assert.strictEqual(make().take('n20'), null);
});

if (failures.length) {
	console.error('\n' + failures.length + ' toast check(s) failed');
	process.exit(1);
}
