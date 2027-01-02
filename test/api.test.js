'use strict';

// lib/api.js, lib/signin.js and lib/answers.js against a fake fetch; no Electron needed.

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');

const api = require('../lib/api');
const dme2ee = require('../lib/dme2ee');
const signin = require('../lib/signin');
const { createAnswers, withoutToken } = require('../lib/answers');
const dmcache = require('../lib/dmcache');
const { createSearchIndex } = require('../lib/dmsearch');

const failures = [];
const pending = [];

function check(what, fn) {
	const pass = () => console.log('  ok    ' + what);
	const fail = (err) => {
		failures.push(what + ': ' + err.message);
		console.log('  FAIL  ' + what + ' - ' + err.message);
	};
	try {
		const result = fn();
		if (result && typeof result.then === 'function') pending.push(result.then(pass, fail));
		else pass();
	} catch (err) {
		fail(err);
	}
}

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'empanadas-api-'));

function json(body, status = 200) {
	return new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } });
}

function fakeFetch(routes) {
	const calls = [];
	const fetch = async (url, init = {}) => {
		calls.push({ url, init });
		for (const [match, handler] of routes) {
			if (typeof match === 'string' ? url.startsWith(match) : match.test(url)) return handler(url, init, calls);
		}
		return new Response('<html>404</html>', { status: 404 });
	};
	return { fetch, calls };
}

check('the challenge is base64url(SHA-256(verifier)) (RFC 7636 appendix B)', () => {
	assert.strictEqual(signin.challengeFor('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'),
		'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM');
});

check('a verifier is 43 URL-safe characters, and new each time', () => {
	const a = signin.makeVerifier();
	const b = signin.makeVerifier();
	assert.match(a, /^[A-Za-z0-9_-]{43}$/);
	assert.notStrictEqual(a, b);
});

check('the browser starts at /v2/auth/app.php with the challenge and the mode', () => {
	const request = signin.createRequest('create', { verifier: 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk' });
	const url = new URL(request.url);
	assert.strictEqual(url.origin + url.pathname, 'https://empanadas.io/v2/auth/app.php');
	assert.strictEqual(url.searchParams.get('challenge'), 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM');
	assert.strictEqual(url.searchParams.get('mode'), 'create');
	assert.strictEqual(new URL(signin.createRequest('anything').url).searchParams.get('mode'), 'login');
});

check('only a well-formed empanadas-io://signin link gives up a code', () => {
	const code = 'a'.repeat(40);
	assert.strictEqual(signin.signInCode('empanadas-io://signin?code=' + code), code);
	assert.strictEqual(signin.signInCode('empanadas-io://signin/?code=' + code), code);
	assert.strictEqual(signin.signInCode('empanadas-io://signin?code=short'), null);
	assert.strictEqual(signin.signInCode('empanadas-io://signin?code=' + 'a'.repeat(39) + '%3C'), null);
	assert.strictEqual(signin.signInCode('empanadas-io://signin/extra?code=' + code), null);
	assert.strictEqual(signin.signInCode('empanadas-io://auth?code=' + code), null);
	assert.strictEqual(signin.signInCode('https://signin?code=' + code), null);
	assert.strictEqual(signin.signInCode(42), null);
});

check('a sign-in under way survives a restart, for the TTL and no longer', () => {
	const file = path.join(tmp, 'pending.json');
	const store = signin.createPendingStore(file);
	const started = store.start('login', 1000);
	assert.ok(fs.existsSync(file));
	const again = signin.createPendingStore(file);
	// Read with the real clock, so give it a fresh start time.
	assert.strictEqual(again.get(1000 + 1), null, 'a request from the epoch is long expired');
	const live = signin.createPendingStore(file);
	const now = Date.now();
	const fresh = live.start('create', now);
	const reread = signin.createPendingStore(file).get(now + 1000);
	assert.ok(reread, 'not read back');
	assert.strictEqual(reread.verifier, fresh.verifier);
	assert.strictEqual(reread.challenge, signin.challengeFor(fresh.verifier));
	assert.strictEqual(reread.mode, 'create');
	assert.strictEqual(live.get(now + signin.SIGNIN_TTL + 1), null, 'kept past the TTL');
	assert.ok(!fs.existsSync(file), 'the expired request is still on disk');
	assert.ok(started.verifier);
});

check('clearing a sign-in removes it from disk', () => {
	const file = path.join(tmp, 'pending2.json');
	const store = signin.createPendingStore(file);
	store.start('login');
	store.clear();
	assert.strictEqual(store.get(), null);
	assert.ok(!fs.existsSync(file));
});

check('an ok answer is returned whole', () => {
	assert.deepStrictEqual(api.nativeBody('{"ok":true,"api":1,"x":2}', 200), { ok: true, api: 1, x: 2 });
});

check('no_session is a sign-out, other reasons say what went wrong', () => {
	assert.throws(() => api.nativeBody('{"ok":false,"reason":"no_session"}', 401), (e) => e.code === 'signed_out');
	assert.throws(() => api.nativeBody('{"ok":false,"reason":"not_found"}', 404), (e) => e.code === 'unavailable' && /not_found/.test(e.message));
});

check('an answer that is not the site\'s JSON is a missing endpoint or a failing server', () => {
	assert.throws(() => api.nativeBody('<html>', 404), (e) => e.code === 'unavailable' && /404/.test(e.message));
	assert.throws(() => api.nativeBody('<html>', 502), (e) => e.code === 'server' && /502/.test(e.message));
	assert.throws(() => api.nativeBody('', 429), (e) => e.code === 'rate_limited');
});

check('player ids are 32 hex digits, with or without dashes', () => {
	assert.strictEqual(api.rawPlayerId('AB12CD34-0000-1111-2222-333344445555'), 'ab12cd34000011112222333344445555');
	assert.strictEqual(api.rawPlayerId('ab12cd34000011112222333344445555'), 'ab12cd34000011112222333344445555');
	assert.strictEqual(api.rawPlayerId('../../etc'), null);
	assert.strictEqual(api.rawPlayerId('ab12'), null);
	assert.ok(!api.isPlayerId('ab12cd34-0000-1111-2222-33334444555g'));
});

check('a bio is one line of at most 200 characters', () => {
	assert.strictEqual(api.bioLine('  hello\r\nthere\nfriend  '), 'hello there friend');
	assert.strictEqual(api.bioLine('x'.repeat(300)).length, 200);
});

check('an emoji at the end of a long bio is kept whole or not at all', () => {
	assert.strictEqual(api.bioLine('a'.repeat(199) + '🥟🥟'), 'a'.repeat(199) + '🥟');
	assert.strictEqual(api.bioLine('🥟'.repeat(200)), '🥟'.repeat(200));
});

check('too many requests is said in words, however the site answers', () => {
	for (const [body, status] of [['{"ok":false,"reason":"rate_limited"}', 429], ['{"ok":false,"reason":"rate_limited"}', 200], ['slow down', 429]]) {
		assert.throws(() => api.nativeBody(body, status), (e) => e.code === 'rate_limited' && !/rate_limited/.test(e.message));
	}
});

check('a search is 2 to 16 characters', () => {
	assert.strictEqual(api.searchTerm(' a '), null);
	assert.strictEqual(api.searchTerm('  em  pa '), 'em pa');
	assert.strictEqual(api.searchTerm('x'.repeat(17)), null);
});

check('save point reasons become sentences', () => {
	assert.throws(() => api.gameHistoryBody('{"result":false,"reason":"cooldown","wait":12}', 200), /12 seconds/);
	assert.throws(() => api.gameHistoryBody('{"result":false,"reason":"no_session"}', 200), (e) => e.code === 'signed_out');
	assert.strictEqual(api.gameHistoryBody('{"result":true,"rows":[]}', 200).result, true);
});

check('requests carry the app\'s user agent and never a cached answer', async () => {
	const site = fakeFetch([['https://empanadas.io/v2/app/dashboard.php', () => json({ ok: true, api: 1, spin: {} })]]);
	const client = api.createApi({ fetch: site.fetch, userAgent: () => 'Test empanadas.io/9.9.9' });
	await client.dashboard();
	assert.strictEqual(site.calls[0].init.headers['User-Agent'], 'Test empanadas.io/9.9.9');
	assert.strictEqual(site.calls[0].init.cache, 'no-store');
	assert.strictEqual(site.calls[0].init.credentials, 'include');
});

check('a signed-out answer tells the app', async () => {
	let told = 0;
	const site = fakeFetch([[/v2\/app\/account/, () => json({ ok: false, api: 1, reason: 'no_session' }, 401)]]);
	const client = api.createApi({ fetch: site.fetch, onSignedOut: () => told++ });
	await assert.rejects(client.account(), (e) => e.code === 'signed_out');
	assert.strictEqual(told, 1);
});

check('a change goes to account_edit.php with the token, and once more with a fresh one if stale', async () => {
	let tokens = 0;
	const posted = [];
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { username: 'x' }, csrf: 'token' + (++tokens) })],
		[/account_edit\.php/, (url, init) => {
			const form = new URLSearchParams(init.body);
			posted.push(Object.fromEntries(form));
			return form.get('csrf') === 'token1' ? json({ result: 0, reason: 'csrf' }) : json({ result: 1 });
		}]
	]);
	const client = api.createApi({ fetch: site.fetch });
	await client.addFriend('AB12CD34-0000-1111-2222-333344445555');
	assert.strictEqual(posted.length, 2);
	assert.deepStrictEqual(posted[0], { account_change: 'add_friend', uuid: 'ab12cd34000011112222333344445555', csrf: 'token1' });
	assert.strictEqual(posted[1].csrf, 'token2');
	assert.strictEqual(site.calls[1].init.headers['Content-Type'], 'application/x-www-form-urlencoded');
	await client.updateBio('hi\nthere');
	assert.strictEqual(tokens, 2);
	assert.deepStrictEqual(posted[2], { account_change: 'bio', m: 'hi there', csrf: 'token2' });
});

check('Tower Versus: a hub ticket for the app, and an answer to a challenge, once more with a fresh token if stale', async () => {
	let tokens = 0;
	const posted = [];
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, csrf: 'token' + (++tokens) })],
		[/v2\/app\/versus\.php/, (url, init) => {
			const form = Object.fromEntries(new URLSearchParams(init.body));
			posted.push(form);
			if (form.csrf === 'token1') return json({ ok: false, api: 1, reason: 'bad_csrf' }, 403);
			if (form.action === 'respond') return json({ ok: false, api: 1, reason: 'not_pending', state: 'expired' }, 409);
			return json({ ok: true, api: 1, ticket: 'tk', url: 'wss://empanadas.io/live/hub' });
		}]
	]);
	const client = api.createApi({ fetch: site.fetch });
	const t = await client.versusHubTicket();
	assert.strictEqual(t.ticket, 'tk');
	assert.deepStrictEqual(posted.map((f) => f.csrf), ['token1', 'token2']);
	assert.deepStrictEqual(posted[1], { action: 'ticket', hub: '1', where: 'app', csrf: 'token2' });
	await assert.rejects(client.answerChallenge('AbCdEfGh12345678', true), (e) => e.code === 'unavailable');
	assert.deepStrictEqual(posted[2], { action: 'respond', id: 'AbCdEfGh12345678', accept: '1', csrf: 'token2' });
	await assert.rejects(client.answerChallenge('../x', false), (e) => e.code === 'invalid');
	assert.strictEqual(posted.length, 3);
	assert.ok(site.calls.every((c) => !/\/v2\/ios\/versus/.test(c.url)), 'never the old address');
});

check('a refused change says why, without the site\'s markup', async () => {
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, csrf: 't' })],
		[/account_edit\.php/, () => json({ result: 0, reason: '<b>Verify</b> your email first.' })]
	]);
	const client = api.createApi({ fetch: site.fetch });
	await assert.rejects(client.updateBio('x'), (e) => e.code === 'server' && e.message === 'Verify your email first.');
});

check('deleting after an old sign-in asks to confirm first', async () => {
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, csrf: 't' })],
		[/account_edit\.php/, () => json({ result: 0, reason: 'For your security.', reauth_required: true })]
	]);
	const client = api.createApi({ fetch: site.fetch });
	await assert.rejects(client.deleteAccount('DELETE'), (e) => e.code === 'confirm_identity');
});

check('telling the site the player is here needs no token, and gives when it last knew', async () => {
	const replies = [json({ result: 1 }), json({ result: 0, last: 3 }), json({ result: 0, reason: 'no_session' }), json({}, 503)];
	const site = fakeFetch([[/account_edit\.php/, () => replies.shift()]]);
	const client = api.createApi({ fetch: site.fetch, now: () => 1000000 });
	assert.strictEqual(await client.markSeen(), 1000000);
	assert.strictEqual(await client.markSeen(), 1000000 - 4 * 60000);
	assert.strictEqual(await client.markSeen(), null);
	assert.strictEqual(await client.markSeen(), null);
	assert.strictEqual(site.calls[0].init.body, 'account_change=ping');
	assert.ok(site.calls.every((c) => /account_edit/.test(c.url)));
});

check('a bad player id is refused before anything is sent', async () => {
	const site = fakeFetch([]);
	const client = api.createApi({ fetch: site.fetch });
	await assert.rejects(client.profile('../etc/passwd'), (e) => e.code === 'invalid');
	await assert.rejects(client.removeFriend('nope'), (e) => e.code === 'invalid' || e.code === 'unavailable');
	assert.ok(site.calls.every((c) => !/account_edit/.test(c.url)));
});

check('a short search asks the site nothing', async () => {
	const site = fakeFetch([]);
	const client = api.createApi({ fetch: site.fetch });
	const reply = await client.search('a');
	assert.deepStrictEqual(reply.results, []);
	assert.strictEqual(site.calls.length, 0);
});

check('a GET that fails before an answer is tried once more; a POST is not', async () => {
	let gets = 0;
	let posts = 0;
	const fetch = async (url, init) => {
		if (init.method === 'POST') { posts++; throw new TypeError('fetch failed'); }
		gets++;
		if (gets === 1) throw new TypeError('fetch failed');
		return json({ ok: true, api: 1, spin: [] });
	};
	const client = api.createApi({ fetch });
	await client.leaderboard();
	assert.strictEqual(gets, 2);
	await assert.rejects(client.redeemSignIn('a'.repeat(40), 'v'), (e) => e.code === 'network');
	assert.strictEqual(posts, 1);
});

check('redeeming a sign-in posts the code and the verifier', async () => {
	const site = fakeFetch([[/v2\/app\/signin\.php/, (url, init) => {
		const form = new URLSearchParams(init.body);
		if (form.get('verifier') !== 'right') return json({ ok: false, api: 1, reason: 'expired' }, 400);
		return json({ ok: true, api: 1, account: { username: 'tester' } });
	}]]);
	const client = api.createApi({ fetch: site.fetch });
	assert.strictEqual((await client.redeemSignIn('c'.repeat(40), 'right')).account.username, 'tester');
	await assert.rejects(client.redeemSignIn('c'.repeat(40), 'wrong'), (e) => e.code === 'expired');
});

check('the native API is asked for at /v2/app/', async () => {
	const site = fakeFetch([[/./, (url) => json({ ok: true, api: 1, url })]]);
	const client = api.createApi({ fetch: site.fetch });
	await client.dashboard();
	await client.profile('ab12cd34-0000-1111-2222-333344445555');
	await client.search('spin', 2);
	await client.leaderboard();
	await client.leaderboard({ friends: true });
	assert.deepStrictEqual(site.calls.map((c) => new URL(c.url).pathname),
		['/v2/app/dashboard.php', '/v2/app/profile.php', '/v2/app/search.php', '/v2/app/leaderboard.php', '/v2/app/leaderboard.php']);
	assert.deepStrictEqual(site.calls.slice(2).map((c) => new URL(c.url).search), ['?q=spin&p=2', '', '?friends=1']);
	assert.strictEqual(client.nativeApi, '/v2/app/');
});

