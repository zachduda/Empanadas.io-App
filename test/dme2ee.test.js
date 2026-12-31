'use strict';

// lib/dme2ee.js: what a message says about when it was sent, codes friends compare, and history on a new device (grants, the recovery key under a PIN, pairing codes).

const assert = require('assert');
const crypto = require('crypto');
const dme2ee = require('../lib/dme2ee');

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
const ctx = { sender: ME, recipient: THEM, nonce: 'nonce-grant1' };
const ITER = 100000;
const listed = (k) => ({ device: k.device, key: k.publicKey });
const withGrant = (cipher, device, g) => {
	const data = JSON.parse(cipher);
	data.g = Object.assign({}, data.g || {}, { [device]: g });
	return JSON.stringify(data);
};

// The shortest thing whose header reads as a JPEG of 640 by 480.
const jpeg = Buffer.concat([Buffer.from([0xFF, 0xD8, 0xFF, 0xC0, 0, 17, 8, 1, 0xE0, 2, 0x80, 3, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1]), Buffer.alloc(3000, 'a'), Buffer.from([0xFF, 0xD9])]);

async function setup() {
	const old = await dme2ee.newDeviceKey(true);
	const theirs = await dme2ee.newDeviceKey(true);
	const fresh = await dme2ee.newDeviceKey(true);
	const cipher = await dme2ee.seal('from before', [listed(old), listed(theirs)], { from: old, ...ctx });
	return { old, theirs, fresh, cipher };
}

check('a reseal opens as one, with its key, and never as a message sealed when sent', async () => {
	const { old, theirs } = await setup();
	const made = await dme2ee.reseal('earlier', [listed(old), listed(theirs)], { from: old, ...ctx });
	assert.strictEqual(typeof made.key, 'string');
	const got = await dme2ee.opening(made.cipher, theirs, ctx);
	assert.strictEqual(got.resealed, true);
	assert.strictEqual(got.words, 'earlier');
	const plain = JSON.parse(made.cipher);
	delete plain.r;
	await assert.rejects(dme2ee.open(JSON.stringify(plain), theirs, ctx), (e) => e.message === 'bad_payload');
	await assert.rejects(dme2ee.open(JSON.stringify({ ...plain, r: true }), theirs, ctx), (e) => e.message === 'bad_payload');
	const sent = await dme2ee.opening(await dme2ee.seal('now', [listed(old), listed(theirs)], { from: old, ...ctx }), theirs, ctx);
	assert.strictEqual(sent.resealed, false);
});

check('a device added later can\'t open what was sent before it', async () => {
	const { fresh, cipher } = await setup();
	assert.strictEqual(dme2ee.reaches(cipher, fresh.device), false);
	await assert.rejects(dme2ee.open(cipher, fresh, ctx), (e) => e.message === 'not_for_device');
});

check('a grant from a device that opens it lets it', async () => {
	const { old, fresh, cipher } = await setup();
	const g = await dme2ee.grant(cipher, old, listed(fresh));
	const granted = withGrant(cipher, fresh.device, g);
	assert.strictEqual(dme2ee.reaches(granted, fresh.device), true);
	assert.strictEqual(await dme2ee.open(granted, fresh, ctx), 'from before');
	const o = await dme2ee.opening(granted, fresh, ctx);
	assert.strictEqual(o.franking.length > 0, true, 'franking still there for a report');
	assert.strictEqual(await dme2ee.sealedBy(granted), old.device, 'still traced to the device that sealed it');
	assert.strictEqual(o.granter, old.device, 'and says which key granted it, to check it is one of the player\'s');
	assert.strictEqual((await dme2ee.opening(granted, old, ctx)).granter, null, 'sealed for it, not granted');
	assert.strictEqual(await dme2ee.open(granted, old, ctx), 'from before', 'the others still open it as before');
});

