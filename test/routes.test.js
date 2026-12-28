'use strict';

const assert = require('assert');
const { deepLinkRoute, linkOf, siteRoute, isGameExitUrl, gameOfUrl, gameQuery } = require('../lib/routes');
const { pictureUrl } = require('../lib/imagecache');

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

const ID = 'ab12cd34-0000-1111-2222-333344445555';

check('deep links open the app\'s screens', () => {
	assert.deepStrictEqual(deepLinkRoute('empanadas-io://home'), { screen: 'home' });
	assert.deepStrictEqual(deepLinkRoute('empanadas-io://leaderboard'), { screen: 'leaderboard' });
	assert.deepStrictEqual(deepLinkRoute('empanadas-io://play/spin'), { play: 'spin' });
	assert.deepStrictEqual(deepLinkRoute('empanadas-io://play/Tower'), { play: 'tower' });
	assert.deepStrictEqual(deepLinkRoute('empanadas-io://play/goop'), { play: 'goop' });
	assert.deepStrictEqual(siteRoute('https://empanadas.io/goop'), { play: 'goop' });
	assert.deepStrictEqual(deepLinkRoute('empanadas-io://profile'), { screen: 'profile' });
	assert.deepStrictEqual(deepLinkRoute('empanadas-io://profile/' + ID.toUpperCase()), { screen: 'profile', id: ID });
	assert.deepStrictEqual(deepLinkRoute('empanadas-io://feedback?reason=5'), { screen: 'feedback', reason: 5 });
	assert.deepStrictEqual(deepLinkRoute('empanadas-io://feedback'), { screen: 'feedback', reason: null });
	assert.deepStrictEqual(deepLinkRoute('empanadas-io://updates/abc123'), { screen: 'updates', id: 'abc123' });
	assert.deepStrictEqual(deepLinkRoute('empanadas-io://appsettings'), { screen: 'appsettings' });
	assert.deepStrictEqual(deepLinkRoute('empanadas-io://messages'), { screen: 'messages' });
	assert.deepStrictEqual(deepLinkRoute('empanadas-io://messages/' + ID.toUpperCase()), { screen: 'messages', id: ID });
	assert.deepStrictEqual(deepLinkRoute('empanadas-io://messages/' + ID.replace(/-/g, '')), { screen: 'messages', id: ID.replace(/-/g, '') });
	assert.strictEqual(deepLinkRoute('empanadas-io://messages/nobody'), null);
	assert.strictEqual(deepLinkRoute('empanadas-io://messages/' + ID + '/more'), null);
});

check('a route survives as a link, for a notification that restarts the app', () => {
	for (const route of [{ screen: 'friends' }, { screen: 'messages' }, { screen: 'messages', id: ID }, { screen: 'updates', id: 'abc123' }, { screen: 'feedback', reason: 5 },
		{ play: 'spin' }, { play: 'tower', query: 'vs=abcdefgh12345678' }]) {
		assert.deepStrictEqual(deepLinkRoute(linkOf(route)), route);
	}
});

check('anything else is not a route', () => {
	for (const link of ['empanadas-io://play/doom', 'empanadas-io://profile/../../x', 'empanadas-io://settings/extra',
		'empanadas-io://nowhere', 'https://empanadas.io/spin', 'empanadas-io://feedback?reason=-1&x=1', 'not a url']) {
		const route = deepLinkRoute(link);
		assert.ok(route === null || (route.screen === 'feedback' && route.reason === null), link + ' gave ' + JSON.stringify(route));
	}
});

check('a game\'s own close button closes it', () => {
	for (const url of ['https://empanadas.io/', 'https://empanadas.io/#games', 'https://empanadas.io/index.html',
		'https://empanadas.io/v2/dashboard', 'https://empanadas.io/v2/dashboard.php?x=1']) {
		assert.ok(isGameExitUrl(url), url);
	}
	assert.ok(!isGameExitUrl('https://empanadas.io/spin'));
	assert.ok(!isGameExitUrl('https://evil.com/v2/dashboard'));
	assert.strictEqual(gameOfUrl('https://empanadas.io/spin.html?au=1'), 'spin');
	assert.strictEqual(gameOfUrl('https://empanadas.io.evil.com/spin'), null);
});