check('against a site from before the move, the old address is used, then the new one tried again later', async () => {
	let clock = 1000;
	let moved = false;
	const site = fakeFetch([
		[/\/v2\/app\//, () => moved ? json({ ok: true, api: 1, at: 'app' }) : new Response('<html>404 Not Found</html>', { status: 404 })],
		[/\/v2\/ios\//, () => json({ ok: true, api: 1, at: 'ios' })]
	]);
	const client = api.createApi({ fetch: site.fetch, now: () => clock });
	assert.strictEqual((await client.dashboard()).at, 'ios');
	assert.strictEqual(client.nativeApi, '/v2/ios/');
	site.calls.length = 0;
	assert.strictEqual((await client.leaderboard()).at, 'ios');
	assert.deepStrictEqual(site.calls.map((c) => new URL(c.url).pathname), ['/v2/ios/leaderboard.php'], 'asked /v2/app/ again straight away');
	moved = true;
	clock += api.OLD_API_RECHECK + 1;
	assert.strictEqual((await client.dashboard()).at, 'app');
	assert.strictEqual(client.nativeApi, '/v2/app/');
});

check('the API\'s own 404 is an answer, not a missing endpoint', async () => {
	const site = fakeFetch([[/./, () => json({ ok: false, api: 1, reason: 'not_found' }, 404)]]);
	const client = api.createApi({ fetch: site.fetch });
	await assert.rejects(client.profile('ab12cd34-0000-1111-2222-333344445555'), (e) => e.code === 'unavailable' && /not_found/.test(e.message));
	assert.strictEqual(site.calls.length, 1, 'asked the old address over a real answer');
	assert.strictEqual(client.nativeApi, '/v2/app/');
});

check('a site with neither address says so, and keeps trying the new one', async () => {
	const site = fakeFetch([]);
	const client = api.createApi({ fetch: site.fetch });
	await assert.rejects(client.dashboard(), (e) => e.code === 'unavailable' && /404/.test(e.message));
	assert.strictEqual(client.nativeApi, '/v2/app/');
});

check('signing in falls back to the old address too, with the same code', async () => {
	const site = fakeFetch([[/\/v2\/ios\/signin\.php/, (url, init) => {
		const form = new URLSearchParams(init.body);
		return json({ ok: true, api: 1, account: { username: form.get('code') === 'c'.repeat(40) ? 'tester' : '?' } });
	}]]);
	const client = api.createApi({ fetch: site.fetch });
	assert.strictEqual((await client.redeemSignIn('c'.repeat(40), 'v')).account.username, 'tester');
	assert.deepStrictEqual(site.calls.map((c) => new URL(c.url).pathname), ['/v2/app/signin.php', '/v2/ios/signin.php']);
	assert.ok(site.calls.every((c) => c.init.method === 'POST'));
});

check('announcements are asked for without cookies', async () => {
	const site = fakeFetch([['https://api.empanadas.io/v1/updates.php', () => json({ found: true, id: 'abc123', page: 0, total: 3 })]]);
	const client = api.createApi({ fetch: site.fetch });
	const reply = await client.announcement({ page: 2, id: 'abc123' });
	assert.strictEqual(reply.id, 'abc123');
	const url = new URL(site.calls[0].url);
	assert.strictEqual(url.searchParams.get('page'), '2');
	assert.strictEqual(url.searchParams.get('post'), 'abc123');
	assert.strictEqual(site.calls[0].init.credentials, 'omit');
});

check('isSignedIn() is null when the site could not be asked', async () => {
	const down = api.createApi({ fetch: async () => { throw new TypeError('down'); } });
	assert.strictEqual(await down.isSignedIn(), null);
	const site = fakeFetch([[/getdata\.php\?type=session/, () => new Response('no_session')]]);
	assert.strictEqual(await api.createApi({ fetch: site.fetch }).isSignedIn(), false);
});

check('answers are kept on disk without their token, and go at sign-out', () => {
	const dir = path.join(tmp, 'answers');
	let clock = 5000;
	const answers = createAnswers(dir, { now: () => clock });
	assert.ok(answers.save('account', { ok: true, csrf: 'secret', account: { username: 'a' } }));
	const reread = createAnswers(dir).load('account');
	assert.strictEqual(reread.savedAt, 5000);
	assert.strictEqual(reread.body.csrf, '');
	assert.strictEqual(reread.body.account.username, 'a');
	assert.ok(!answers.save('cookies', { x: 1 }), 'saved a key it does not know');
	answers.clear();
	assert.strictEqual(createAnswers(dir).load('account'), null);
	clock++;
});

check('the same answer again is not written each time', () => {
	const dir = path.join(tmp, 'answers3');
	const file = path.join(dir, 'conversations.json');
	let clock = 1000;
	const answers = createAnswers(dir, { now: () => clock });
	const saved = () => JSON.parse(fs.readFileSync(file, 'utf8')).savedAt;
	answers.save('conversations', { list: [1] });
	clock = 21000;
	answers.save('conversations', { list: [1] });
	assert.strictEqual(saved(), 1000);
	assert.strictEqual(answers.load('conversations').savedAt, 21000);
	answers.save('conversations', { list: [2] });
	assert.strictEqual(saved(), 21000);
	clock += 6 * 60 * 1000;
	answers.save('conversations', { list: [2] });
	assert.strictEqual(saved(), clock);
});

check('an answer from before a sign-out is not written back', () => {
	const answers = createAnswers(path.join(tmp, 'answers2'));
	const started = answers.generation;
	answers.clear();
	assert.ok(!answers.save('dashboard', { ok: true }, started));
	assert.strictEqual(answers.load('dashboard'), null);
	assert.deepStrictEqual(withoutToken([1, 2]), [1, 2]);
});

check('a daily reward claim pays, or says it was already claimed', () => {
	const daily = { claimed: true, streak: 5, day: 5, week: [] };
	const paid = api.dailyClaimBody(JSON.stringify({ ok: true, api: 1, granted: 10, peppers: 138, daily }), 200);
	assert.deepStrictEqual(paid, { granted: 10, peppers: 138, daily });
	const again = api.dailyClaimBody(JSON.stringify({ ok: false, api: 1, reason: 'claimed', daily }), 409);
	assert.deepStrictEqual(again, { granted: 0, peppers: null, daily });
	assert.throws(() => api.dailyClaimBody('{"ok":false,"api":1,"reason":"csrf"}', 403), (e) => e.code === 'stale_token');
	assert.throws(() => api.dailyClaimBody('{"ok":false,"api":1,"reason":"no_session"}', 401), (e) => e.code === 'signed_out');
	assert.throws(() => api.dailyClaimBody('{"ok":false,"api":1,"reason":"review"}', 403), /demo account/);
	assert.throws(() => api.dailyClaimBody('<html>', 404), (e) => e.code === 'unavailable');
});

check("one of Jeff's rewards is claimed, or says why it gives nothing", () => {
	const reply = (body, status) => api.rewardClaimBody(JSON.stringify(Object.assign({ api: 1 }, body)), status);
	assert.deepStrictEqual(reply({ ok: true, reward: { id: 7 }, peppers: 638 }, 200), { claimed: true, reason: null, peppers: 638 });
	assert.deepStrictEqual(reply({ ok: false, reason: 'claimed' }, 409), { claimed: false, reason: 'claimed', peppers: null });
	assert.deepStrictEqual(reply({ ok: false, reason: 'gone' }, 410), { claimed: false, reason: 'gone', peppers: null });
	assert.throws(() => reply({ ok: false, reason: 'csrf' }, 403), (e) => e.code === 'stale_token');
	assert.throws(() => reply({ ok: false, reason: 'no_session' }, 401), (e) => e.code === 'signed_out');
	assert.throws(() => reply({ ok: false, reason: 'review' }, 403), /demo account/);
	assert.throws(() => reply({ ok: false, reason: 'unavailable' }, 503), (e) => e.code === 'unavailable');
	assert.throws(() => api.rewardClaimBody('<html>', 404), (e) => e.code === 'unavailable');
});

check('the inbox and a conversation are read from messages.php, and hand over the token', async () => {
	const site = fakeFetch([[/v2\/app\/messages\.php/, (url) => json({ ok: true, api: 1, url, conversations: [], messages: [], csrf: 'msg-token' })]]);
	const client = api.createApi({ fetch: site.fetch });
	await client.conversations();
	assert.strictEqual(site.calls[0].url, 'https://empanadas.io/v2/app/messages.php?groups=1');
	await client.thread('AB12CD34-0000-1111-2222-333344445555');
	assert.strictEqual(site.calls[1].url, 'https://empanadas.io/v2/app/messages.php?with=ab12cd34000011112222333344445555&groups=1');
	await client.thread('ab12cd34000011112222333344445555', { before: 40 });
	assert.ok(site.calls[2].url.endsWith('&before=40&groups=1'));
	await client.thread('ab12cd34000011112222333344445555', { after: '41', before: 'nope' });
	assert.ok(site.calls[3].url.endsWith('with=ab12cd34000011112222333344445555&after=41&groups=1'));
	assert.ok(client.hasToken);
	await assert.rejects(client.thread('../x'), (e) => e.code === 'invalid');
	assert.strictEqual(site.calls.length, 4);
});

const ME = '0123456789abcdef0123456789abcdef';
const THEM = 'ab12cd34000011112222333344445555';
const toThem = (nonce) => ({ sender: ME, recipient: THEM, nonce });
const listedKey = (k) => ({ device: k.device, key: k.publicKey });

async function messagesSite({ stale = false, e2ee = true, turnedOnMeanwhile = false } = {}) {
	const state = { on: e2ee && !turnedOnMeanwhile };
	const theirs = await dme2ee.newDeviceKey(true);
	const later = await dme2ee.newDeviceKey(true);
	let tokens = 0;
	let refusedOnce = false;
	const posted = [];
	const registered = [];
	const keys = () => ({ mine: registered.map((k) => ({ device: k.device, key: k.key })), theirs: [{ device: theirs.device, key: theirs.publicKey }]
		.concat(stale && refusedOnce ? [{ device: later.device, key: later.publicKey }] : []) });
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 'token' + (++tokens) })],
		[/v2\/app\/messages\.php/, async (url, init) => {
			if (!init.body) return json({ ok: true, api: 1, messages: [], keys: keys(), e2ee: { on: state.on, by: null }, now: 1000, me: ME, csrf: 'token' + tokens });
			const form = Object.fromEntries(new URLSearchParams(init.body));
			posted.push(form);
			if (form.action === 'register_key') {
				registered.push({ key: form.public_key, device: await dme2ee.deviceId(form.public_key) });
				return json({ ok: true, api: 1, device: registered[registered.length - 1].device });
			}
			if (form.csrf === 'token1') return json({ ok: false, api: 1, reason: 'csrf' }, 403);
			if (form.action === 'e2ee') {
				state.on = form.on === '1';
				return json({ ok: true, api: 1, e2ee: { on: state.on, by: 'me' }, keys: keys() });
			}
			if (turnedOnMeanwhile && form.text) {
				state.on = true;
				return json({ ok: false, api: 1, reason: 'encryption_required', e2ee: { on: true, by: 'them' }, keys: keys() }, 409);
			}
			if (form.text) return json({ ok: true, api: 1, message: { id: 8, from_me: true, text: form.text, cipher: null, sent: 1 } });
			if (stale && !refusedOnce) {
				refusedOnce = true;
				return json({ ok: false, api: 1, reason: 'keys_changed', keys: keys() }, 409);
			}
			if (form.action === 'delete') return json({ ok: true, api: 1, message: { id: Number(form.message), from_me: true, text: 'This message was deleted.', cipher: null, deleted: true } });
			if (form.action === 'react') {
				const sent = posted.find((f) => f.action === 'send' && f.cipher);
				return json({ ok: true, api: 1, message: { id: Number(form.message), from_me: true, cipher: sent.cipher, nonce: sent.nonce, sent: 1, reactions: { mine: form.emoji || null, theirs: null } } });
			}
			return json({ ok: true, api: 1, message: { id: Number(form.message) || 7, from_me: true, text: 'locked', cipher: form.cipher, sent: 1, read: false,
				nonce: form.nonce || null, edited: form.action === 'edit' ? 2 : null }, duplicate: false });
		}]
	]);
	const store = new Map();
	const dmKeys = { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) };
	return { site, posted, theirs, later, store, client: api.createApi({ fetch: site.fetch, dmKeys }) };
}

check('a friend\'s new device asking for this computer\'s copy: shown with its code, sent only for that conversation, then finished', async () => {
	const theirs = await dme2ee.newDeviceKey(true);
	const asking = await dme2ee.newDeviceKey(true);
	const posted = [];
	const gets = [];
	let mine = null;
	const ctx = { sender: THEM, recipient: ME, nonce: 'nonce-copy01' };
	const elsewhere = { sender: 'f'.repeat(32), recipient: ME, nonce: 'nonce-copy02' };
	let cipher = null;
	const ask = { device: asking.device, key: asking.publicKey, label: 'New phone', created: 990, started: false };
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 'token1' })],
		[/v2\/app\/messages\.php/, async (url, init) => {
			if (!init.body) {
				const q = Object.fromEntries(new URL(url).searchParams);
				gets.push(q);
				if (q.restore_grants) {
					cipher = cipher || await dme2ee.seal('hello from before', [{ device: mine.device, key: mine.key }, listedKey(theirs)], { from: theirs, ...ctx });
					const other = await dme2ee.seal('not theirs', [{ device: mine.device, key: mine.key }, listedKey(theirs)], { from: theirs, ...elsewhere });
					return json({ ok: true, api: 1, items: [{ id: 5, cipher, from_me: false, nonce: ctx.nonce, sent: 900 }, { id: 4, cipher: other, from_me: false, nonce: elsewhere.nonce, sent: 800 }],
						next: 4, done: true, read: 2, unopenable: 0, total: 2, me: ME, csrf: 'token1' });
				}
				return json({ ok: true, api: 1, messages: [], keys: { mine: [], theirs: [listedKey(theirs)] }, e2ee: { on: true, by: null }, now: 1000, me: ME,
					restore: { mine: null, theirs: ask }, csrf: 'token1' });
			}
			const form = Object.fromEntries(new URLSearchParams(init.body));
			posted.push(form);
			if (form.action === 'register_key') {
				mine = { key: form.public_key, device: await dme2ee.deviceId(form.public_key) };
				return json({ ok: true, api: 1, device: mine.device });
			}
			if (form.action === 'restore_request') return json({ ok: true, api: 1, restore: { state: 'waiting', device: form.device, progress: { done: 0, total: 0 } } });
			if (form.action === 'restore_grant') return json({ ok: true, api: 1, granted: JSON.parse(form.items).map((i) => i.id), refused: {} });
			return json({ ok: true, api: 1 });
		}]
	]);
	const store = new Map();
	const client = api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) } });
	const body = await client.thread(THEM);
	assert.deepStrictEqual(body.restore, { mine: null, theirs: { device: asking.device, label: 'New phone', created: 990, started: false } },
		'not the key, nor the code: that is typed as the other player reads it out');
	const said = dme2ee.formatDeviceCode(dme2ee.deviceCode(asking.device));
	await assert.rejects(client.restoreStart(THEM, theirs.device, said), (e) => e.code === 'not_found', 'only the device that asked');
	await assert.rejects(client.restoreStart(THEM, asking.device, ''), (e) => e.code === 'wrong_code', 'not without the code');
	await assert.rejects(client.restoreStart(THEM, asking.device, dme2ee.formatDeviceCode(dme2ee.deviceCode(theirs.device))),
		(e) => e.code === 'wrong_code', 'not another device\'s');
	assert.strictEqual(posted.filter((p) => p.action === 'restore_approve').length, 0, 'nothing approved on a wrong code');
	await client.restoreStart(THEM, asking.device, said.toLowerCase());
	assert.deepStrictEqual(posted.filter((p) => p.action === 'restore_approve').map((p) => [p.with, p.device]), [[THEM, asking.device]]);
	const step = await client.historyStep();
	assert.deepStrictEqual([step.done, step.granted, step.received], [true, 1, false]);
	assert.strictEqual(step.unopenable, 1, 'one of another conversation isn\'t sent, whatever the site lists');
	const walk = gets.find((q) => q.restore_grants);
	assert.deepStrictEqual([walk.with, walk.for, walk.from, walk.grants], [THEM, asking.device, mine.device, undefined], 'only this conversation');
	const sent = posted.find((p) => p.action === 'restore_grant');
	assert.deepStrictEqual([sent.with, sent.for, sent.progress, sent.total], [THEM, asking.device, '2', '2']);
	assert.deepStrictEqual(JSON.parse(sent.items).map((i) => i.id), [5]);
	const grant = JSON.parse(sent.items)[0].grant;
	const data = JSON.parse(cipher);
	data.g = { [asking.device]: grant };
	const o = await dme2ee.opening(JSON.stringify(data), asking, ctx);
	assert.deepStrictEqual([o.text, o.granter], ['hello from before', mine.device], 'their new device opens it, traced to this computer');
	assert.deepStrictEqual(posted.filter((p) => p.action === 'restore_done').map((p) => [p.with, p.device]), [[THEM, asking.device]]);
	assert.strictEqual(posted.some((p) => p.action === 'grant' || p.action === 'pair_done'), false, 'never as the player\'s own devices');
	const asked = await client.restoreAsk(THEM);
	assert.deepStrictEqual(posted.filter((p) => p.action === 'restore_request').map((p) => [p.with, p.device]), [[THEM, mine.device]]);
	assert.deepStrictEqual(asked.restore, { state: 'waiting', code: dme2ee.formatDeviceCode(dme2ee.deviceCode(mine.device)), progress: { done: 0, total: 0 } });
});