check('a grant still checks who sent it to whom', async () => {
	const { old, fresh, cipher } = await setup();
	const granted = withGrant(cipher, fresh.device, await dme2ee.grant(cipher, old, listed(fresh)));
	await assert.rejects(dme2ee.open(granted, fresh, { ...ctx, nonce: 'nonce-other' }), (e) => e.message === 'bad_payload');
});

check('a grant opens only the envelope it was made for', async () => {
	const { old, theirs, fresh, cipher } = await setup();
	const g = await dme2ee.grant(cipher, old, listed(fresh));
	const other = await dme2ee.seal('something else', [listed(old), listed(theirs)], { from: old, ...ctx });
	await assert.rejects(dme2ee.open(withGrant(other, fresh.device, g), fresh, ctx), (e) => e.message === 'bad_payload');
});

check('a grant for one device doesn\'t open on another', async () => {
	const { old, theirs, fresh, cipher } = await setup();
	const g = await dme2ee.grant(cipher, old, listed(fresh));
	const stranger = await dme2ee.newDeviceKey(true);
	await assert.rejects(dme2ee.open(withGrant(cipher, stranger.device, g), stranger, ctx), (e) => e.message === 'bad_payload');
	await assert.rejects(dme2ee.open(withGrant(cipher, theirs.device, g), { ...theirs, device: 'x' }, ctx));
});

check('a damaged grant doesn\'t open', async () => {
	const { old, fresh, cipher } = await setup();
	const g = await dme2ee.grant(cipher, old, listed(fresh));
	const k = dme2ee.fromB64u(g.k);
	k[20] ^= 1;
	await assert.rejects(dme2ee.open(withGrant(cipher, fresh.device, { ...g, k: dme2ee.toB64u(k) }), fresh, ctx), (e) => e.message === 'bad_payload');
	await assert.rejects(dme2ee.open(withGrant(cipher, fresh.device, { ...g, s: listed(fresh).key }), fresh, ctx), (e) => e.message === 'bad_payload');
});

check('a grant opens only while the envelope names the device that sealed it', async () => {
	const { old, theirs, fresh } = await setup();
	const site = await dme2ee.newDeviceKey(true);
	const forged = await dme2ee.seal('not from them', [listed(old)], { from: site, ...ctx });
	const swapped = (g) => {
		const data = JSON.parse(withGrant(forged, fresh.device, g));
		data.spk = theirs.publicKey;
		data.k = { [theirs.device]: data.k[old.device] };
		return JSON.stringify(data);
	};
	const g = await dme2ee.grant(forged, old, listed(fresh));
	assert.strictEqual(await dme2ee.open(withGrant(forged, fresh.device, g), fresh, ctx), 'not from them', 'as it was sealed, it opens');
	assert.strictEqual(await dme2ee.sealedBy(swapped(g)), theirs.device, 'said to be theirs');
	await assert.rejects(dme2ee.open(swapped(g), fresh, ctx), (e) => e.message === 'bad_payload');
	const onward = await dme2ee.grant(withGrant(forged, fresh.device, g), fresh, listed(old));
	const again = JSON.parse(withGrant(forged, old.device, onward));
	again.spk = theirs.publicKey;
	again.k = {};
	await assert.rejects(dme2ee.open(JSON.stringify(again), old, ctx), (e) => e.message === 'bad_payload', 'nor through one granted on');
});

