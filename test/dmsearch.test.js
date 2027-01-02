'use strict';

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const api = require('../lib/api');
const dme2ee = require('../lib/dme2ee');
const { createSealer } = require('../lib/sealedfile');
const { createSearchIndex, searchTerms, LIMIT } = require('../lib/dmsearch');

const failures = [];
const pending = [];
function check(what, fn) {
	const run = (async () => fn())().then(
		() => console.log('  ok    ' + what),
		(err) => { failures.push(what + ': ' + err.message); console.log('  FAIL  ' + what + ' - ' + err.message); });
	pending.push(run);
}

const ME = '11112222333344445555666677778888';
const THEM = 'ab12cd34000011112222333344445555';
const OTHER = 'ffffeeeeddddccccbbbbaaaa99998888';
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'dmsearch-'));
const keychain = {
	isEncryptionAvailable: () => true,
	encryptString: (text) => Buffer.from(Buffer.from(text, 'utf8').toString('hex').split('').reverse().join(''), 'utf8'),
	decryptString: (buf) => Buffer.from(buf.toString('utf8').split('').reverse().join(''), 'hex').toString('utf8')
};

check('terms are split on spaces, folded, without repeats, at most six', () => {
	assert.deepStrictEqual(searchTerms('  Café  CAFE tomorrow '), ['cafe', 'tomorrow']);
	assert.deepStrictEqual(searchTerms('a b c d e f g h'), ['a', 'b', 'c', 'd', 'e', 'f']);
	assert.strictEqual(searchTerms('   '), null);
	assert.strictEqual(searchTerms('x'.repeat(101)), null);
});

check('every word anywhere in a message, any case or accent, newest first, by conversation', () => {
	const index = createSearchIndex(path.join(dir, 'a'), undefined, { delay: 5 });
	index.add('42', THEM, { id: 3, text: 'Meet at the café tomorrow', sent: 30, from_me: true });
	index.add('42', THEM, { id: 5, text: 'cafe is closed', sent: 50, from_me: false });
	index.add('42', OTHER, { id: 4, text: 'CAFÉ downtown', sent: 40, from_me: false });
	assert.deepStrictEqual(index.search('42', 'cafe').results.map((r) => [r.id, r.player]), [[5, THEM], [4, OTHER], [3, THEM]]);
	assert.deepStrictEqual(index.search('42', 'cafe TOMORROW').results.map((r) => r.id), [3]);
	assert.deepStrictEqual(index.search('42', 'cafe', { player: THEM }).results.map((r) => r.id), [5, 3]);
	assert.deepStrictEqual(index.search('42', 'cafe', { before: 5, after: 3 }).results.map((r) => r.id), [4]);
	assert.deepStrictEqual(index.search('7', 'cafe').results, [], "another account's");
	assert.strictEqual(index.search('42', 'cafe').results[2].from_me, true);
});

check('an edit replaces the words, a delete takes them out, one that can\'t be opened is only counted', () => {
	const index = createSearchIndex(path.join(dir, 'b'), undefined, { delay: 5 });
	index.add('42', THEM, { id: 1, text: 'old words', sent: 1 });
	index.add('42', THEM, { id: 1, text: 'new words', sent: 1 });
	assert.deepStrictEqual(index.search('42', 'old').results, []);
	assert.strictEqual(index.search('42', 'new').results.length, 1);
	index.remove('42', THEM, 1);
	assert.deepStrictEqual(index.search('42', 'words').results, []);
	index.unreadable('42', THEM, 2);
	index.unreadable('42', THEM, 2);
	assert.strictEqual(index.search('42', 'anything').unsearchable, 1);
	index.add('42', THEM, { id: 2, text: 'opened after all', sent: 2 });
	assert.deepStrictEqual([index.search('42', 'opened').results.length, index.search('42', 'opened').unsearchable], [1, 0]);
});