check('a message is sealed for both players\' devices, posted with its nonce and the token, and once more with a fresh token if stale', async () => {
	const { posted, theirs, store, client } = await messagesSite();
	const reply = await client.sendMessage('AB12CD34-0000-1111-2222-333344445555', '  hey\r\n\r\n\r\nthere  ', 'nonce-abc123');
	assert.strictEqual(reply.message.text, 'hey\n\nthere');
	assert.strictEqual(reply.message.cipher, undefined, 'the screens never get the envelope');
	const sends = posted.filter((p) => p.action === 'send');
	assert.strictEqual(sends.length, 2);
	assert.strictEqual(sends[0].text, undefined, 'the words never go to the site');
	assert.strictEqual(await dme2ee.open(sends[0].cipher, theirs, toThem('nonce-abc123')), 'hey\n\nthere');
	assert.strictEqual(JSON.parse(sends[0].cipher).v, 3, 'sealed as from this computer, padded and committed to (v3)');
	assert.strictEqual((dme2ee.fromB64u(JSON.parse(sends[0].cipher).c).length - 28) % dme2ee.PAD, 0, 'padded');
	await assert.rejects(dme2ee.open(sends[0].cipher, theirs, toThem('nonce-other1')), (e) => e.message === 'bad_payload', 'bound to its nonce');
	await assert.rejects(dme2ee.open(sends[0].cipher, theirs, { sender: THEM, recipient: ME, nonce: 'nonce-abc123' }), (e) => e.message === 'bad_payload', 'and its direction');
	const mine = store.get('42');
	assert.ok(mine && mine.jwk && mine.device, 'this computer keeps its key');
	assert.strictEqual(await dme2ee.sealedBy(sends[0].cipher), mine.device);
	assert.strictEqual(await dme2ee.open(sends[0].cipher, { privateKey: await dme2ee.importPrivate(mine.jwk), publicKey: mine.publicKey, device: mine.device }, toThem('nonce-abc123')), 'hey\n\nthere');
	assert.deepStrictEqual(Object.assign({}, sends[0], { cipher: '' }), { action: 'send', to: 'ab12cd34000011112222333344445555', nonce: 'nonce-abc123', groups: '1', csrf: 'token1', cipher: '' });
	assert.strictEqual(sends[1].nonce, 'nonce-abc123');
	assert.strictEqual(sends[1].csrf, 'token2');
	await client.sendMessage('ab12cd34000011112222333344445555', 'again', 'bad nonce!');
	assert.ok(/^[0-9a-f]{32}$/.test(posted[posted.length - 1].nonce), 'a nonce that is not one is replaced');
	assert.strictEqual(posted.filter((p) => p.action === 'register_key').length, 1, 'the key is handed to the site once');
});

check('a device the site knows of and the app did not gets the message sealed again', async () => {
	const { posted, later, client } = await messagesSite({ stale: true });
	await client.sendMessage('ab12cd34000011112222333344445555', 'for every device', 'nonce-stale1');
	const sends = posted.filter((p) => p.action === 'send' && p.csrf !== 'token1');
	assert.strictEqual(sends.length, 2);
	await assert.rejects(dme2ee.open(sends[0].cipher, later, toThem('nonce-stale1')), (e) => e.message === 'not_for_device');
	assert.strictEqual(await dme2ee.open(sends[1].cipher, later, toThem('nonce-stale1')), 'for every device');
	assert.strictEqual(sends[1].nonce, sends[0].nonce);
});

check('a conversation that isn\'t encrypted sends plain text; one turned on meanwhile is sealed after all', async () => {
	const plain = await messagesSite({ e2ee: false });
	const sent = await plain.client.sendMessage('ab12cd34000011112222333344445555', 'just text', 'nonce-plain1');
	const form = plain.posted.find((p) => p.action === 'send' && p.csrf !== 'token1');
	assert.deepStrictEqual([form.text, form.cipher, sent.message.text], ['just text', undefined, 'just text']);
	const turned = await plain.client.setEncrypted('ab12cd34000011112222333344445555', true);
	assert.deepStrictEqual([turned.e2ee.on, turned.keys], [true, undefined]);
	await plain.client.sendMessage('ab12cd34000011112222333344445555', 'now sealed', 'nonce-plain2');
	assert.strictEqual(await dme2ee.open(plain.posted[plain.posted.length - 1].cipher, plain.theirs, toThem('nonce-plain2')), 'now sealed');

	const raced = await messagesSite({ turnedOnMeanwhile: true });
	await raced.client.sendMessage('ab12cd34000011112222333344445555', 'raced', 'nonce-race01');
	const sends = raced.posted.filter((p) => p.action === 'send' && p.csrf !== 'token1');
	assert.deepStrictEqual([sends[0].text, sends[1].text], ['raced', undefined]);
	assert.strictEqual(await dme2ee.open(sends[1].cipher, raced.theirs, toThem('nonce-race01')), 'raced');
	assert.strictEqual(sends[1].nonce, sends[0].nonce);
});

check('a report of an encrypted message carries the words as sealed and the franking key, for the site to check', async () => {
	const { site, posted, store, client } = await messagesSite();
	await client.sendMessage(THEM, 'you are the worst', 'nonce-frank1');
	const fresh = api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) } });
	const sent = posted.find((p) => p.action === 'send' && p.cipher);
	const thread = await fresh.thread(THEM);
	assert.ok(thread);
	await fresh.reactMessage(7, '', THEM);
	await fresh.reportMessage(7, 'harassment', '', 'something else entirely');
	const report = posted.filter((p) => p.action === 'report').pop();
	assert.strictEqual(report.text, 'you are the worst', 'what was sealed, not what the screen says');
	assert.strictEqual(dme2ee.fromB64u(report.franking).length, 32);
	const m = dme2ee.fromB64u(JSON.parse(sent.cipher).m);
	const mac = require('crypto').createHmac('sha256', Buffer.from(dme2ee.fromB64u(report.franking)))
		.update('empanadas-dm/v3/commit\n' + ME + '\n' + THEM + '\nnonce-frank1\nyou are the worst').digest();
	assert.ok(Buffer.from(m).equals(mac), 'the commitment the site checks matches');
	await fresh.reportMessage(8, 'spam', '\u{1F32E}'.repeat(600), '\u{1F32E}'.repeat(1200));
	const cut = posted.filter((p) => p.action === 'report').pop();
	assert.strictEqual(Array.from(cut.note).length, 500, 'a note cut by code points');
	assert.strictEqual(Array.from(cut.text).length, 1000, 'and the words');
	assert.ok(!/[\uD800-\uDBFF]$/.test(cut.text) && cut.text.endsWith('\u{1F32E}'), 'never half an emoji');
});

// The shortest thing whose header reads as a JPEG of that size.
const jpegOf = (width, height, filler) => Buffer.concat([
	Buffer.from([0xFF, 0xD8, 0xFF, 0xC0, 0, 17, 8, height >> 8, height & 255, width >> 8, width & 255, 3, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1]),
	Buffer.alloc(3000, filler), Buffer.from([0xFF, 0xD9])]);

// THEM sends a photo in message 7; `state` is what the site does with it.
async function photoSite({ caption = '', swap = false } = {}) {
	const jpeg = jpegOf(640, 480, 'a');
	const photo = await dme2ee.sealPhoto(jpeg);
	const theirs = await dme2ee.newDeviceKey(true);
	const other = await dme2ee.newDeviceKey(true);
	const nonce = 'nonce-photo1';
	const state = { mode: 'ok', deleted: false, fetches: 0, posted: [], mine: null, cipher: null };
	const seal = (from, info) => dme2ee.seal(dme2ee.photoWords(caption), [state.mine, listedKey(theirs)], { from, sender: THEM, recipient: ME, nonce, photo: info });
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 'token1' })],
		[/v2\/app\/messages\.php/, async (url, init) => {
			if (init.body) {
				const form = Object.fromEntries(new URLSearchParams(init.body));
				state.posted.push(form);
				if (form.action === 'register_key') state.mine = { device: await dme2ee.deviceId(form.public_key), key: form.public_key };
				return json({ ok: true, api: 1 });
			}
			const query = new URL(url).searchParams;
			if (query.get('photo')) {
				state.fetches++;
				if (state.mode === 'down') throw new TypeError('fetch failed');
				if (state.mode === 'gone') return json({ ok: false, api: 1, reason: 'not_found' }, 404);
				const bytes = state.mode === 'swapped' ? (await dme2ee.sealPhoto(jpegOf(640, 480, 'b'))).sealed : photo.sealed;
				return new Response(bytes, { headers: { 'content-type': 'application/octet-stream' } });
			}
			if (state.mine && !state.cipher) {
				state.cipher = await seal(theirs, photo.info);
				if (swap) state.cipher = JSON.stringify(Object.assign(JSON.parse(state.cipher), { p: JSON.parse(await seal(other, photo.info)).p }));
			}
			const message = { id: 7, from_me: false, nonce, sent: 1, cipher: state.deleted ? null : state.cipher, text: state.deleted ? 'This message was deleted.' : 'locked', deleted: state.deleted };
			return json({ ok: true, api: 1, messages: state.mine ? [message] : [], keys: { mine: state.mine ? [state.mine] : [], theirs: [listedKey(theirs)] },
				e2ee: { on: true, by: null }, now: 1000, me: ME, csrf: 'token1' });
		}]
	]);
	const store = new Map();
	const client = () => api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) } });
	await client().prepareMessages();
	return { state, jpeg, photo, client };
}

check('a photo: the screens get its size and caption, the main process opens it, and a report carries what the site checks it with', async () => {
	const { state, jpeg, photo, client } = await photoSite({ caption: 'dinner' });
	const reader = client();
	const body = await reader.thread(THEM);
	assert.deepStrictEqual([body.messages[0].text, body.messages[0].photo], ['\u{1F4F7} dinner', { caption: 'dinner', width: 640, height: 480 }]);
	const about = JSON.parse(photo.info);
	assert.ok(!JSON.stringify(body).includes(about.key) && !JSON.stringify(body).includes(about.sha256), 'nothing that opens it');
	assert.ok(jpeg.equals(await reader.photo(7)));
	assert.ok(jpeg.equals(await reader.photo(7)));
	assert.strictEqual(state.fetches, 1, 'asked of the site once');
	await assert.rejects(reader.photo(8), (e) => e.code === 'not_found', 'only one whose message was shown');

	await reader.reportMessage(7, 'inappropriate', 'not dinner');
	const report = state.posted.filter((p) => p.action === 'report').pop();
	assert.deepStrictEqual([report.text, report.photo_info], ['\u{1F4F7} dinner', photo.info]);
	const key = require('crypto').createHmac('sha256', Buffer.from(dme2ee.fromB64u(report.photo_seed)))
		.update('empanadas-dm/v3/photo/commit\n' + THEM + '\n' + ME + '\nnonce-photo1\n' + photo.info).digest();
	assert.ok(key.equals(Buffer.from(dme2ee.fromB64u(report.franking))), 'the photo is the one its franking key was made over');

	state.deleted = true;
	assert.strictEqual((await reader.thread(THEM)).messages[0].photo, undefined);
	await assert.rejects(reader.photo(7), (e) => e.code === 'not_found', 'gone from here once deleted');
});

check('a photo that is gone, swapped, broken or out of reach says which, and only the last is worth another try', async () => {
	const { state, jpeg, client } = await photoSite();
	const reader = client();
	assert.deepStrictEqual((await reader.thread(THEM)).messages[0].photo, { caption: '', width: 640, height: 480 });
	for (const [mode, code] of [['gone', 'not_found'], ['swapped', 'bad_photo'], ['down', 'network']]) {
		state.mode = mode;
		await assert.rejects(reader.photo(7), (e) => e.code === code, mode);
	}
	state.mode = 'ok';
	assert.ok(jpeg.equals(await reader.photo(7)));

	const broken = await photoSite({ caption: 'hi', swap: true });
	const other = broken.client();
	const m = (await other.thread(THEM)).messages[0];
	assert.deepStrictEqual([m.text, m.photo], ['\u{1F4F7} hi', { caption: 'hi', broken: true }], 'the words still show');
	await assert.rejects(other.photo(7), (e) => e.code === 'bad_photo');
	await other.reportMessage(7, 'spam');
	assert.strictEqual(broken.state.posted.pop().photo_seed, undefined, 'reported by its words alone');
	assert.strictEqual(broken.state.fetches, 0);
});

// What a multipart post carries: { fields, files }.
function multipartOf(init) {
	const boundary = /^multipart\/form-data; boundary=(.+)$/.exec(init.headers['Content-Type'])[1];
	const body = Buffer.from(init.body).toString('latin1');
	const fields = {}, files = {};
	for (const part of body.split('--' + boundary).slice(1, -1)) {
		const at = part.indexOf('\r\n\r\n');
		const [, name, file] = /name="([^"]+)"(; filename=)?/.exec(part.slice(0, at));
		const value = Buffer.from(part.slice(at + 4, -2), 'latin1');
		if (file) files[name] = value;
		else fields[name] = value.toString('utf8');
	}
	return { fields, files };
}