// Made before grants named the sealer.
const UNMARKED = '{"v":3,"epk":"BFsskjYgNlhlDBx5iqdLliYGyX3bNMrZfsVCC9DmC97YwoFsu51dEW_uQMOxzoSWcmTdrsZcUSE4btsKXc3v5fw","spk":"BLtpB907CqiincGiyxvy4T1nszxWzedgSWy2_aZEUveXVhSW_93GPdmvVs9XVKnRZdgr2Q687fJbyCEeK7ASh2M","c":"WfQcTl8N6KVXOgkAh3IgLpBkAYKdcVyAbJWIuQ0rttdHWv7MUmQxdbnHQCvD3yqgf08ukIhbUtvSVugzHIW2AulC-hRRQBreTAZ0uS4XHAQvNPrq_gTWRy6z5Cnmvh9Sb8uXfGIrWZpp-ulQsBWjQdHW8ANujWcukdT0AnYPtvG_iTnlj67iSYHdZJlqPpb_KL8fD5kX6DxryQzFxRv3zpoM8D7GbY5m75VoH8WGDSMKVQNnuYVetriRrd_Ih8dhXhC1OIKOEMJA0HDxPJQz0VxQCTlbDOJxWaQKVP47EqaMHpjtD97uUhR_iA6npRqS6u0t5cDvAlcHIdToOZutXi5zbwJHQ-3pj6iHGOWA6nBpKdVcV_CjlcExtcM","k":{"4c99760dc7df6106d5b10563e72f429e":"-XBvLS6TbZIj3pZCzSzEoj3IC05_duJ8qxEI1GIoVYVV0ru5Rr520yx6MqGyVQqfqawg4oBuhV4nFqwy","4fc2b2a343a91cebd683c607bcd1fc8a":"WT6GBzWomnyK0W1m0eLHvfFiFhxjDAjChaELM0dO5TnJOfm08XZOAxc7-m4l_hDyT-PYccrUiqeehQvP"},"m":"XR2DwaDqPsrQP3eOjwdeNGmoZ-pfYB-ZGsXYb5q6dkE","g":{"40af3336d8bcbedff74727cdc356a2c0":{"e":"BPDkxzDBZUD6WI-NrOUAUeeo2SWxcCOEjNuYwLeQSHcylx0l5L2OztJJK54pYTiP_X4KS6ELMmrsDRKDPqd3OWo","s":"BHnj9UbqOCk4OpDOaiFiYpyZbvCozjXxzb2o0zSiO_IYP1Q4SyNyMuhrqMjAMQYDazoAqs6mPCM7Ph-dGodQPtI","k":"syTxQVDFb3M8IYbocV3mM2JDZSxSSXMXPaRt8U4TpTV9xmoO9PYXda3Rcd53Y6KTN-QN1-hK676_K9T5"}}}';

check('a grant from before still opens, and one made through it doesn\'t vouch for the sealer', async () => {
	const made = { sender: THEM, recipient: '0123456789abcdef0123456789abcdef', nonce: 'nonce-grant1' };
	const ec = crypto.createECDH('prime256v1');
	ec.setPrivateKey(Buffer.from('y3JWD4s7wVqy8q1QF0ZINA6DTMp4O8fYC6RzQ754pyY=', 'base64'));
	const pub = ec.getPublicKey();
	const b64u = (b) => dme2ee.toB64u(new Uint8Array(b));
	const publicKey = b64u(pub);
	const key = { publicKey, device: await dme2ee.deviceId(publicKey), privateKey: await dme2ee.importPrivate({ kty: 'EC', crv: 'P-256', ext: true,
		d: b64u(ec.getPrivateKey()), x: b64u(pub.subarray(1, 33)), y: b64u(pub.subarray(33)) }) };
	assert.strictEqual(await dme2ee.open(UNMARKED, key, made), 'granted ✓');
	const next = await dme2ee.newDeviceKey(true);
	const ivs = [];
	for (let i = 0; i < 2; i++) {
		const g = await dme2ee.grant(UNMARKED, key, listed(next));
		assert.strictEqual(await dme2ee.open(withGrant(UNMARKED, next.device, g), next, made), 'granted ✓');
		const data = JSON.parse(withGrant(UNMARKED, next.device, g));
		data.spk = key.publicKey;
		ivs.push(await dme2ee.open(JSON.stringify(data), next, made).then(() => 'opened', (e) => e.message));
	}
	assert.deepStrictEqual(ivs, ['opened', 'opened'], 'known limit: nothing in it names the sealer');
});