check('kept locked on disk, read back, and gone from memory at sign-out', () => {
	const where = path.join(dir, 'c');
	const sealer = createSealer(keychain);
	const index = createSearchIndex(where, sealer, { delay: 5 });
	index.add('42', THEM, { id: 9, text: 'the secret plan', sent: 9 });
	index.person('42', THEM, { id: THEM, username: 'jeff', pfp: '/p.png' });
	index.setProgress('42', THEM, { before: 9, done: true, reached: 9 });
	index.flush();
	const raw = fs.readFileSync(path.join(where, '42', 'search.json'), 'utf8');
	assert.ok(!raw.includes('secret'), 'sealed, not plain');
	const again = createSearchIndex(where, sealer);
	const found = again.search('42', 'secret').results;
	assert.deepStrictEqual([found.length, found[0].who.username], [1, 'jeff']);
	assert.deepStrictEqual(again.progress('42', THEM), { before: 9, done: true, reached: 9 });
	again.add('42', THEM, { id: 40, text: 'opened on its own', sent: 40 });
	assert.strictEqual(again.progress('42', THEM).reached, 9, 'one opened later leaves a gap below it');
	const generation = again.generation;
	again.clear();
	assert.notStrictEqual(again.generation, generation);
});

check('past the limit, the oldest go, to a little under it', () => {
	const index = createSearchIndex(path.join(dir, 'd'), undefined, { delay: 5 });
	for (let i = 1; i <= LIMIT + 2; i++) index.add('42', THEM, { id: i, text: 'n' + i, sent: i });
	const ids = index.search('42', 'n', { limit: LIMIT + 5 }).results.map((r) => r.id);
	const kept = Math.floor(LIMIT * 0.95);
	assert.deepStrictEqual([ids.length, Math.min(...ids)], [kept + 1, LIMIT + 2 - kept]);
	index.clear();
});

async function encryptedSite() {
	const mine = await dme2ee.newDeviceKey(true);
	const theirs = await dme2ee.newDeviceKey(true);
	const devices = [{ device: mine.device, key: mine.publicKey }, { device: theirs.device, key: theirs.publicKey }];
	const cipher = await dme2ee.seal('see you at the café', devices, { from: theirs, sender: THEM, recipient: ME, nonce: 'nonce-search1' });
	const store = new Map([['42', { jwk: await dme2ee.exportPrivate(mine.privateKey), publicKey: mine.publicKey, device: mine.device }]]);
	const asked = [];
	const fetch = async (url, init = {}) => {
		const u = new URL(url);
		const reply = (body) => new Response(JSON.stringify(Object.assign({ ok: true, api: 1, csrf: 't' }, body)), { status: 200 });
		if (/account\.php/.test(u.pathname)) return reply({ account: { id: 42 } });
		if (init.body) return reply({ device: mine.device });
		asked.push(Object.fromEntries(u.searchParams));
		if (u.searchParams.get('search')) {
			return reply({ terms: ['cafe'], results: [{ with: { id: OTHER, username: 'ana' }, message: { id: 2, from_me: false, text: 'the cafe on main', cipher: null, sent: 20 } }],
				has_more: false, next: null, too_short: false, encrypted: [THEM], me: ME });
		}
		return reply({ with: { id: THEM, username: 'jeff', pfp: '/j.png' }, messages: [
			{ id: 7, from_me: false, text: 'locked', cipher, nonce: 'nonce-search1', sent: 70 },
			{ id: 8, from_me: false, text: 'locked', cipher: cipher.replace(/"c":"(.)/, (m, c) => '"c":"' + (c === 'A' ? 'B' : 'A')), nonce: 'nonce-search1', sent: 80 },
			{ id: 9, from_me: true, deleted: true, text: '', cipher: null, sent: 90 }
		], has_more: false, keys: { mine: [devices[0]], theirs: [devices[1]] }, e2ee: { on: true }, now: 100, me: ME });
	};
	return { store, asked, fetch };
}

check('an encrypted message is added to the index as it is opened; one that won\'t open is counted', async () => {
	const site = await encryptedSite();
	const index = createSearchIndex(path.join(dir, 'e'), undefined, { delay: 5 });
	index.add('42', THEM, { id: 9, text: 'deleted since', sent: 9 });
	const client = api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => site.store.get(a) || null, save: () => {} }, searchIndex: index });
	const thread = await client.thread(THEM);
	assert.strictEqual(thread.messages[0].text, 'see you at the café');
	const found = index.search('42', 'CAFE').results;
	assert.deepStrictEqual(found.map((r) => [r.id, r.text, r.who && r.who.username]), [[7, 'see you at the café', 'jeff']]);
	assert.strictEqual(index.search('42', 'cafe').unsearchable, 1);
	assert.deepStrictEqual(index.search('42', 'deleted').results, [], 'a deleted one leaves');
});