// The site taking photos from ME. `state.refuse`: [action, reason, status] for the next ones; `state.down`: actions that can't be reached.
async function photoTaker() {
	const theirs = await dme2ee.newDeviceKey(true);
	const state = { uploads: [], sends: [], refuse: [], down: [], mine: null, theirs };
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 'token1' })],
		[/v2\/app\/messages\.php/, async (url, init) => {
			if (!init.body) {
				return json({ ok: true, api: 1, messages: [], keys: { mine: state.mine ? [state.mine] : [], theirs: [listedKey(theirs)] },
					e2ee: { on: false, by: null }, photos: { max_bytes: 1884188, webp: true }, now: 1000, me: ME, csrf: 'token1' });
			}
			const { fields: form, files } = typeof init.body === 'string' ? { fields: Object.fromEntries(new URLSearchParams(init.body)) } : multipartOf(init);
			if (state.down.includes(form.action)) throw new TypeError('fetch failed');
			const at = state.refuse.findIndex((r) => r[0] === form.action);
			if (at >= 0) {
				const [, reason, status] = state.refuse.splice(at, 1)[0];
				return json({ ok: false, api: 1, reason }, status);
			}
			if (form.action === 'register_key') state.mine = { device: await dme2ee.deviceId(form.public_key), key: form.public_key };
			if (form.action === 'photo') {
				state.uploads.push({ to: form.to, csrf: form.csrf, sealed: files.photo });
				return json({ ok: true, api: 1, photo: String(state.uploads.length).padStart(32, '0') });
			}
			if (form.action === 'send') {
				state.sends.push(form);
				return json({ ok: true, api: 1, message: { id: 70 + state.sends.length, from_me: true, cipher: form.cipher, nonce: form.nonce, sent: 5 }, duplicate: false });
			}
			return json({ ok: true, api: 1 });
		}]
	]);
	const store = new Map();
	const client = () => api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) } });
	const reader = client();
	await reader.prepareMessages();
	return { state, reader, client };
}

const webpOf = (width, height) => {
	const frame = Buffer.concat([Buffer.from([0x10, 0, 0, 0x9D, 1, 0x2A, width & 255, width >> 8, height & 255, height >> 8]), Buffer.alloc(4000, 7)]);
	const head = Buffer.alloc(20);
	head.write('RIFF', 0, 'latin1');
	head.writeUInt32LE(12 + frame.length, 4);
	head.write('WEBPVP8 ', 8, 'latin1');
	head.writeUInt32LE(frame.length, 16);
	return Buffer.concat([head, frame]);
};

check('a photo from here is uploaded sealed, then sent with what opens it, encrypted whatever the conversation is', async () => {
	const { state, reader } = await photoTaker();
	const cache = dmcache.createMessageCache(fs.mkdtempSync(path.join(tmp, 'sent-')));
	assert.deepStrictEqual((await reader.thread(THEM)).photos, { max_bytes: 1884188, webp: true, here: true, opens: true });
	const webp = webpOf(1440, 1080);
	assert.deepStrictEqual(await reader.holdPhoto('nonce-out-1', new Uint8Array(webp)), { width: 1440, height: 1080 });
	assert.ok(webp.equals((await reader.outgoingPhoto('nonce-out-1')).picture), 'to show meanwhile');
	const [reply, again] = await Promise.all([1, 2].map(() => reader.sendPhoto(THEM, ' lunch ', 'nonce-out-1', 12, cache.unsent, cache.photos('42'))));
	assert.strictEqual(reply, again);
	assert.deepStrictEqual([state.uploads.length, state.sends.length], [1, 1], 'asked for twice, sent once');
	assert.deepStrictEqual([state.uploads[0].to, state.uploads[0].csrf], [THEM.replace(/-/g, ''), 'token1']);
	const sent = state.sends[0];
	assert.deepStrictEqual([sent.photo, sent.reply_to, sent.nonce, sent.text], ['1'.padStart(32, '0'), '12', 'nonce-out-1', undefined], 'never in plain text');
	assert.deepStrictEqual([reply.message.text, reply.message.photo], ['\u{1F4F7} lunch', { caption: 'lunch', width: 1440, height: 1080 }]);

	const got = await dme2ee.opening(sent.cipher, state.theirs, { sender: ME, recipient: THEM, nonce: 'nonce-out-1' });
	assert.strictEqual(got.text, '\u{1F4F7} lunch');
	const theirs = Buffer.from(await dme2ee.openPhoto(state.uploads[0].sealed, got.photo));
	assert.ok(webp.equals(theirs));
	assert.strictEqual(dme2ee.photoType(theirs), 'image/webp');
	assert.ok(webp.equals(await reader.photo(reply.message.id, cache.photos('42'))), 'kept here, not fetched back');
	await assert.rejects(reader.outgoingPhoto('nonce-out-1', cache.unsent), (e) => e.code === 'photo_lost', 'and no longer waiting');

	await assert.rejects(reader.holdPhoto('nonce-out-2', new Uint8Array(Buffer.from('GIF89a'))), (e) => e.code === 'bad_photo');
	await assert.rejects(reader.holdPhoto('nonce-out-2', new Uint8Array(Buffer.concat([jpegOf(9, 9, 'x'), Buffer.alloc(2e6)]))), (e) => e.code === 'too_large');
});

check('a photo that did not go waits on this computer, and goes again without another upload unless the site let it go', async () => {
	const { state, reader, client } = await photoTaker();
	const dir = fs.mkdtempSync(path.join(tmp, 'unsent-'));
	const cache = dmcache.createMessageCache(dir);
	const file = path.join(dir, 'unsent-photos', 'nonce-wait-1.json');
	await reader.holdPhoto('nonce-wait-1', new Uint8Array(jpegOf(640, 480, 'w')));
	assert.ok(await reader.keepPhoto('nonce-wait-1', cache.unsent));
	state.down = ['send'];
	const send = (from) => from.sendPhoto(THEM, '', 'nonce-wait-1', null, cache.unsent, null);
	await assert.rejects(send(reader), (e) => e.code === 'network');
	state.down = [];
	state.refuse = [['send', 'photo_gone', 409]];
	await send(reader);
	assert.deepStrictEqual(state.uploads.length, 2, 'only once the site let it go');
	assert.ok(state.uploads[0].sealed.equals(state.uploads[1].sealed));
	assert.ok(!fs.existsSync(file), 'gone from here once sent');

	await reader.holdPhoto('nonce-wait-1', new Uint8Array(jpegOf(640, 480, 'w')));
	await reader.keepPhoto('nonce-wait-1', cache.unsent);
	const later = client();
	await later.prepareMessages();
	state.refuse = [['photo', 'no_keys', 409]];
	await assert.rejects(send(later), (e) => e.code === 'no_keys' && /always encrypted/.test(e.message));
	assert.strictEqual((await send(later)).message.photo.width, 640, 'from the file, after the app was closed');

	await reader.holdPhoto('nonce-wait-2', new Uint8Array(jpegOf(10, 10, 'w')));
	await reader.keepPhoto('nonce-wait-2', cache.unsent);
	cache.keep({ 'dm-unsent': JSON.stringify({ x: [{ nonce: 'nonce-wait-2' }] }) });
	cache.kept();
	assert.ok(cache.unsent.read('nonce-wait-2'), 'its message is still waiting');
	cache.keep({});
	cache.kept();
	assert.strictEqual(cache.unsent.read('nonce-wait-2'), null, 'left behind, so swept');
	await assert.rejects(later.sendPhoto(THEM, '', 'nonce-none', null, cache.unsent), (e) => e.code === 'photo_lost' && e.status === 400);
});

check('photos are kept on this computer sealed, for offline, until their message is deleted or there are too many', async () => {
	const dir = fs.mkdtempSync(path.join(tmp, 'photos-'));
	const { state, jpeg, photo, client } = await photoSite();
	const cache = dmcache.createMessageCache(dir, undefined, 45000);
	const reader = client();
	await reader.thread(THEM);
	assert.ok(jpeg.equals(await reader.photo(7, cache.photos('42'))));
	const file = path.join(dir, '42', 'photos', '7');
	assert.ok(fs.readFileSync(file).equals(Buffer.from(photo.sealed)), 'as the site has it');

	state.mode = 'down';
	const later = client();
	await later.thread(THEM);
	assert.ok(jpeg.equals(await later.photo(7, cache.photos('42'))), 'without the site');
	fs.writeFileSync(file, 'damaged');
	const again = client();
	await again.thread(THEM);
	await assert.rejects(again.photo(7, cache.photos('42')), (e) => e.code === 'network', 'a damaged one is asked for again');
	state.mode = 'ok';
	assert.ok(jpeg.equals(await again.photo(7, cache.photos('42'))));

	cache.record('42', THEM, { messages: [{ id: 7, deleted: true, text: '' }], has_more: false });
	assert.ok(!fs.existsSync(file), 'deleted with its message');
	const store = cache.photos('42');
	for (const id of [1, 2, 3]) {
		await store.write(id, Buffer.alloc(16000));
		fs.utimesSync(path.join(dir, '42', 'photos', String(id)), id, id);
	}
	await store.write(4, Buffer.alloc(16000));
	assert.deepStrictEqual(fs.readdirSync(path.join(dir, '42', 'photos')).sort(), ['3', '4'], 'the oldest go first');
	cache.clear();
	await store.write(5, Buffer.alloc(16));
	assert.ok(!fs.existsSync(dir), 'nothing written after sign-out');
});

check('a reaction to an encrypted message comes back readable, opened as the conversation\'s', async () => {
	const { site, store, client } = await messagesSite();
	await client.sendMessage(THEM, 'sealed words', 'nonce-react1');
	const reacted = await client.reactMessage(7, '\u{1F44D}', THEM);
	assert.strictEqual(reacted.message.text, 'sealed words');
	assert.strictEqual(reacted.message.sealed, false);
	const fresh = api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) } });
	await fresh.thread(THEM);
	const again = await fresh.reactMessage(7, '', THEM);
	assert.strictEqual(again.message.text, 'sealed words', 'opened with this computer\'s key, not only remembered');
});

check('an encrypted message stays encrypted when edited, even after the conversation is turned off', async () => {
	const { posted, theirs, client } = await messagesSite({ e2ee: false });
	await client.editMessage('ab12cd34000011112222333344445555', 5, 'still private', true, 'nonce-orig05');
	const edit = posted.find((p) => p.action === 'edit');
	assert.strictEqual(edit.text, undefined);
	assert.strictEqual(await dme2ee.open(edit.cipher, theirs, toThem('nonce-orig05')), 'still private', 'bound to the message it edits');
});

check('an inbox preview follows an edit, and a key the site forgot is handed over again', async () => {
	const theirs = await dme2ee.newDeviceKey(true);
	const store = new Map();
	let mine = null;
	let last = null;
	let registers = 0;
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 't' })],
		[/v2\/app\/messages\.php/, async (url, init) => {
			if (init.body) {
				const form = Object.fromEntries(new URLSearchParams(init.body));
				if (form.action === 'register_key') { registers++; mine = { device: await dme2ee.deviceId(form.public_key), key: form.public_key }; }
				return json({ ok: true, api: 1 });
			}
			if (url.includes('with=')) return json({ ok: true, api: 1, messages: [], keys: { mine: [], theirs: [] }, csrf: 't' });
			return json({ ok: true, api: 1, conversations: [{ with: { id: 'x' }, last: { id: 3, sent: 1700000000, cipher: last } }], csrf: 't' });
		}]
	]);
	const client = api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) } });
	await client.prepareMessages();
	last = await dme2ee.seal('before', [mine, { device: theirs.device, key: theirs.publicKey }]);
	assert.strictEqual((await client.conversations()).conversations[0].last.preview, 'before');
	last = await dme2ee.seal('after the edit', [mine]);
	assert.strictEqual((await client.conversations()).conversations[0].last.preview, 'after the edit');
	assert.strictEqual(registers, 1);
	await client.thread('ab12cd34000011112222333344445555');
	assert.strictEqual(registers, 2, 'the site listed none of this computer\'s keys');
});

check('a conversation is opened here; an edit is sealed again, and a delete has nothing in it', async () => {
	const { posted, client } = await messagesSite();
	const id = 'ab12cd34000011112222333344445555';
	const sent = await client.sendMessage(id, 'first try', 'nonce-edit01');
	const sealed = posted.find((p) => p.action === 'send').cipher;
	const edited = await client.editMessage(id, sent.message.id, 'second try');
	assert.strictEqual(edited.message.text, 'second try');
	assert.strictEqual(posted[posted.length - 1].action, 'edit');
	assert.strictEqual(posted[posted.length - 1].text, undefined);
	const removed = await client.deleteMessage(7);
	assert.deepStrictEqual([removed.message.deleted, removed.message.text], [true, 'Message deleted']);
	await assert.rejects(client.editMessage(id, 'x', 'hi'), (e) => e.code === 'invalid');
	const other = await dme2ee.newDeviceKey(true);
	const elsewhere = await dme2ee.seal('not for you', [{ device: other.device, key: other.publicKey }]);
	const reveal = api.createApi({ fetch: fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 't' })],
		[/v2\/app\/messages\.php/, (url, init) => init.body ? json({ ok: true, api: 1 })
			: json({ ok: true, api: 1, messages: [{ id: 1, cipher: sealed }, { id: 2, cipher: elsewhere }, { id: 3, text: 'from before' }], csrf: 't' })]
	]).fetch, dmKeys: { load: () => null, save: () => {} } });
	const body = await reveal.thread(id);
	assert.deepStrictEqual(body.messages.map((m) => [m.text, !!m.sealed]), [["\u{1F512} Can't be read on this computer", true],
		["\u{1F512} Can't be read on this computer", true], ['from before', false]]);
	assert.ok(body.messages.every((m) => m.cipher === undefined));
});

check('a message with nothing in it is refused before anything is sent', async () => {
	const site = fakeFetch([]);
	const client = api.createApi({ fetch: site.fetch });
	await assert.rejects(client.sendMessage('ab12cd34000011112222333344445555', ' \n\t '), (e) => e.code === 'empty');
	await assert.rejects(client.sendMessage('nope', 'hi'), (e) => e.code === 'invalid');
	await assert.rejects(client.reportMessage('x', 'spam'), (e) => e.code === 'invalid');
	assert.strictEqual(site.calls.length, 0);
});

check('read, block, unblock and report post what the site takes', async () => {
	const posted = [];
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, csrf: 't' })],
		[/v2\/app\/messages\.php/, (url, init) => {
			posted.push(Object.fromEntries(new URLSearchParams(init.body)));
			return json({ ok: true, api: 1, unread: 0 });
		}]
	]);
	const client = api.createApi({ fetch: site.fetch });
	const id = 'ab12cd34000011112222333344445555';
	await client.readMessages(id, 12);
	await client.readMessages(id);
	await client.unreadMessages(id);
	await client.blockPlayer(id, true);
	await client.blockPlayer(id, false);
	await client.muteConversation(id, 3600);
	await client.muteConversation(id, 'forever');
	await client.muteConversation(id, 0);
	await client.hideConversation(id, false);
	await client.hideConversation(id, true);
	await client.reportMessage(99, 'harassment', 'not nice\r\n');
	await client.reportMessage('100', 'made-up');
	assert.deepStrictEqual(posted, [
		{ action: 'read', with: id, up_to: '12', groups: '1', csrf: 't' },
		{ action: 'read', with: id, groups: '1', csrf: 't' },
		{ action: 'unread', with: id, groups: '1', csrf: 't' },
		{ action: 'block', with: id, groups: '1', csrf: 't' },
		{ action: 'unblock', with: id, groups: '1', csrf: 't' },
		{ action: 'mute', with: id, for: '3600', groups: '1', csrf: 't' },
		{ action: 'mute', with: id, for: 'forever', groups: '1', csrf: 't' },
		{ action: 'mute', with: id, for: '0', groups: '1', csrf: 't' },
		{ action: 'hide', with: id, delete: '0', groups: '1', csrf: 't' },
		{ action: 'hide', with: id, delete: '1', groups: '1', csrf: 't' },
		{ action: 'report', message: '99', reason: 'harassment', note: 'not nice', text: '', franking: '', groups: '1', csrf: 't' },
		{ action: 'report', message: '100', reason: 'other', note: '', text: '', franking: '', groups: '1', csrf: 't' }
	]);
});