check('only a device that opens it can grant it', async () => {
	const { fresh, cipher } = await setup();
	const stranger = await dme2ee.newDeviceKey(true);
	await assert.rejects(dme2ee.grant(cipher, stranger, listed(fresh)), (e) => e.message === 'not_for_device');
});

check('a grant goes only to the key its id names', async () => {
	const { old, fresh, cipher } = await setup();
	const stranger = await dme2ee.newDeviceKey(true);
	await assert.rejects(dme2ee.grant(cipher, old, { device: fresh.device, key: stranger.publicKey }), (e) => e.message === 'bad_key');
	await assert.rejects(dme2ee.grant(cipher, old, { device: fresh.device, key: 'nope' }), (e) => e.message === 'bad_key');
});

check('what was granted can be granted on (through the recovery key)', async () => {
	const { old, fresh, cipher } = await setup();
	const made = await dme2ee.newRecovery('482913', ITER);
	const toRecovery = withGrant(cipher, made.key.device, await dme2ee.grant(cipher, old, listed(made.key)));
	const onward = withGrant(toRecovery, fresh.device, await dme2ee.grant(toRecovery, made.key, listed(fresh)));
	assert.strictEqual(await dme2ee.open(onward, fresh, ctx), 'from before');
});

// The first second after the site stopped taking v1 and v2.
const OLD_UNTIL = Date.UTC(2026, 11, 20, 12) / 1000;

check('older envelopes take grants too', async () => {
	const { old, theirs, fresh } = await setup();
	const v1 = await dme2ee.seal('old style', [listed(old), listed(theirs)]);
	const granted = withGrant(v1, fresh.device, await dme2ee.grant(v1, old, listed(fresh)));
	assert.strictEqual(await dme2ee.open(granted, fresh, { ...ctx, sent: OLD_UNTIL - 1 }), 'old style');
});

check('an older envelope opens only as sent before the site stopped taking them', async () => {
	const { old, theirs, cipher } = await setup();
	const v1 = await dme2ee.seal('old style', [listed(old), listed(theirs)]);
	for (const sent of [OLD_UNTIL, undefined, null, 0, 'soon']) {
		await assert.rejects(dme2ee.open(v1, theirs, { ...ctx, sent }), (e) => e.message === 'bad_payload', String(sent));
		assert.strictEqual(await dme2ee.open(cipher, theirs, { ...ctx, sent }), 'from before', 'v3 says so itself');
	}
	assert.strictEqual(await dme2ee.open(v1, theirs, { ...ctx, sent: OLD_UNTIL - 1 }), 'old style');
});

check('a message says when it was sent and after which; one without says nothing', async () => {
	const { old, theirs, cipher } = await setup();
	assert.strictEqual((await dme2ee.opening(cipher, theirs, ctx)).stamp, null, 'as older apps make them');
	const stamp = { time: 1798700000, own: await dme2ee.reference(ctx), other: 0 };
	const made = await dme2ee.seal('now', [listed(old), listed(theirs)], { from: old, ...ctx, stamp });
	assert.deepStrictEqual((await dme2ee.opening(made, theirs, ctx)).stamp, stamp);
	const photo = await dme2ee.sealPhoto(jpeg);
	const pictured = await dme2ee.seal('now', [listed(old), listed(theirs)], { from: old, ...ctx, stamp, photo: photo.info });
	const got = await dme2ee.opening(pictured, theirs, ctx);
	assert.deepStrictEqual([got.stamp, got.photo.width], [stamp, 640], 'with a photo too');
	const other = await dme2ee.reference({ ...ctx, nonce: 'nonce-grant2' });
	assert.ok(Number.isInteger(other) && other !== stamp.own);
	assert.strictEqual(await dme2ee.reference({ ...ctx, sent: 5 }), stamp.own, 'whatever the site says of its time');
});