check('a search asks the site with the words and the conversation, and opens nothing it can\'t', async () => {
	const site = await encryptedSite();
	const client = api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => site.store.get(a) || null, save: () => {} } });
	const body = await client.searchMessages('  cafe  ', { id: THEM.toUpperCase(), before: 50 });
	assert.deepStrictEqual(site.asked.pop(), { search: 'cafe', groups: '1', with: THEM, before: '50' });
	assert.deepStrictEqual([body.results[0].message.text, 'cipher' in body.results[0].message, body.encrypted], ['the cafe on main', false, [THEM]]);
	await assert.rejects(client.searchMessages('   '), (e) => e.code === 'invalid');
});

check('once more can be opened, every conversation is walked again and what was unreadable is no longer counted', () => {
	const at = fs.mkdtempSync(path.join(dir, 'rewalk-'));
	const index = createSearchIndex(at);
	index.add(ME, THEM, { id: 5, text: 'kept words', sent: 5 });
	index.unreadable(ME, THEM, 4);
	index.setProgress(ME, THEM, { before: null, done: true, reached: 5 });
	const generation = index.generation;
	index.rewalk(ME);
	assert.deepStrictEqual(index.progress(ME, THEM), { before: null, done: false, reached: null });
	assert.notStrictEqual(index.generation, generation, 'a walk under way stops');
	const found = index.search(ME, 'kept');
	assert.deepStrictEqual([found.results.length, found.unsearchable], [1, 0]);
	index.rewalk('not an account');
});

check('a kept index missing its unreadable list still loads', () => {
	const at = fs.mkdtempSync(path.join(dir, 'odd-'));
	fs.mkdirSync(path.join(at, '42'));
	fs.writeFileSync(path.join(at, '42', 'search.json'), JSON.stringify({ convos: { [THEM]: { m: { 3: ['odd file', 3, 0] } } } }));
	const index = createSearchIndex(at);
	assert.strictEqual(index.search('42', 'odd').results.length, 1);
	index.unreadable('42', THEM, 2);
	assert.strictEqual(index.search('42', 'odd').unsearchable, 1);
});

check('deleting what the player sent in a conversation takes it out of search, theirs stays', () => {
	const index = createSearchIndex(fs.mkdtempSync(path.join(dir, 'mine-')));
	index.add(ME, THEM, { id: 1, text: 'my secret plan', sent: 1, from_me: true });
	index.add(ME, THEM, { id: 2, text: 'their secret reply', sent: 2, from_me: false });
	index.add(ME, OTHER, { id: 3, text: 'another secret', sent: 3, from_me: true });
	index.removeMine(ME, THEM);
	assert.deepStrictEqual(index.search(ME, 'secret').results.map((r) => r.id), [3, 2]);
	index.removeMine(ME, 'not a player');
	assert.strictEqual(index.search(ME, 'secret').results.length, 2);
});

Promise.all(pending).then(() => {
	fs.rmSync(dir, { recursive: true, force: true });
	if (failures.length) {
		console.log('\n' + failures.length + ' failed');
		process.exit(1);
	}
	console.log('\nAll message search tests passed.');
});