check('a search walks a conversation back without opening it; a result opens around its message', async () => {
	const site = fakeFetch([[/v2\/app\/messages\.php/, () => json({ ok: true, api: 1, messages: [], csrf: 't' })]]);
	const client = api.createApi({ fetch: site.fetch });
	const id = 'ab12cd34000011112222333344445555';
	await client.thread(id, { before: 40, peek: true });
	assert.ok(site.calls[0].url.endsWith('with=' + id + '&before=40&peek=1&groups=1'));
	await client.thread(id, { around: 77 });
	assert.ok(site.calls[1].url.endsWith('with=' + id + '&around=77&groups=1'));
	await client.thread(id, { around: 'nope', peek: false });
	assert.ok(site.calls[2].url.endsWith('with=' + id + '&groups=1'));
});

check('message settings, and forgetting this computer\'s key, post what the site takes', async () => {
	const posted = [];
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 't' })],
		[/v2\/app\/messages\.php/, (url, init) => {
			if (init.body) posted.push(Object.fromEntries(new URLSearchParams(init.body)));
			return json({ ok: true, api: 1, settings: { read_receipts: false, typing: true }, csrf: 't' });
		}]
	]);
	const store = new Map([['42', { jwk: {}, publicKey: 'x', device: 'd'.repeat(32) }]]);
	const dmKeys = { load: (a) => store.get(String(a)) || null, save: (a, v) => store.set(String(a), v), forget: (a) => store.delete(String(a)) };
	const client = api.createApi({ fetch: site.fetch, dmKeys });
	await client.messageSettings({ readReceipts: false });
	await client.messageSettings({ typing: true });
	await client.messageSettings({ encrypt: false });
	await client.messageSettings({ photoDays: 30 });
	await client.messageSettings({ photoDays: 0 });
	await client.clearPhotos();
	await client.eraseMessages();
	await client.forgetMessageKey();
	assert.deepStrictEqual(posted, [
		{ action: 'settings', read_receipts: '0', groups: '1', csrf: 't' },
		{ action: 'settings', typing: '1', groups: '1', csrf: 't' },
		{ action: 'settings', encrypt: '0', groups: '1', csrf: 't' },
		{ action: 'settings', photo_days: '30', groups: '1', csrf: 't' },
		{ action: 'settings', photo_days: '0', groups: '1', csrf: 't' },
		{ action: 'clear_photos', groups: '1', csrf: 't' },
		{ action: 'erase_all', groups: '1', csrf: 't' },
		{ action: 'forget_key', device: 'd'.repeat(32), groups: '1', csrf: 't' }
	]);
	assert.strictEqual(store.has('42'), false, 'the key is gone from this computer');
});

check('photo storage, and nothing from a site from before it', async () => {
	let answer = { storage: { used: 250, limit: 1000, photos: 3, clearing: 50 }, settings: { photo_days: 30 } };
	const site = fakeFetch([[/v2\/app\/messages\.php/, () => json(Object.assign({ ok: true, api: 1, csrf: 't' }, answer))]]);
	const client = api.createApi({ fetch: site.fetch });
	assert.deepStrictEqual(await client.messageStorage(), { used: 250, limit: 1000, photos: 3, clearing: 50, days: 30 });
	assert.ok(site.calls[0].url.includes('storage=1'));
	answer = { conversations: [] };
	assert.strictEqual(await client.messageStorage(), null);
});

check('a message of nothing to see is refused before anything is sent', async () => {
	const site = fakeFetch([]);
	const client = api.createApi({ fetch: site.fetch });
	for (const blank of ['\u200B', '\u3164', '\u2800 \u2800', '\u200E']) {
		await assert.rejects(client.sendMessage('ab12cd34000011112222333344445555', blank), (e) => e.code === 'empty', JSON.stringify(blank));
	}
	assert.strictEqual(site.calls.length, 0);
	assert.strictEqual(api.messageText('a\u200Bb\u2060c'), 'abc', 'invisible breaks inside words go');
});

check('a deleted conversation\'s words go from this computer\'s copy and search', () => {
	const dir = fs.mkdtempSync(path.join(tmp, 'gone-'));
	const cache = dmcache.createMessageCache(dir);
	const a = '0123456789abcdef0123456789abcdef', p = 'ab12cd34000011112222333344445555';
	cache.record(a, p, { messages: [{ id: 1, from_me: true, text: 'mine' }], has_more: false });
	assert.ok(cache.thread(a, p));
	cache.forget(a, p);
	assert.strictEqual(cache.thread(a, p), null);
	const keysFile = path.join(dir, 'keys.json');
	const keys = require('../lib/dmkeys').createKeyStore(keysFile);
	keys.save(7, { jwk: { k: 1 }, publicKey: 'pk', device: 'd'.repeat(32) });
	assert.ok(keys.load(7));
	keys.forget(7);
	assert.strictEqual(keys.read(7).status, 'missing');
});

check('a poll that brings nothing new does not write the conversation again', () => {
	const writes = [];
	const files = new Map();
	const sealer = { read: (f) => files.get(f) || null, write: (f, v) => { writes.push(v.since); files.set(f, JSON.parse(JSON.stringify(v))); return true; } };
	const cache = dmcache.createMessageCache(fs.mkdtempSync(path.join(tmp, 'polls-')), sealer);
	const p = 'ab12cd34000011112222333344445555';
	const page = (now, extra) => Object.assign({ with: { id: p }, can_message: true, messages: [{ id: 1, from_me: true, text: 'mine' }], has_more: false, now }, extra);
	cache.record('7', p, page(1000));
	cache.record('7', p, page(1004), { since: 1000 });
	cache.record('7', p, page(1008), { since: 1004 });
	assert.deepStrictEqual(writes, [1000]);
	assert.strictEqual(cache.thread('7', p).since, 1008);
	cache.record('7', p, page(1012, { changed: [{ id: 1, from_me: true, text: 'edited' }], messages: [] }), { since: 1008, after: 1 });
	assert.strictEqual(writes.length, 2, 'an edit was not written');
	cache.record('7', p, { with: { id: p }, can_message: true, messages: [], now: 1400 }, { since: 1012, after: 1 });
	assert.strictEqual(writes.length, 3, 'since fell too far behind');
});

check('conversations are kept under the site\'s numeric account id', () => {
	const cache = dmcache.createMessageCache(fs.mkdtempSync(path.join(tmp, 'numeric-')));
	const p = 'ab12cd34000011112222333344445555';
	cache.record('7', p, { messages: [{ id: 1, from_me: true, text: 'mine' }], has_more: false });
	assert.ok(cache.thread(7, p));
	cache.forgetAccount('7');
	assert.strictEqual(cache.thread('7', p), null);
	assert.deepStrictEqual(cache.record('../7', p, { messages: [] }), { joined: false, since: null });
});

check('a reply that didn\'t send goes after what was typed in its conversation', () => {
	const cache = dmcache.createMessageCache(fs.mkdtempSync(path.join(tmp, 'draft-')));
	const p = 'ab12cd34000011112222333344445555', mine = 'dm-drafts:' + 'c'.repeat(32);
	cache.keepDraft(p, 'on my way');
	assert.deepStrictEqual(JSON.parse(cache.kept()['dm-drafts']), { [p]: 'on my way' });
	cache.keep({ [mine]: JSON.stringify({ [p]: 'half typed' }) });
	cache.keepDraft(p.toUpperCase(), 'on my way');
	assert.deepStrictEqual(JSON.parse(cache.kept()[mine]), { [p]: 'half typed\non my way' });
	assert.strictEqual(cache.keepDraft('nobody', 'x'), false);
});

check('the site\'s reasons for a message become sentences the screen can switch on', () => {
	const refused = (reason, extra = {}, status = 403) => {
		try {
			api.messagesBody(JSON.stringify(Object.assign({ ok: false, api: 1, reason }, extra)), status);
		} catch (err) {
			return err;
		}
		throw new Error(reason + ' was not refused');
	};
	assert.strictEqual(refused('not_friends').code, 'not_friends');
	assert.strictEqual(refused('not_friends').message, 'You can only message friends.');
	assert.strictEqual(refused('unavailable').code, 'unavailable');
	assert.strictEqual(refused('unverified').code, 'unverified');
	assert.strictEqual(refused('rate_limited', {}, 429).code, 'rate_limited');
	assert.strictEqual(refused('too_long', { max_length: 1000 }, 400).message, 'That message is too long. Keep it under 1,000 characters.');
	assert.strictEqual(refused('csrf').code, 'stale_token');
	assert.strictEqual(refused('no_session', {}, 401).code, 'signed_out');
	assert.strictEqual(refused('server_error', {}, 500).code, 'server');
	assert.throws(() => api.messagesBody('<html>404</html>', 404), (e) => e.code === 'unavailable');
	assert.deepStrictEqual(api.messagesBody('{"ok":true,"api":1,"x":1}', 200), { ok: true, api: 1, x: 1 });
});

check('a message is tidied as the site tidies it', () => {
	assert.strictEqual(api.messageText('  a\r\nb\rc\t d  \n\n\n\ne  '), 'a\nb\nc  d\n\ne');
	assert.strictEqual(api.messageText(null), '');
	assert.strictEqual(api.messageText('<b>x</b> & y'), '<b>x</b> & y');
	assert.ok(api.isMessageNonce('a1b2c3d4'));
	assert.ok(!api.isMessageNonce('a1b2c3d'));
	assert.ok(!api.isMessageNonce('x'.repeat(33)));
	assert.strictEqual(api.MESSAGE_MAX, 1000);
});

check('a refusal says its status, so only a 403 closes the conversation', () => {
	const refused = (reason, status) => { try { api.messagesBody(JSON.stringify({ ok: false, api: 1, reason }), status); } catch (err) { return err; } };
	assert.deepStrictEqual([refused('unavailable', 403).status, refused('unavailable', 503).status], [403, 503]);
});

check('control characters and ones that reorder text are taken out, as the site does', () => {
	assert.strictEqual(api.messageText('a‮b\u0007c﻿'), 'abc');
});

function lockableStore() {
	const file = path.join(tmp, 'keys-' + Math.random().toString(16).slice(2) + '.json');
	const keychain = { open: true, isEncryptionAvailable: () => true,
		encryptString: (t) => Buffer.from('k:' + t), decryptString: (b) => { if (!keychain.open) throw new Error('denied'); return b.toString().slice(2); } };
	return { keychain, store: require('../lib/dmkeys').createKeyStore(file, keychain) };
}

check('a key the keychain won\'t open now is kept, not written over', async () => {
	const { keychain, store } = lockableStore();
	const first = await dme2ee.newDeviceKey(true);
	store.save(42, { jwk: await dme2ee.exportPrivate(first.privateKey), publicKey: first.publicKey, device: first.device });
	assert.strictEqual(store.read(42).status, 'ok');
	keychain.open = false;
	assert.strictEqual(store.read(42).status, 'locked');
	assert.strictEqual(store.load(42), null);
	const second = await dme2ee.newDeviceKey(true);
	store.save(42, { jwk: await dme2ee.exportPrivate(second.privateKey), publicKey: second.publicKey, device: second.device });
	keychain.open = true;
	assert.strictEqual(store.load(42).device, second.device, 'the new key is the one in use');
	assert.deepStrictEqual(store.retired(42).map((k) => k.device), [first.device], 'and the old one is still there');
	assert.strictEqual(store.read(7).status, 'missing');
});

check('what was sealed for a retired key still opens, from the site\'s word on who sent it', async () => {
	const { keychain, store } = lockableStore();
	const old = await dme2ee.newDeviceKey(true);
	store.save('42', { jwk: await dme2ee.exportPrivate(old.privateKey), publicKey: old.publicKey, device: old.device });
	const friend = await dme2ee.newDeviceKey(true);
	const ctx = { sender: THEM, recipient: ME, nonce: 'nonce-from-them' };
	const forOld = await dme2ee.seal('sealed for the old key', [{ device: old.device, key: old.publicKey }], Object.assign({ from: friend }, ctx));
	const gets = [];
	let registered = 0;
	keychain.open = false;
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 't' })],
		[/v2\/app\/messages\.php/, (url, init) => {
			if (init.body) { registered++; return json({ ok: true, api: 1 }); }
			gets.push(url);
			return json({ ok: true, api: 1, me: ME, keys: { mine: [], theirs: [] }, e2ee: { on: true }, csrf: 't', device_known: registered > 1 ? true : false,
				messages: [{ id: 1, from_me: false, nonce: 'nonce-from-them', cipher: forOld }, { id: 2, from_me: false, nonce: 'moved', cipher: forOld }] });
		}]
	]);
	const client = api.createApi({ fetch: site.fetch, dmKeys: store });
	await client.prepareMessages();
	assert.notStrictEqual(store.read('42').status, 'ok', 'still locked: a new key was made');
	keychain.open = true;
	assert.notStrictEqual(store.load('42').device, old.device);
	const body = await client.thread(THEM);
	assert.deepStrictEqual(body.messages.map((m) => [m.text, !!m.sealed]), [['sealed for the old key', false], ["\u{1F512} Can't be read on this computer", true]],
		'opened by the retired key, and not when said to be another message');
	assert.ok(gets.every((u) => u.includes('device=')), 'every GET names this computer\'s key');
	assert.ok(registered >= 2, 'a key the site said it didn\'t have is handed over again');
});

check('a device that appears in an encrypted conversation is said once', async () => {
	const book = new Map();
	const deviceBook = { get: (a, p) => book.get(a + p) || null, set: (a, p, v) => book.set(a + p, v) };
	let theirs = [{ device: 'a'.repeat(32), key: 'x' }], mine = [];
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 't' })],
		[/v2\/app\/messages\.php/, (url, init) => init.body ? json({ ok: true, api: 1 })
			: json({ ok: true, api: 1, me: ME, messages: [], keys: { mine, theirs }, e2ee: { on: true }, csrf: 't' })]
	]);
	const store = new Map();
	const client = api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) }, deviceBook });
	await client.prepareMessages();
	assert.strictEqual((await client.thread(THEM)).new_devices, undefined, 'nothing the first time');
	theirs = theirs.concat([{ device: 'b'.repeat(32), key: 'y' }]);
	assert.deepStrictEqual((await client.thread(THEM)).new_devices, { theirs: 1, mine: 0, theirsRecovery: false, mineRecovery: false });
	assert.strictEqual((await client.thread(THEM)).new_devices, undefined, 'and then it is known');
	theirs = theirs.concat([{ device: 'c'.repeat(32), key: 'z', recovery: true }]);
	assert.deepStrictEqual((await client.thread(THEM)).new_devices, { theirs: 0, mine: 0, theirsRecovery: true, mineRecovery: false }, 'a recovery key is said as such');
	mine = [{ device: 'd'.repeat(32), key: 'w' }];
	assert.deepStrictEqual((await client.thread(THEM)).new_devices, { theirs: 0, mine: 1, theirsRecovery: false, mineRecovery: false }, 'a new device of the player\'s own is said');
});

check('a device first seen on a walk for search is still said when the conversation is opened', async () => {
	const book = new Map();
	const deviceBook = { get: (a, p) => book.get(a + p) || null, set: (a, p, v) => book.set(a + p, v) };
	let theirs = [{ device: 'a'.repeat(32), key: 'x' }];
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 't' })],
		[/v2\/app\/messages\.php/, (url, init) => init.body ? json({ ok: true, api: 1 })
			: json({ ok: true, api: 1, me: ME, messages: [], keys: { mine: [], theirs }, e2ee: { on: true }, csrf: 't' })]
	]);
	const store = new Map();
	const client = api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) }, deviceBook });
	await client.prepareMessages();
	await client.thread(THEM);
	theirs = theirs.concat([{ device: 'b'.repeat(32), key: 'y' }]);
	assert.strictEqual((await client.thread(THEM, { peek: true })).new_devices, undefined);
	assert.strictEqual((await client.thread(THEM)).new_devices.theirs, 1);
});