check('friends see one code, made of every device either has', async () => {
	const { old, theirs, fresh } = await setup();
	const mine = { player: ME, devices: [old.device, fresh.device] }, other = { player: THEM, devices: [theirs.device] };
	const code = await dme2ee.verifyCode(mine, other);
	assert.match(code, /^[0-9A-HJKMNP-TV-Z]{32}$/);
	assert.strictEqual(await dme2ee.verifyCode({ player: 'AB12CD34-0000-1111-2222-333344445555', devices: other.devices }, { player: ME, devices: [fresh.device, old.device, old.device] }), code, 'on either side, in any order');
	assert.notStrictEqual(await dme2ee.verifyCode({ player: ME, devices: [old.device] }, other), code);
	assert.strictEqual(await dme2ee.verifyCode(mine, { player: THEM, devices: [] }), '', 'none without a device on both');
	assert.strictEqual(dme2ee.verifyCodeFrom(dme2ee.verifyLink(code)), code);
	assert.strictEqual(dme2ee.verifyCodeFrom(dme2ee.pairLink('ABCDEFGHJK')), null);
	assert.strictEqual(dme2ee.verifyCodeFrom(dme2ee.verifyLink(code.slice(1))), null);
});

check('a PIN is digits, four or more', () => {
	assert.strictEqual(dme2ee.pin('4829'), '4829');
	assert.strictEqual(dme2ee.pin(' 482 913 '), '482913');
	assert.strictEqual(dme2ee.pin('123'), null);
	assert.strictEqual(dme2ee.pin('12a4'), null);
	assert.strictEqual(dme2ee.pin('１２３４'), null, 'not other scripts\' digits');
	assert.strictEqual(dme2ee.pin('1'.repeat(33)), null);
	assert.strictEqual(dme2ee.PIN_MIN, 4);
	assert.strictEqual(dme2ee.PIN_SUGGESTED, 6);
});

check('a recovery key comes back with the right PIN', async () => {
	const made = await dme2ee.newRecovery('4829', ITER);
	const req = made.request;
	assert.strictEqual(dme2ee.fromB64u(req.salt).length, 16);
	assert.strictEqual(dme2ee.fromB64u(req.auth).length, 32);
	assert.strictEqual(dme2ee.fromB64u(req.sealed).length, 60);
	assert.strictEqual(req.iterations, ITER);
	assert.strictEqual(await dme2ee.deviceId(req.public_key), made.key.device);
	const opened = await dme2ee.recoveryAuth('4829', req.salt, ITER);
	assert.strictEqual(opened.auth, req.auth, 'the same auth key the site checks');
	const key = await dme2ee.openRecovery({ device: made.key.device, key: req.public_key, sealed: req.sealed }, opened.wrap);
	const { old, theirs, fresh } = await setup();
	const cipher = await dme2ee.seal('for the recovery key too', [listed(old), listed(theirs), listed(made.key)], { from: old, ...ctx });
	assert.strictEqual(await dme2ee.open(cipher, key, ctx), 'for the recovery key too');
	const granted = withGrant(cipher, fresh.device, await dme2ee.grant(cipher, key, listed(fresh)));
	assert.strictEqual(await dme2ee.open(granted, fresh, ctx), 'for the recovery key too');
});

check('a wrong PIN gives another auth key, and opens nothing', async () => {
	const made = await dme2ee.newRecovery('4829', ITER);
	const wrong = await dme2ee.recoveryAuth('4828', made.request.salt, ITER);
	assert.notStrictEqual(wrong.auth, made.request.auth);
	await assert.rejects(dme2ee.openRecovery({ device: made.key.device, key: made.request.public_key, sealed: made.request.sealed }, wrong.wrap),
		(e) => e.message === 'bad_payload');
	await assert.rejects(dme2ee.newRecovery('12', ITER), (e) => e.message === 'bad_pin');
	await assert.rejects(dme2ee.recoveryAuth('4829', 'AAAAAAAAAAAAAAAAAAAAAA', 1), (e) => e.message === 'bad_iterations', 'too few iterations from the site');
});