check('links to the site open the app\'s own screen where it has one', () => {
	assert.deepStrictEqual(siteRoute('https://empanadas.io/v2/profile/' + ID), { screen: 'profile', id: ID });
	assert.deepStrictEqual(siteRoute('https://empanadas.io/v2/messages'), { screen: 'messages' });
	assert.deepStrictEqual(siteRoute('https://empanadas.io/v2/messages.php?with=' + ID.toUpperCase()), { screen: 'messages', id: ID });
	assert.deepStrictEqual(siteRoute('https://empanadas.io/v2/messages?with=<script>'), { screen: 'messages' });
	assert.strictEqual(siteRoute('https://evil.example/v2/messages'), null);
	assert.deepStrictEqual(siteRoute('https://empanadas.io/v2/profile?search=1'), { screen: 'friends' });
	assert.deepStrictEqual(siteRoute('https://empanadas.io/v2/feedback?reason=5'), { screen: 'feedback', reason: 5 });
	assert.deepStrictEqual(siteRoute('https://empanadas.io/leaderboard.html'), { screen: 'leaderboard' });
	assert.deepStrictEqual(siteRoute('https://empanadas.io/updates?post=nw2026'), { screen: 'updates', id: 'nw2026' });
	assert.deepStrictEqual(siteRoute('https://empanadas.io/flappy'), { play: 'flappy' });
	assert.strictEqual(siteRoute('https://empanadas.io/v2/account_2fa'), null);
	assert.strictEqual(siteRoute('https://example.com/v2/profile'), null);
});

check('Tower Versus links open Tower to the match, a challenge or the friends sheet', () => {
	const HEX = ID.replace(/-/g, '');
	assert.deepStrictEqual(deepLinkRoute('empanadas-io://play/tower?vs=AbCdEfGh12345678'), { play: 'tower', query: 'vs=AbCdEfGh12345678' });
	assert.deepStrictEqual(siteRoute('https://empanadas.io/tower?vs=AbCdEfGh12345678'), { play: 'tower', query: 'vs=AbCdEfGh12345678' });
	assert.deepStrictEqual(siteRoute('https://empanadas.io/tower.html?challenge=' + ID.toUpperCase()), { play: 'tower', query: 'challenge=' + HEX });
	assert.deepStrictEqual(siteRoute('https://empanadas.io/tower?versus=1'), { play: 'tower', query: 'versus=1' });
	assert.deepStrictEqual(deepLinkRoute('empanadas-io://play/tower?vs=short'), { play: 'tower' });
	assert.deepStrictEqual(deepLinkRoute('empanadas-io://play/spin?vs=AbCdEfGh12345678'), { play: 'spin' });
	assert.deepStrictEqual(siteRoute('https://empanadas.io/tower?challenge=<script>'), { play: 'tower' });
	assert.strictEqual(gameQuery('tower', '?vs=AbCdEfGh12345678&x=1'), 'vs=AbCdEfGh12345678');
	assert.strictEqual(gameQuery('tower', 'vs=AbCdEfGh1234567%26a'), '');
	for (const bad of [undefined, null, '', 42, {}, 'au=1']) assert.strictEqual(gameQuery('tower', bad), '', String(bad));
});

check('the picture cache only fetches the site\'s pictures, over https', () => {
	assert.strictEqual(pictureUrl('/pfp/lg/a.png'), 'https://empanadas.io/pfp/lg/a.png');
	assert.strictEqual(pictureUrl('https://cdn.empanadas.io/x.png#y'), 'https://cdn.empanadas.io/x.png');
	for (const bad of ['http://empanadas.io/a.png', 'https://evil.com/a.png', 'https://empanadas.io.evil.com/a.png',
		'file:///etc/passwd', 'https://user:pw@empanadas.io/a.png', 'https://empanadas.io:8080/a.png', '', null, 42]) {
		assert.strictEqual(pictureUrl(bad), null, String(bad));
	}
});

if (failures.length) {
	console.error('\n' + failures.length + ' routes test(s) failed');
	process.exit(1);
}