check('a device added while encryption is off is said once it is on again', async () => {
	const book = new Map();
	const deviceBook = { get: (a, p) => book.get(a + p) || null, set: (a, p, v) => book.set(a + p, v) };
	let theirs = [{ device: 'a'.repeat(32), key: 'x' }], on = true;
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 't' })],
		[/v2\/app\/messages\.php/, (url, init) => init.body ? json({ ok: true, api: 1 })
			: json({ ok: true, api: 1, me: ME, messages: [], keys: { mine: [], theirs }, e2ee: { on }, csrf: 't' })]
	]);
	const store = new Map();
	const client = api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) }, deviceBook });
	await client.prepareMessages();
	await client.thread(THEM);
	on = false;
	theirs = theirs.concat([{ device: 'b'.repeat(32), key: 'y' }]);
	assert.strictEqual((await client.thread(THEM)).new_devices, undefined);
	on = true;
	assert.strictEqual((await client.thread(THEM)).new_devices.theirs, 1);
});

check('the inbox doesn\'t show words said to be theirs from a device never seen', async () => {
	const friend = await dme2ee.newDeviceKey(true);
	const impostor = await dme2ee.newDeviceKey(true);
	const book = new Map([['42' + THEM, { theirs: [friend.device], mine: [] }]]);
	const deviceBook = { get: (a, p) => book.get(a + p) || null, set: (a, p, v) => book.set(a + p, v) };
	const store = new Map();
	let last = null;
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 't' })],
		[/v2\/app\/messages\.php/, (url, init) => init.body ? json({ ok: true, api: 1 })
			: json({ ok: true, api: 1, me: ME, conversations: [{ with: { id: THEM }, last }], csrf: 't' })]
	]);
	const client = api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) }, deviceBook });
	await client.prepareMessages();
	const mine = store.get('42');
	const from = async (key, id, nonce) => ({ id, from_me: false, nonce,
		cipher: await dme2ee.seal('hello', [{ device: mine.device, key: mine.publicKey }], { from: key, sender: THEM, recipient: ME, nonce }) });
	last = await from(friend, 1, 'nonce-friend1');
	assert.strictEqual((await client.conversations()).conversations[0].last.preview, 'hello');
	last = await from(impostor, 2, 'nonce-other12');
	assert.match((await client.conversations()).conversations[0].last.preview, /Encrypted message$/);
});

check('a backup that stopped part way says so and is finished later', async () => {
	const book = new Map();
	const deviceBook = { get: (a, p) => book.get(a + p) || null, set: (a, p, v) => book.set(a + p, v) };
	const recovery = { available: true, set: false, passkeys: [] };
	const asked = [];
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 'token1' })],
		[/v2\/app\/messages\.php/, async (url, init) => {
			if (!init.body) {
				const q = new URL(url).searchParams;
				if (!q.get('grants')) return json({ ok: true, api: 1, csrf: 'token1', recovery });
				asked.push(q.get('for'));
				return json({ ok: true, api: 1, items: [], next: q.get('before') ? 0 : 50, done: !!q.get('before'), read: 1, total: 2, unopenable: 0 });
			}
			const form = Object.fromEntries(new URLSearchParams(init.body));
			if (form.action === 'recovery_set') Object.assign(recovery, { set: true, pin: true, device: await dme2ee.deviceId(form.public_key) });
			return json({ ok: true, api: 1, recovery });
		}]
	]);
	const store = new Map();
	const start = () => api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) }, deviceBook });
	const first = start();
	await assert.rejects(first.setUpRecovery('4829'), (e) => e.code === 'invalid');
	await first.setUpRecovery('482913');
	assert.strictEqual((await first.historyStep()).done, false);
	const next = start();
	assert.strictEqual((await next.recoveryState()).unfinished, true, 'after the app was closed');
	await next.finishBackup();
	await next.historyStep();
	assert.strictEqual((await next.historyStep()).done, true);
	assert.deepStrictEqual([...new Set(asked)], [recovery.device]);
	assert.strictEqual((await next.recoveryState()).unfinished, false);
	await assert.rejects(next.finishBackup(), (e) => e.code === 'not_found');

	await next.setUpRecovery('482913');
	recovery.device = 'f'.repeat(32);
	const other = start();
	assert.strictEqual((await other.recoveryState()).unfinished, false, 'another device made a new backup');
	await assert.rejects(other.finishBackup(), (e) => e.code === 'not_found', 'never a key the site names');
});

check('a conversation says which device sealed each message, and every device seen for each side', async () => {
	const friend = await dme2ee.newDeviceKey(true);
	const impostor = await dme2ee.newDeviceKey(true);
	const store = new Map();
	const book = new Map();
	const deviceBook = { get: (a, p) => book.get(a + p) || null, set: (a, p, v) => book.set(a + p, v) };
	const client = api.createApi({ fetch: (...args) => site.fetch(...args), dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) }, deviceBook });
	let messages = [];
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 't' })],
		[/v2\/app\/messages\.php/, (url, init) => init.body ? json({ ok: true, api: 1 })
			: json({ ok: true, api: 1, me: ME, messages, keys: { mine: [], theirs: [{ device: friend.device, key: friend.publicKey }] }, e2ee: { on: true }, csrf: 't' })]
	]);
	await client.prepareMessages();
	const mine = store.get('42');
	const to = [{ device: mine.device, key: mine.publicKey }];
	const ctx = (nonce) => ({ sender: THEM, recipient: ME, nonce });
	messages = [
		{ id: 1, from_me: false, nonce: 'nonce-friend1', cipher: await dme2ee.seal('from their phone', to, Object.assign({ from: friend }, ctx('nonce-friend1'))) },
		{ id: 2, from_me: false, nonce: 'nonce-other12', cipher: await dme2ee.seal('from nowhere', to, Object.assign({ from: impostor }, ctx('nonce-other12'))) },
		{ id: 3, from_me: false, nonce: 'nonce-v1v1v1v1', sent: 1700000000, cipher: await dme2ee.seal('no sender at all', to) },
		{ id: 4, from_me: false, nonce: 'nonce-v1v1v1v2', sent: 1797768000, cipher: await dme2ee.seal('from after they stopped', to) }
	];
	const body = await client.thread(THEM);
	assert.deepStrictEqual(body.messages.map((m) => [m.text, m.sealer]),
		[['from their phone', friend.device], ['from nowhere', impostor.device], ['no sender at all', ''], ["\u{1F512} Can't be read on this computer", undefined]],
		'both open; the sealing device is said, and an old kind only from before the site stopped taking them');
	assert.deepStrictEqual(body.known_devices.theirs, [friend.device]);
	assert.ok(body.known_devices.mine.includes(mine.device), 'this computer is one of mine');
	assert.strictEqual(body.keys, undefined, 'the keys themselves stay in the main process');
});

// THEM's conversation as the site has it: `state` is changed by the tests. book: the device book.
async function friendSite() {
	const theirs = await dme2ee.newDeviceKey(true);
	const state = { mine: null, theirs: [listedKey(theirs)], others: [], messages: [], posted: [], photos: 0, down: false, refuse: null };
	const site = fakeFetch([
		[/v2\/app\/account/, () => { if (state.down) throw new TypeError('fetch failed'); return json({ ok: true, api: 1, account: { id: 42 }, csrf: 't' }); }],
		[/v2\/app\/messages\.php/, async (url, init) => {
			if (state.down) throw new TypeError('fetch failed');
			if (init.body && !(typeof init.body === 'string')) { state.photos++; return json({ ok: true, api: 1, photo: 'up1' }); }
			if (init.body) {
				const form = Object.fromEntries(new URLSearchParams(init.body));
				state.posted.push(form);
				if (form.action === 'register_key') state.mine = { device: await dme2ee.deviceId(form.public_key), key: form.public_key };
				if (state.refuse) return json(Object.assign({ ok: false, api: 1 }, state.refuse), 429);
				if (!form.cipher) return json({ ok: true, api: 1 });
				return json({ ok: true, api: 1, message: { id: Number(form.message) || 100 + state.posted.length, from_me: true, text: 'locked', cipher: form.cipher, nonce: form.nonce || 'nonce-edited', sent: 1000 } });
			}
			return json({ ok: true, api: 1, me: ME, messages: new URL(url).searchParams.get('after') ? [] : state.messages, e2ee: { on: true }, now: 1000, csrf: 't',
				keys: { mine: [].concat(state.mine || [], state.others), theirs: state.theirs } });
		}]
	]);
	const store = new Map();
	const book = new Map();
	const deviceBook = { get: (a, p) => book.get(a + ':' + p) || null, set: (a, p, v) => book.set(a + ':' + p, v), players: (a) => [...book.keys()].filter((k) => k.startsWith(a + ':')).map((k) => k.slice(a.length + 1)) };
	const start = () => api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) }, deviceBook });
	const client = start();
	await client.prepareMessages();
	return { state, theirs, client, start, book };
}

check('what was kept opens after a restart without a connection', async () => {
	const { state, theirs, start } = await friendSite();
	const cipher = await dme2ee.seal('on the train', [state.mine, listedKey(theirs)], { from: theirs, sender: THEM, recipient: ME, nonce: 'nonce-train1' });
	const kept = { messages: [{ id: 5, from_me: false, nonce: 'nonce-train1', sent: 1000, cipher }] };
	state.down = true;
	const later = start();
	later.knowAccount('42', ME);
	assert.strictEqual((await later.revealCached(THEM, kept)).messages[0].text, 'on the train');
	await assert.rejects(later.sendMessage(THEM, 'back soon', 'nonce-train2'), (e) => e.code === 'network');
	state.down = false;
	await later.sendMessage(THEM, 'back soon', 'nonce-train2');
	const actions = state.posted.map((p) => p.action);
	assert.ok(actions.lastIndexOf('register_key') > 0 && actions.lastIndexOf('register_key') < actions.indexOf('send'), 'the site has the key before anything is sealed with it');
});

check('a message says when it was sent and after which, which an edit keeps, and the screens get what to compare', async () => {
	const { state, theirs, client } = await friendSite();
	const from = (id, nonce, me, sender) => ({ id, from_me: me, nonce, sent: 990, cipher: sender });
	const ask = { from: theirs, sender: THEM, recipient: ME, nonce: 'nonce-first1', stamp: { time: 990, own: 0, other: 0 } };
	const first = await dme2ee.seal('dinner?', [state.mine, listedKey(theirs)], ask);
	state.messages = [from(7, 'nonce-first1', false, first), { id: 8, from_me: true, nonce: 'nonce-mine01', sent: 995, text: 'plain', cipher: null }];
	const body = await client.thread(THEM);
	const ref = { theirs: await dme2ee.reference({ sender: THEM, recipient: ME, nonce: 'nonce-first1' }), mine: await dme2ee.reference({ sender: ME, recipient: THEM, nonce: 'nonce-mine01' }) };
	assert.deepStrictEqual(body.messages.map((m) => [m.ref, m.stamp, m.encrypted]), [[ref.theirs, { time: 990, own: 0, other: 0 }, true], [ref.mine, undefined, undefined]]);
	assert.strictEqual(body.was_encrypted, true);

	const before = Math.floor(Date.now() / 1000);
	const sent = await client.sendMessage(THEM, 'at seven', 'nonce-second');
	const stamp = (await dme2ee.opening(state.posted.find((p) => p.action === 'send').cipher, theirs, toThem('nonce-second'))).stamp;
	assert.ok(stamp.time >= before && stamp.time <= before + 5, 'by this computer\'s clock');
	assert.deepStrictEqual([stamp.own, stamp.other], [ref.mine, ref.theirs]);
	assert.deepStrictEqual(sent.message.stamp, stamp);

	const third = await client.sendMessage(THEM, 'or eight', 'nonce-third1');
	assert.strictEqual(third.message.stamp.own, sent.message.ref, 'after the one before it');
	await client.editMessage(THEM, sent.message.id, 'at six', true, 'nonce-second');
	const edit = await dme2ee.opening(state.posted.find((p) => p.action === 'edit').cipher, theirs, toThem('nonce-second'));
	assert.deepStrictEqual([edit.text, edit.stamp], ['at six', stamp]);
});

check('what the site says of its own about a message isn\'t taken for what this computer found', async () => {
	const { state, client } = await friendSite();
	state.messages = [{ id: 7, from_me: false, nonce: 'nonce-plain7', sent: 990, text: 'really them', cipher: null, encrypted: true, sealer: state.theirs[0].device, stamp: { time: 1 }, photo: { width: 1, height: 1 } }];
	const [m] = (await client.thread(THEM)).messages;
	assert.deepStrictEqual([m.text, m.encrypted, m.sealer, m.stamp, m.photo], ['really them', undefined, undefined, undefined, undefined]);
});

check('friends compare a code made of both players\' devices; nothing goes to one added later until the player says so', async () => {
	const { state, client, start, book } = await friendSite();
	assert.strictEqual((await client.thread(THEM)).verified, null);
	const code = await client.friendCode(THEM);
	assert.strictEqual(code.code, await dme2ee.verifyCode({ player: THEM, devices: [state.theirs[0].device] }, { player: ME, devices: [state.mine.device] }), 'the same on the friend\'s');
	assert.strictEqual(code.link, 'https://empanadas.io/v2/messages#verify=' + code.code);
	assert.strictEqual(code.lines.join('').replace(/-/g, ''), code.code);
	await assert.rejects(client.verifyFriend(THEM, code.code.split('').reverse().join('')), (e) => e.code === 'codes_differ');
	assert.deepStrictEqual((await client.verifyFriend(THEM, code.code)).verified, { ok: true, theirs: false, mine: false });
	await client.sendMessage(THEM, 'private', 'nonce-verify1');

	const added = await dme2ee.newDeviceKey(true);
	state.theirs = state.theirs.concat(listedKey(added));
	assert.deepStrictEqual((await client.thread(THEM)).verified, { ok: false, theirs: true, mine: false });
	const posts = state.posted.length;
	await assert.rejects(client.sendMessage(THEM, 'more', 'nonce-verify2'), (e) => e.code === 'devices_changed');
	await client.holdPhoto('nonce-verify3', jpegOf(640, 480, 'a'));
	await assert.rejects(client.sendPhoto(THEM, '', 'nonce-verify3'), (e) => e.code === 'devices_changed');
	assert.deepStrictEqual([state.posted.length, state.photos], [posts, 0], 'nor is a photo uploaded');
	assert.strictEqual((await start().thread(THEM)).verified.ok, false, 'kept between launches');

	assert.strictEqual((await client.takeDevices(THEM)).verified, null, 'no longer verified');
	await client.sendMessage(THEM, 'more', 'nonce-verify2');
	assert.ok(JSON.parse(state.posted[state.posted.length - 1].cipher).k[added.device]);

	await client.verifyFriend(THEM, (await client.friendCode(THEM)).code);
	const phone = await dme2ee.newDeviceKey(true);
	state.others = [listedKey(phone)];
	assert.deepStrictEqual((await client.thread(THEM)).verified, { ok: false, theirs: false, mine: true });
	assert.deepStrictEqual((await client.takeDevices(THEM)).verified, { ok: true, theirs: false, mine: false }, 'this player\'s own are taken as theirs');
	assert.ok(book.get('42:' + THEM).verified.mine.includes(phone.device));
	assert.strictEqual((await client.unverifyFriend(THEM)).verified, null);
	assert.strictEqual(book.get('42:' + THEM).verified, undefined);
	assert.ok(book.get('42:' + THEM).theirs.length, 'the devices seen stay');
});

check('sending too quickly says when it may go again', async () => {
	const { state, client } = await friendSite();
	state.refuse = { reason: 'rate_limited', retry_after: 17 };
	await assert.rejects(client.sendMessage(THEM, 'hey', 'nonce-quick1'), (e) => e.code === 'rate_limited' && e.retryAfter === 17);
	state.refuse = { reason: 'rate_limited', retry_after: 'soon' };
	await assert.rejects(client.sendMessage(THEM, 'hey', 'nonce-quick1'), (e) => e.code === 'rate_limited' && e.retryAfter === undefined);
});