check('a recovery key the site swapped doesn\'t open', async () => {
	const made = await dme2ee.newRecovery('4829', ITER);
	const other = await dme2ee.newDeviceKey(true);
	const { wrap } = await dme2ee.recoveryAuth('4829', made.request.salt, ITER);
	await assert.rejects(dme2ee.openRecovery({ device: other.device, key: other.publicKey, sealed: made.request.sealed }, wrap),
		(e) => e.message === 'bad_payload');
	await assert.rejects(dme2ee.openRecovery({ device: other.device, key: made.request.public_key, sealed: made.request.sealed }, wrap),
		(e) => e.message === 'bad_payload');
});

check('the PIN is stretched as PBKDF2-SHA256, then HKDF', async () => {
	const made = await dme2ee.newRecovery('4829', ITER);
	const salt = Buffer.from(dme2ee.fromB64u(made.request.salt));
	const master = crypto.pbkdf2Sync('4829', salt, ITER, 32, 'sha256');
	const auth = Buffer.from(crypto.hkdfSync('sha256', master, salt, 'empanadas-dm/recovery/auth', 32));
	assert.strictEqual(dme2ee.toB64u(new Uint8Array(auth)), made.request.auth);
});

check('a pairing code is ten characters that read back as typed', () => {
	const code = dme2ee.newPairCode();
	assert.match(code, /^[0-9A-HJKMNP-TV-Z]{10}$/);
	assert.strictEqual(dme2ee.pairCode(dme2ee.formatPairCode(code).toLowerCase()), code);
	assert.strictEqual(dme2ee.formatPairCode('ABCDE12345'), 'ABCDE-12345');
	assert.strictEqual(dme2ee.pairCode('oIl23 45678'), '01123' + '45678');
	assert.strictEqual(dme2ee.pairCode('ABCDE1234'), null);
	assert.strictEqual(dme2ee.pairCode('ABCDE1234U'), null);
});

check('a pairing QR code holds the code after the #, and reads back from a scan', () => {
	const code = dme2ee.newPairCode();
	const link = dme2ee.pairLink(dme2ee.formatPairCode(code));
	assert.strictEqual(link, 'https://empanadas.io/v2/messages#pair=' + code);
	assert.strictEqual(new URL(link).search, '');
	assert.strictEqual(dme2ee.pairCodeFrom(link), code);
	assert.strictEqual(dme2ee.pairCodeFrom(dme2ee.pairLink(code, 'http://localhost:8080')), code);
	assert.strictEqual(dme2ee.pairCodeFrom(dme2ee.formatPairCode(code)), code);
	assert.strictEqual(dme2ee.pairCodeFrom('https://empanadas.io/v2/messages#pair=ABCDE1234'), null);
	assert.strictEqual(dme2ee.pairCodeFrom('https://example.com/'), null);
	assert.strictEqual(dme2ee.pairCodeFrom(null), null);
	assert.throws(() => dme2ee.pairLink('nope'));
});

check('a typed code finds the device showing it, and no other', async () => {
	const fresh = await dme2ee.newDeviceKey(true);
	const other = await dme2ee.newDeviceKey(true);
	const code = dme2ee.newPairCode();
	const ask = { device: fresh.device, key: fresh.publicKey, tag: await dme2ee.pairTag(code, fresh.publicKey) };
	const otherAsk = { device: other.device, key: other.publicKey, tag: await dme2ee.pairTag(dme2ee.newPairCode(), other.publicKey) };
	assert.strictEqual((await dme2ee.pairMatch(dme2ee.formatPairCode(code), [otherAsk, ask])).device, fresh.device);
	assert.strictEqual(await dme2ee.pairMatch(dme2ee.newPairCode(), [ask]), null);
	assert.strictEqual(await dme2ee.pairMatch(code, [{ device: other.device, key: other.publicKey, tag: ask.tag }]), null);
	assert.strictEqual(await dme2ee.pairMatch(code, [{ ...ask, device: other.device }]), null);
});

check('a slow tag, which is asked with from March 1, 2027, finds the device too', async () => {
	const fresh = await dme2ee.newDeviceKey(true);
	const tag = await dme2ee.pairTag('ABCDE12345', fresh.publicKey, true);
	assert.notStrictEqual(tag, await dme2ee.pairTag('ABCDE12345', fresh.publicKey, false));
	assert.strictEqual(tag, dme2ee.toB64u(new Uint8Array(crypto.pbkdf2Sync('ABCDE12345', 'empanadas-dm/pair/2\n' + fresh.publicKey, 600000, 32, 'sha256'))));
	const ask = { device: fresh.device, key: fresh.publicKey, tag };
	assert.strictEqual((await dme2ee.pairMatch('abcde-12345', [ask])).device, fresh.device);
	assert.strictEqual(await dme2ee.pairMatch('ABCDE12346', [ask]), null);
	const { now } = Date;
	const from = Date.UTC(2027, 2, 1);
	try {
		for (const [at, slow] of [[from - 1, false], [from, true]]) {
			Date.now = () => at;
			assert.strictEqual(await dme2ee.pairTag('ABCDE12345', fresh.publicKey), await dme2ee.pairTag('ABCDE12345', fresh.publicKey, slow), new Date(at).toISOString());
		}
	} finally { Date.now = now; }
});

check('the other player\'s device can send its copy, which opens as sealed and names that device', async () => {
	const { old, theirs, fresh, cipher } = await setup();
	const g = await dme2ee.grant(cipher, theirs, listed(fresh));
	const granted = withGrant(cipher, fresh.device, Object.assign({ o: 'p' }, g));
	const o = await dme2ee.opening(granted, fresh, ctx);
	assert.strictEqual(o.text, 'from before');
	assert.strictEqual(o.granter, theirs.device, 'traced to their device, which the reader checks is listed for them');
	assert.strictEqual(await dme2ee.sealedBy(granted), old.device, 'still sealed by the sender');
	await assert.rejects(dme2ee.open(granted, fresh, { ...ctx, sender: THEM, recipient: ME }), (e) => e.message === 'bad_payload');
});

check('an envelope of another shape opens nowhere, granted or not', async () => {
	const { old, fresh, cipher } = await setup();
	const granted = JSON.parse(withGrant(cipher, fresh.device, await dme2ee.grant(cipher, old, listed(fresh))));
	for (const k of [[1], [], null, 'k', undefined]) {
		await assert.rejects(dme2ee.open(JSON.stringify({ ...granted, k }), fresh, ctx), (e) => e.message === 'bad_payload', JSON.stringify(k));
	}
});

check('a friend\'s copy holds only what was sealed as that conversation\'s', async () => {
	const { old, theirs, fresh, cipher } = await setup();
	assert.strictEqual(await dme2ee.open(withGrant(cipher, fresh.device, await dme2ee.grant(cipher, old, listed(fresh), ctx)), fresh, ctx), 'from before');
	const stranger = 'f'.repeat(32);
	for (const said of [{ ...ctx, recipient: stranger }, { ...ctx, sender: THEM, recipient: ME }, { ...ctx, nonce: 'nonce-other' }, { ...ctx, nonce: '' }, {}]) {
		await assert.rejects(dme2ee.grant(cipher, old, listed(fresh), said), (e) => e.message === 'bad_payload', JSON.stringify(said));
	}
	const v1 = await dme2ee.seal('old style', [listed(old), listed(theirs)]);
	await assert.rejects(dme2ee.grant(v1, old, listed(fresh), { ...ctx, sent: OLD_UNTIL - 1 }), (e) => e.message === 'bad_payload', 'one that names nobody');
	const made = await dme2ee.reseal('earlier', [listed(old), listed(theirs)], { from: old, ...ctx });
	assert.ok((await dme2ee.grant(made.cipher, old, listed(fresh), ctx)).k, 'nor is one sealed later left out');
});