check('a reply before the key is loaded still refuses plain text where it was encrypted', async () => {
	const book = new Map([['42' + THEM, { encrypted: true }]]);
	const deviceBook = { get: (a, p) => book.get(a + p) || null, set: (a, p, v) => book.set(a + p, v) };
	const posted = [];
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 't' })],
		[/v2\/app\/messages\.php/, (url, init) => {
			if (init.body) { posted.push(String(init.body)); return json({ ok: true, api: 1, message: { id: 9, from_me: true, text: 'hi' } }); }
			return json({ ok: true, api: 1, me: ME, messages: [], keys: { mine: [], theirs: [] }, e2ee: { on: false }, csrf: 't' });
		}]
	]);
	const client = api.createApi({ fetch: site.fetch, deviceBook });
	await assert.rejects(client.sendMessage(THEM, 'hi', 'a'.repeat(32)), (err) => err.code === 'encryption_off');
	assert.ok(!posted.some((b) => b.includes('action=send')), 'nothing was sent');
	await client.sendMessage(THEM, 'hi', 'a'.repeat(32), undefined, true);
	assert.ok(posted.some((b) => b.includes('action=send') && b.includes('text=hi')), 'sent once the player agreed');
});

check('the first inbox of a launch hands the key over', async () => {
	let registered = 0;
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 't' })],
		[/v2\/app\/messages\.php/, (url, init) => { if (init.body) registered++; return json({ ok: true, api: 1, me: ME, conversations: [], csrf: 't' }); }]
	]);
	const store = new Map();
	const client = api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) } });
	await client.conversations();
	for (let i = 0; i < 100 && !registered; i++) await new Promise((r) => setTimeout(r, 50));
	await client.conversations();
	assert.strictEqual(registered, 1);
});

const msg = (id, extra) => Object.assign({ id, from_me: false, text: 'm' + id, sent: id }, extra || {});
const KEPT_ME = 'ab12cd34000011112222333344445555';
const KEPT_THEM = 'ef56ab12000011112222333344445555';

check('the newest page that meets what was kept keeps the older ones', () => {
	const kept = dmcache.mergeThread(null, { messages: [msg(1), msg(2), msg(3)], has_more: true, now: 10 }).thread;
	assert.strictEqual(kept.has_more, true);
	const { thread, joined } = dmcache.mergeThread(kept, { messages: [msg(3, { text: 'edited' }), msg(4)], has_more: true, now: 20 });
	assert.ok(joined);
	assert.deepStrictEqual(thread.messages.map((m) => m.id), [1, 2, 3, 4]);
	assert.strictEqual(thread.messages[2].text, 'edited');
	assert.strictEqual(thread.since, 10, 'what changed in the older ones is still to be asked for');
	const poll = dmcache.mergeThread(thread, { messages: [], changed: [], now: 30 }, { after: 4, since: 20 }).thread;
	assert.strictEqual(poll.since, 10, 'a poll from later leaves it');
	const caught = dmcache.mergeThread(poll, { messages: [], changed: [msg(1, { deleted: true })], now: 40 }, { after: 4, since: 10 }).thread;
	assert.deepStrictEqual([caught.since, caught.messages[0].deleted], [40, true]);
	assert.strictEqual(dmcache.newestPage(caught).since, 40);
});

check('a poll from far below what is kept, after a jump back, leaves no gap in it', () => {
	const kept = dmcache.mergeThread(null, { messages: [msg(100), msg(101)], has_more: true, now: 10 }).thread;
	const t = dmcache.mergeThread(kept, { messages: [msg(21), msg(22)], has_newer: true, now: 20 }, { after: 20, since: 10 }).thread;
	assert.deepStrictEqual(t.messages.map((m) => m.id), [100, 101]);
});

check('a newest page past a gap replaces what was kept', () => {
	const kept = dmcache.mergeThread(null, { messages: [msg(1), msg(2)], has_more: false }).thread;
	const { thread, joined } = dmcache.mergeThread(kept, { messages: [msg(90), msg(91)], has_more: true });
	assert.ok(!joined);
	assert.deepStrictEqual(thread.messages.map((m) => m.id), [90, 91]);
	assert.strictEqual(thread.has_more, true);
});

check('older pages, polls and edits join what was kept, and only where they meet', () => {
	let t = dmcache.mergeThread(null, { messages: [msg(5), msg(6)], has_more: true }).thread;
	t = dmcache.mergeThread(t, { messages: [msg(3), msg(4)], has_more: false }, { before: 5 }).thread;
	assert.deepStrictEqual(t.messages.map((m) => m.id), [3, 4, 5, 6]);
	assert.strictEqual(t.has_more, false);
	assert.strictEqual(dmcache.mergeThread(t, { messages: [msg(1)] }, { before: 2 }).thread, t, 'a page that leaves a gap');
	t = dmcache.mergeThread(t, { messages: [msg(7)], changed: [msg(4, { deleted: true })] }, { after: 6 }).thread;
	assert.deepStrictEqual(t.messages.map((m) => m.id), [3, 4, 5, 6, 7]);
	assert.ok(t.messages[1].deleted);
});

check('a conversation keeps its newest messages, and pages come from them', () => {
	const many = Array.from({ length: dmcache.LIMIT + 20 }, (_, i) => msg(i + 1));
	const t = dmcache.mergeThread(null, { messages: many, has_more: false }).thread;
	assert.strictEqual(t.messages.length, dmcache.LIMIT);
	assert.strictEqual(t.messages[0].id, 21);
	assert.strictEqual(t.has_more, true, 'trimmed, so the site has older');
	const first = dmcache.newestPage(t);
	assert.strictEqual(first.messages.length, dmcache.PAGE);
	assert.ok(first.has_more);
	const older = dmcache.olderPage(t, first.messages[0].id);
	assert.strictEqual(older.messages[older.messages.length - 1].id, first.messages[0].id - 1);
	assert.strictEqual(dmcache.olderPage(t, 21), null, 'nothing kept before the oldest');
});

check('kept conversations are per account, on disk, and go at sign-out', () => {
	const dir = path.join(tmp, 'dm');
	const cache = dmcache.createMessageCache(dir);
	const started = cache.generation;
	cache.record(KEPT_ME, KEPT_THEM, { messages: [msg(1, { cipher: 'sealed-envelope', text: undefined })], has_more: false, with: { id: KEPT_THEM, username: 'x' } }, {});
	const reread = dmcache.createMessageCache(dir).thread(KEPT_ME, KEPT_THEM);
	assert.strictEqual(reread.messages[0].cipher, 'sealed-envelope', 'kept sealed, as the site sent it');
	assert.strictEqual(dmcache.createMessageCache(dir).thread(KEPT_THEM, KEPT_THEM), null, "another account's");
	cache.clear();
	cache.record(KEPT_ME, KEPT_THEM, { messages: [msg(2)] }, {}, started);
	assert.strictEqual(dmcache.createMessageCache(dir).thread(KEPT_ME, KEPT_THEM), null, 'a save from before sign-out');
});


check('passkey links: only well-formed ones for the passkey host', () => {
	const t = 'a'.repeat(43), e = 'B'.repeat(87), c = 'c'.repeat(60);
	assert.ok(api.isPasskeyLink(`empanadas-io://passkey?t=${t}&e=${e}&c=${c}`));
	assert.ok(!api.isPasskeyLink(`empanadas-io://signin?t=${t}&e=${e}&c=${c}`), 'another host');
	assert.ok(!api.isPasskeyLink(`empanadas-io://passkey?t=${t.slice(1)}&e=${e}&c=${c}`), 'a short ticket');
	assert.ok(!api.isPasskeyLink(`empanadas-io://passkey?t=${t}&e=${e}&c=${c}!`), 'not base64url');
	assert.deepStrictEqual(api.recoveryShape({ set: true, passkeys: [{ credential: 'x'.repeat(20), name: 'Phone', created: 5 }, null, { name: 'no id' }] }).passkeys,
		[{ credential: 'x'.repeat(20), name: 'Phone', created: 5 }]);
});

async function passkeySite() {
	const pin = '123456';
	const made = await dme2ee.newRecovery(pin, 100000);
	const asked = await dme2ee.recoveryAuth(pin, made.request.salt, made.request.iterations);
	const recovery = await dme2ee.openRecovery({ device: made.key.device, key: made.request.public_key, sealed: made.request.sealed }, asked.wrap, true);
	const credential = 'cred-' + 'k'.repeat(20);
	const prf = new Uint8Array(32).fill(7);
	const kept = await dme2ee.passkeyRequest(recovery, prf);
	const posted = [];
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 'token1' })],
		[/v2\/app\/messages\.php/, async (url, init) => {
			if (!init.body) return json({ ok: true, api: 1, csrf: 'token1', recovery: { available: true, set: true, device: made.key.device, passkeys: [{ credential, name: 'Phone' }] } });
			const form = Object.fromEntries(new URLSearchParams(init.body));
			posted.push(form);
			if (form.action === 'register_key') return json({ ok: true, api: 1, device: await dme2ee.deviceId(form.public_key) });
			if (form.action === 'passkey_handoff') return json({ ok: true, api: 1, ticket: 'T'.repeat(43), url: '/v2/messages_passkey?t=' + 'T'.repeat(43), seconds: 600 });
			if (form.action === 'recovery_passkey_open') {
				if (form.credential !== credential || form.auth !== kept.auth) return json({ ok: false, api: 1, reason: 'wrong_key' }, 403);
				return json({ ok: true, api: 1, device: made.key.device, key: made.request.public_key, sealed: kept.sealed });
			}
			return json({ ok: true, api: 1 });
		}]
	]);
	return { site, posted, credential, prf };
}

check('a passkey through the browser: the site page seals the answer to this process, and only the waited-for ticket opens it', async () => {
	const { site, posted, credential, prf } = await passkeySite();
	const store = new Map();
	let client;
	const opened = [];
	client = api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) },
		openExternal: async (url) => {
			opened.push(url);
			const appKey = posted.find((f) => f.action === 'passkey_handoff').app_key;
			const other = await dme2ee.handoffSeal(appKey, 'U'.repeat(43), credential, prf);
			assert.deepStrictEqual(await client.passkeyLink(`empanadas-io://passkey?t=${'U'.repeat(43)}&e=${other.e}&c=${other.c}`), { handled: false }, 'another ticket');
			const sealed = await dme2ee.handoffSeal(appKey, 'T'.repeat(43), credential, prf);
			setTimeout(() => client.passkeyLink(`empanadas-io://passkey?t=${'T'.repeat(43)}&e=${sealed.e}&c=${sealed.c}`), 5);
		} });
	assert.deepStrictEqual(await client.openPasskeyRecovery(), { ready: true });
	assert.deepStrictEqual(opened, ['https://empanadas.io/v2/messages_passkey?t=' + 'T'.repeat(43)]);
	assert.strictEqual(posted.find((f) => f.action === 'passkey_handoff').mode, 'open');
	assert.strictEqual(posted.find((f) => f.action === 'recovery_passkey_open').credential, credential);
});

check('a passkey on the Mac itself: no browser; cancelling there is cancelled, and Cancel ends a browser wait', async () => {
	const { site, credential, prf } = await passkeySite();
	const store = new Map();
	const dmKeys = { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) };
	let asked = null;
	const mac = { canAsk: () => true, ask: async (allow) => { asked = allow; return { credential, prf: new Uint8Array(prf) }; }, canReadCloud: () => false };
	const native = api.createApi({ fetch: site.fetch, dmKeys, macPasskeys: mac, openExternal: () => { throw new Error('no browser'); } });
	assert.deepStrictEqual(await native.openPasskeyRecovery(), { ready: true });
	assert.deepStrictEqual(asked, [credential]);

	const said = api.createApi({ fetch: site.fetch, dmKeys, macPasskeys: Object.assign({}, mac, { ask: async () => { throw Object.assign(new Error('x'), { code: 'cancelled' }); } }) });
	await assert.rejects(said.openPasskeyRecovery(), (e) => e.code === 'cancelled');

	const waiting = api.createApi({ fetch: site.fetch, dmKeys, openExternal: async () => { setTimeout(() => waiting.passkeyCancel(), 5); } });
	await assert.rejects(waiting.openPasskeyRecovery(), (e) => e.code === 'cancelled');
});

check('add a passkey with the PIN: the shaped state still has the salt and iterations the PIN needs', async () => {
	const pin = '123456';
	const made = await dme2ee.newRecovery(pin, 100000);
	const asked = await dme2ee.recoveryAuth(pin, made.request.salt, made.request.iterations);
	const credential = 'cred-' + 'k'.repeat(20);
	const prf = new Uint8Array(32).fill(7);
	const posted = [];
	const recovery = { available: true, set: true, pin: true, device: made.key.device, key: made.request.public_key, salt: made.request.salt,
		iterations: made.request.iterations, attempts_left: 10, passkeys: [], account_passkeys: [credential] };
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 'token1' })],
		[/v2\/app\/messages\.php/, async (url, init) => {
			if (!init.body) return json({ ok: true, api: 1, csrf: 'token1', recovery });
			const form = Object.fromEntries(new URLSearchParams(init.body));
			posted.push(form);
			if (form.action === 'register_key') return json({ ok: true, api: 1, device: await dme2ee.deviceId(form.public_key) });
			if (form.action === 'recovery_open') {
				if (form.auth !== asked.auth) return json({ ok: false, api: 1, reason: 'wrong_pin', attempts_left: 9 }, 403);
				return json({ ok: true, api: 1, device: made.key.device, key: made.request.public_key, sealed: made.request.sealed });
			}
			if (form.action === 'recovery_passkey_set') return json({ ok: true, api: 1, recovery: Object.assign({}, recovery, { passkeys: [{ credential, name: 'Phone' }] }) });
			return json({ ok: true, api: 1 });
		}]
	]);
	assert.strictEqual(api.recoveryShape(recovery).salt, made.request.salt);
	assert.strictEqual(api.recoveryShape(recovery).iterations, made.request.iterations);
	const store = new Map();
	const mac = { canAsk: () => true, ask: async () => ({ credential, prf: new Uint8Array(prf) }), canReadCloud: () => false };
	const client = api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) }, macPasskeys: mac });
	const added = await client.addBackupPasskey(pin);
	assert.deepStrictEqual(added.recovery.passkeys.map((p) => p.credential), [credential]);
	const set = posted.find((f) => f.action === 'recovery_passkey_set');
	const opened = await dme2ee.openRecovery({ device: made.key.device, key: made.request.public_key, sealed: set.sealed },
		(await dme2ee.passkeyAuth(prf, made.key.device)).wrap);
	assert.strictEqual(opened.device, made.key.device);
});

check('turn on Message Backup with a synced passkey: no PIN, and the passkey opens what was sent', async () => {
	const credential = 'cred-' + 'p'.repeat(20);
	const prf = new Uint8Array(32).fill(9);
	const posted = [];
	const recovery = { available: true, set: false, passkeys: [], account_passkeys: [credential] };
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 'token1' })],
		[/v2\/app\/messages\.php/, async (url, init) => {
			if (!init.body) return json({ ok: true, api: 1, csrf: 'token1', recovery });
			const form = Object.fromEntries(new URLSearchParams(init.body));
			posted.push(form);
			if (form.action === 'register_key') return json({ ok: true, api: 1, device: await dme2ee.deviceId(form.public_key) });
			if (form.action === 'recovery_set') return json({ ok: true, api: 1, recovery: { available: true, set: true, pin: false, pin_off: true, passkeys: [{ credential, name: 'Phone' }] } });
			return json({ ok: true, api: 1 });
		}]
	]);
	const store = new Map();
	const mac = { canAsk: () => true, ask: async () => ({ credential, prf: new Uint8Array(prf), synced: true }), canReadCloud: () => false };
	const client = api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) }, macPasskeys: mac });
	const made = await client.setUpPasskeyRecovery();
	assert.strictEqual(made.ready, true);
	assert.strictEqual(made.recovery.pin_off, true);
	assert.strictEqual(made.recovery.pin, false);
	const set = posted.find((f) => f.action === 'recovery_set');
	assert.strictEqual(set.credential, credential);
	assert.ok(!('verifier' in set) && !('salt' in set), 'no PIN is sent');
	const device = await dme2ee.deviceId(set.public_key);
	const opened = await dme2ee.openRecovery({ device, key: set.public_key, sealed: set.passkey_sealed }, (await dme2ee.passkeyAuth(prf, device)).wrap);
	assert.strictEqual(opened.device, device);
	assert.strictEqual(set.passkey_auth, (await dme2ee.passkeyAuth(prf, device)).auth);
});