check('a device code is the first 50 bits of its id, the same on every app', async () => {
	assert.strictEqual(dme2ee.deviceCode('0123456789abcdef0123456789abcdef'), '04HMASW9NF6YY093');
	assert.strictEqual(dme2ee.deviceCode('ffffffffffffffffffffffffffffffff'), 'ZZZZZZZZZZZZZZZZ');
	assert.strictEqual(dme2ee.deviceCode('00000000000000000000000000000000'), '0000000000000000');
	assert.strictEqual(dme2ee.deviceCode('nope'), '');
	assert.strictEqual(dme2ee.deviceCode('0123456789ABCDEF0123456789ABCDEF'), '', 'ids are lowercase');
	assert.strictEqual(dme2ee.formatDeviceCode('04HMASW9NF6YY093'), '04HM-ASW9-NF6Y-Y093');
	const key = await dme2ee.newDeviceKey(true);
	assert.ok(dme2ee.deviceCodeMatches(dme2ee.formatDeviceCode(dme2ee.deviceCode(key.device)).toLowerCase(), key.device), 'reads back as typed');
	assert.ok(dme2ee.deviceCodeMatches('04hm asw9 nf6y y093', '0123456789abcdef0123456789abcdef'));
	assert.ok(dme2ee.deviceCodeMatches('O4HMASW9NF6YYO93', '0123456789abcdef0123456789abcdef'), 'O reads as 0');
	assert.ok(!dme2ee.deviceCodeMatches('04HMASW9NF', '0123456789abcdef0123456789abcdef'), 'all of it');
	assert.ok(!dme2ee.deviceCodeMatches('04HMASW9NF6YY094', '0123456789abcdef0123456789abcdef'));
	assert.ok(!dme2ee.deviceCodeMatches('', 'nope'));
});

check('a new PIN seals the same recovery key, and only the new PIN opens it', async () => {
	const made = await dme2ee.newRecovery('482913', ITER);
	const first = await dme2ee.recoveryAuth('482913', made.request.salt, ITER);
	const kept = await dme2ee.openRecovery({ device: made.key.device, key: made.request.public_key, sealed: made.request.sealed }, first.wrap, true);
	const again = await dme2ee.rewrapRecovery(kept, '771204', ITER);
	assert.strictEqual(again.public_key, made.request.public_key, 'the same key, so passkeys and history stay');
	assert.notStrictEqual(again.salt, made.request.salt);
	const fresh = await dme2ee.recoveryAuth('771204', again.salt, ITER);
	assert.strictEqual(fresh.auth, again.auth);
	const key = await dme2ee.openRecovery({ device: made.key.device, key: again.public_key, sealed: again.sealed }, fresh.wrap);
	assert.strictEqual(key.device, made.key.device);
	const old = await dme2ee.recoveryAuth('482913', again.salt, ITER);
	await assert.rejects(dme2ee.openRecovery({ device: made.key.device, key: again.public_key, sealed: again.sealed }, old.wrap), (e) => e.message === 'bad_payload');
	await assert.rejects(dme2ee.rewrapRecovery({ publicKey: made.request.public_key }, '771204', ITER), (e) => e.message === 'bad_key');
	assert.deepStrictEqual(Array.from(dme2ee.PRF_SALT_BYTES), Array.from(await dme2ee.prfSalt()));
});

Promise.all(pending).then(() => {
	if (failures.length) {
		console.log('\n' + failures.length + ' failed');
		process.exit(1);
	}
	console.log('\nAll history-transfer crypto tests passed.');
});