check('a passkey kept on one device does not turn on Message Backup by itself', async () => {
	const credential = 'cred-' + 'q'.repeat(20);
	const posted = [];
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 'token1' })],
		[/v2\/app\/messages\.php/, async (url, init) => {
			if (!init.body) return json({ ok: true, api: 1, csrf: 'token1', recovery: { available: true, set: false, account_passkeys: [credential] } });
			const form = Object.fromEntries(new URLSearchParams(init.body));
			posted.push(form);
			if (form.action === 'register_key') return json({ ok: true, api: 1, device: await dme2ee.deviceId(form.public_key) });
			return json({ ok: true, api: 1 });
		}]
	]);
	const store = new Map();
	const mac = { canAsk: () => true, ask: async () => ({ credential, prf: new Uint8Array(32).fill(3), synced: false }), canReadCloud: () => false };
	const client = api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) }, macPasskeys: mac });
	await assert.rejects(client.setUpPasskeyRecovery(), (e) => e.code === 'not_synced');
	assert.ok(!posted.some((f) => f.action === 'recovery_set'));
});

check('a synced passkey added to a PIN backup turns the PIN off; one on a single device leaves it on', async () => {
	const pin = '123456';
	const made = await dme2ee.newRecovery(pin, 100000);
	const asked = await dme2ee.recoveryAuth(pin, made.request.salt, made.request.iterations);
	const credential = 'cred-' + 'r'.repeat(20);
	let synced = true;
	const posted = [];
	const recovery = { available: true, set: true, pin: true, device: made.key.device, key: made.request.public_key, salt: made.request.salt,
		iterations: made.request.iterations, attempts_left: 10, passkeys: [], account_passkeys: [credential] };
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 'token1' })],
		[/v2\/app\/messages\.php/, async (url, init) => {
			if (!init.body) return json({ ok: true, api: 1, csrf: 'token1', recovery });
			const form = Object.fromEntries(new URLSearchParams(init.body));
			posted.push(form);
			if (form.action === 'register_key') return json({ ok: true, api: 1, device: await dme2ee.deviceId(form.public_key) });
			if (form.action === 'recovery_open') return json({ ok: true, api: 1, device: made.key.device, key: made.request.public_key, sealed: made.request.sealed });
			if (form.action === 'recovery_passkey_set') return json({ ok: true, api: 1, recovery: Object.assign({}, recovery, { passkeys: [{ credential, name: 'Phone' }] }) });
			if (form.action === 'recovery_pin_off') return json({ ok: true, api: 1, recovery: Object.assign({}, recovery, { pin: false, pin_off: true, passkeys: [{ credential, name: 'Phone' }] }) });
			return json({ ok: true, api: 1 });
		}]
	]);
	assert.ok(asked.auth);
	const store = new Map();
	const mac = { canAsk: () => true, ask: async () => ({ credential, prf: new Uint8Array(32).fill(5), synced }), canReadCloud: () => false };
	const client = api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) }, macPasskeys: mac });
	const added = await client.addBackupPasskey({ pin });
	assert.strictEqual(added.pinOff, true);
	assert.strictEqual(added.recovery.pin_off, true);
	assert.ok(posted.some((f) => f.action === 'recovery_pin_off'));
	posted.length = 0;
	synced = false;
	const kept = await client.addBackupPasskey({ pin });
	assert.strictEqual(kept.pinOff, false);
	assert.strictEqual(kept.synced, false);
	assert.ok(!posted.some((f) => f.action === 'recovery_pin_off'));
});

const GROUP = '99999999-9999-4999-8999-999999999999';
const GROUP_RAW = GROUP.replace(/-/g, '');
const ANA = 'a1'.repeat(16);
const BEN = 'b2'.repeat(16);

// A group of this player, Ana and Ben on a fake site, which leaves members and keys out while `tag` is right.
async function groupSite() {
	const ana = await dme2ee.newDeviceKey(true), ben = await dme2ee.newDeviceKey(true), context = await dme2ee.groupContext(GROUP);
	const state = { tag: 't1', members: [{ id: ME, username: 'me', me: true }, { id: ANA, username: 'Ana' }, { id: BEN, username: 'Ben' }],
		keys: { [ME]: [], [ANA]: [listedKey(ana)], [BEN]: [listedKey(ben)] }, messages: [], people: [], last: null, refuse: null };
	const asked = [], posted = [], store = new Map(), book = new Map();
	const shape = (tag) => Object.assign({ id: GROUP, name: 'Lunch', state: 'member', owner: ANA, count: state.members.length, max: 20, tag: state.tag, people: state.people },
		tag === state.tag ? null : { members: state.members, keys: state.keys });
	const as = { id: GROUP, username: 'Lunch', relation: 'group' };
	const site = fakeFetch([
		[/v2\/app\/account/, () => json({ ok: true, api: 1, account: { id: 42 }, csrf: 't' })],
		[/v2\/app\/messages\.php/, async (url, init) => {
			if (!init.body) {
				const q = Object.fromEntries(new URL(url).searchParams);
				asked.push(q);
				if (!q.with) return json({ ok: true, api: 1, me: ME, csrf: 't', conversations: [{ with: as, group: { id: GROUP, name: 'Lunch', state: 'member', count: 3, members: state.members.slice(1) }, last: state.last }] });
				return json({ ok: true, api: 1, me: ME, csrf: 't', with: as, group: shape(q.tag), messages: q.after ? [] : state.messages, can_message: true,
					keys: { mine: [], theirs: [] }, e2ee: { on: true, by: null }, photos: { max_bytes: 1, webp: true }, now: 1000, restore: null, plain_left: null });
			}
			const form = Object.fromEntries(new URLSearchParams(init.body));
			posted.push(form);
			if (form.action === 'register_key') return json({ ok: true, api: 1, device: await dme2ee.deviceId(form.public_key) });
			if (state.refuse) {
				const { reason, status, then } = state.refuse;
				state.refuse = null;
				if (then) then();
				return json({ ok: false, api: 1, reason, with: as, group: shape(null), can_message: reason === 'keys_changed' }, status);
			}
			if (form.action === 'send') return json({ ok: true, api: 1, message: { id: 50, from_me: true, sender: ME, cipher: form.cipher, nonce: form.nonce, sent: 1 } });
			return json({ ok: true, api: 1, with: as, group: shape(null), can_message: true, unread: 0 });
		}]
	]);
	const index = createSearchIndex(path.join(tmp, 'group-' + asked.length + Math.random()), undefined, { delay: 5 });
	const start = () => api.createApi({ fetch: site.fetch, dmKeys: { load: (a) => store.get(a) || null, save: (a, v) => store.set(a, v) }, searchIndex: index,
		deviceBook: { get: (a, p) => book.get(a + p) || null, set: (a, p, v) => book.set(a + p, v) } });
	const client = start();
	await client.prepareMessages();
	const mine = store.get('42');
	state.keys[ME] = [{ device: mine.device, key: mine.publicKey }];
	const from = async (key, sender, id, text, more) => Object.assign({ id, from_me: false, sender, nonce: 'nonce-group' + id, sent: id, text: 'locked',
		cipher: await dme2ee.seal(text, [{ device: mine.device, key: mine.publicKey }], { from: key, sender, recipient: context, nonce: 'nonce-group' + id }) }, more);
	return { state, asked, posted, client, start, ana, ben, context, from, index, mine };
}

check('a group\'s messages open as their own sender\'s, and say whose devices sealed them', async () => {
	const g = await groupSite();
	g.state.messages = [await g.from(g.ana, ANA, 1, 'from Ana'), await g.from(g.ben, BEN, 2, 'from Ben'), await g.from(g.ben, ANA, 3, 'Ben as Ana'),
		Object.assign(await g.from(g.ana, ANA, 4, 'as Ben'), { sender: BEN })];
	let kept = null;
	const body = await g.client.thread(GROUP, { keep: (b) => { kept = b; } });
	assert.deepStrictEqual(body.messages.map((m) => [m.text, !!m.sealed]), [['from Ana', false], ['from Ben', false], ['Ben as Ana', false], ["\u{1F512} Can't be read on this computer", true]]);
	assert.deepStrictEqual(body.messages.slice(0, 3).map((m) => body.known_devices.of[m.sender].includes(m.sealer)), [true, true, false], 'the third is not from one of hers');
	assert.deepStrictEqual([body.group.keys, body.group.members.length, body.photos.opens, body.new_devices], [undefined, 3, true, undefined], 'keys stay in the main process');
	assert.deepStrictEqual([kept.group.keys, kept.group.members.length, typeof kept.messages[0].cipher], [undefined, 3, 'string']);
	const found = g.index.search('42', 'from').results;
	assert.deepStrictEqual(found.map((r) => [r.id, r.sender_name, r.who.relation]), [[2, 'Ben', 'group'], [1, 'Ana', 'group']]);

	const offline = g.start();
	offline.knowAccount('42', ME);
	const cached = await offline.revealCached(GROUP, kept);
	assert.deepStrictEqual(cached.messages.slice(0, 2).map((m) => m.text), ['from Ana', 'from Ben'], 'kept ones open with nothing asked');
});

check('what a group\'s answers leave out is filled in, and a new device of someone in it is said by name', async () => {
	const g = await groupSite();
	await g.client.thread(GROUP);
	assert.strictEqual(g.asked[g.asked.length - 1].tag, undefined);
	let kept = null;
	const again = await g.client.thread(GROUP, { after: 5, keep: (b) => { kept = b; } });
	assert.strictEqual(g.asked[g.asked.length - 1].tag, 't1');
	assert.deepStrictEqual([again.group.members.length, kept.group.members.length], [3, 3]);
	const second = await dme2ee.newDeviceKey(true), zoe = await dme2ee.newDeviceKey(true), zoeId = 'c3'.repeat(16);
	g.state.keys = Object.assign({}, g.state.keys, { [BEN]: [listedKey(g.ben), listedKey(second)], [zoeId]: [listedKey(zoe)] });
	g.state.members = g.state.members.concat([{ id: zoeId, username: 'Zoe' }]);
	g.state.tag = 't2';
	const changed = await g.client.thread(GROUP, { after: 5 });
	assert.deepStrictEqual(changed.new_devices, { names: ['Ben'], theirs: 1, mine: 0, mineRecovery: false }, 'not Zoe, who was just added');
	assert.strictEqual((await g.client.thread(GROUP, { after: 5 })).new_devices, undefined);
	await g.client.sendMessage(GROUP, 'hi all', 'nonce-group98');
	const sent = JSON.parse(g.posted.at(-1).cipher);
	for (const key of [g.ana, g.ben, second, zoe]) assert.ok(sent.k[key.device], 'everyone it was last said to have, though the last answers left them out');
});

check('a message to a group is sealed for everyone in it, and again once someone\'s devices changed', async () => {
	const g = await groupSite();
	const late = await dme2ee.newDeviceKey(true);
	g.state.refuse = { reason: 'keys_changed', status: 409, then: () => { g.state.tag = 't2'; g.state.keys = Object.assign({}, g.state.keys, { [BEN]: [listedKey(g.ben), listedKey(late)] }); } };
	const reply = await g.client.sendMessage(GROUP, 'lunch?', 'nonce-group99');
	assert.strictEqual(reply.message.text, 'lunch?');
	const sends = g.posted.filter((p) => p.action === 'send');
	assert.deepStrictEqual([sends.length, sends[0].to, sends[0].groups, sends[0].text], [2, GROUP_RAW, '1', undefined]);
	const ctx = { sender: ME, recipient: g.context, nonce: 'nonce-group99' };
	for (const key of [g.ana, g.ben, late]) assert.strictEqual(await dme2ee.open(sends[1].cipher, key, ctx), 'lunch?');
	await assert.rejects(dme2ee.open(sends[1].cipher, g.ana, Object.assign({}, ctx, { recipient: ANA })), 'never as a message between two players');

	g.state.refuse = { reason: 'removed', status: 403 };
	await assert.rejects(g.client.sendMessage(GROUP, 'still here?'), (e) => e.code === 'removed' && e.status === 403 && /removed from this group/.test(e.message));
	g.state.refuse = { reason: 'no_keys', status: 403 };
	await assert.rejects(g.client.sendMessage(GROUP, 'anyone?'), (e) => e.code === 'no_keys' && /^Nobody else in this group/.test(e.message));
});

check('the inbox opens a group\'s last message, but not one from a device never seen or from someone blocked', async () => {
	const g = await groupSite();
	await g.client.thread(GROUP);
	const preview = async (last) => { g.state.last = last; return (await g.client.conversations()).conversations[0].last.preview; };
	assert.strictEqual(await preview(await g.from(g.ana, ANA, 5, 'see you')), 'see you');
	assert.match(await preview(await g.from(g.ben, ANA, 6, 'not Ana')), /Encrypted message$/);
	assert.strictEqual(await preview(await g.from(g.ben, BEN, 7, 'hey', { blocked: true })), 'Message from someone you blocked');
});

check('making and changing a group posts what the site takes, and its keys never reach the screens', async () => {
	const g = await groupSite();
	const made = await g.client.createGroup([ANA.toUpperCase(), BEN], '  Lunch\n', 'nonce-create1');
	assert.deepStrictEqual([made.with.id, made.group.keys, made.group.members.length], [GROUP, undefined, 3]);
	await g.client.addToGroup(GROUP, [BEN]);
	await g.client.removeFromGroup(GROUP, BEN);
	await g.client.renameGroup(GROUP, '');
	await g.client.leaveGroup(GROUP);
	const base = { groups: '1', csrf: 't' };
	assert.deepStrictEqual(g.posted.filter((p) => p.action.startsWith('group_')), [
		Object.assign({ action: 'group_create', members: ANA + ',' + BEN, name: 'Lunch', nonce: 'nonce-create1' }, base),
		Object.assign({ action: 'group_add', with: GROUP_RAW, members: BEN }, base),
		Object.assign({ action: 'group_remove', with: GROUP_RAW, member: BEN }, base),
		Object.assign({ action: 'group_rename', with: GROUP_RAW, name: '' }, base),
		Object.assign({ action: 'group_leave', with: GROUP_RAW }, base)
	]);
	await assert.rejects(g.client.addToGroup(GROUP, ['../x']), (e) => e.code === 'invalid');
});

check('a kept group remembers who its messages are from once they are gone from it', () => {
	const ana = { id: ANA, username: 'Ana' }, ben = { id: BEN, username: 'Ben' };
	const first = dmcache.mergeThread(null, { messages: [{ id: 1, sender: BEN }], group: { id: GROUP, members: [ana, ben], people: [] } }).thread;
	const next = dmcache.mergeThread(first, { messages: [], group: { id: GROUP, members: [ana], people: [] } }, { after: 1 }).thread;
	assert.deepStrictEqual([next.group.members, next.group.people], [[ana], [ben]]);
	assert.deepStrictEqual(dmcache.newestPage(next).group, next.group);
	assert.strictEqual('group' in dmcache.newestPage(dmcache.mergeThread(null, { messages: [{ id: 1 }] }).thread), false);
});

Promise.all(pending).then(() => {
	fs.rmSync(tmp, { recursive: true, force: true });
	if (failures.length) {
		console.error('\n' + failures.length + ' api test(s) failed');
		process.exit(1);
	}
});
