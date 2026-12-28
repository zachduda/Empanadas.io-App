'use strict';

const assert = require('assert');
const { createNotices, wanted, SWITCHES, DEFAULTS } = require('../lib/notices');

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

const ME = 'aaaaaaaa-0000-4000-8000-000000000000';
const ANA = 'AB12CD34-0000-4111-8222-333344445555';
const BEN = 'cd34cd34-0000-4111-8222-333344445555';
const key = (id) => id.toLowerCase().replace(/-/g, '');

function setUp({ at = new Date(2026, 5, 1, 12), off = [], store = memory() } = {}) {
	const clock = { at };
	const muted = new Set(off);
	const notices = createNotices({ store, wants: (kind) => !muted.has(kind), now: () => clock.at });
	notices.begin(ME);
	return { notices, clock, muted, store };
}

const friend = (id, username, relation) => ({ id, username, relation, pfp: '/pfp/' + username + '.png' });
const friends = (list, extra = {}) => Object.assign({ list, total: list.filter((f) => f.relation === 'friends').length, pending: list.filter((f) => f.relation === 'incoming').length }, extra);

check('the first list is only learned', () => {
	const { notices } = setUp();
	assert.deepStrictEqual(notices.friends(friends([friend(ANA, 'Ana', 'incoming'), friend(BEN, 'Ben', 'friends')])), { show: [], over: [] });
});

check('a friend request names who, and is told once', () => {
	const { notices } = setUp();
	notices.friends(friends([]));
	const { show } = notices.friends(friends([friend(ANA, 'Ana', 'incoming')]));
	assert.strictEqual(show.length, 1);
	assert.strictEqual(show[0].title, 'Friend Request');
	assert.strictEqual(show[0].body, 'Ana wants to be your friend.');
	assert.deepStrictEqual(show[0].route, { screen: 'profile', id: ANA.toLowerCase() });
	assert.strictEqual(show[0].about.friend.id, ANA);
	assert.strictEqual(notices.friends(friends([friend(ANA, 'Ana', 'incoming')])).show.length, 0);
});

check('the dashboard\'s counts say when to ask for the list again', () => {
	const { notices } = setUp();
	assert.deepStrictEqual([[1, 4], [1, 4], [2, 4], [2, 5], [2, 5]].map(([pending, total]) => notices.friendsMoved({ pending, total })), [true, false, true, true, false]);
});

check('a request answered or withdrawn anywhere comes off', () => {
	const { notices } = setUp();
	notices.friends(friends([]));
	notices.friends(friends([friend(ANA, 'Ana', 'incoming')]));
	const after = notices.friends(friends([friend(ANA, 'Ana', 'friends')]));
	assert.ok(after.over.includes('friend-' + key(ANA)));
	assert.strictEqual(after.show.length, 0, 'accepting one was told back');
});

check('a request sent and accepted says so', () => {
	const { notices } = setUp();
	notices.friends(friends([friend(BEN, 'Ben', 'outgoing')]));
	const { show } = notices.friends(friends([friend(BEN, 'Ben', 'friends')]));
	assert.strictEqual(show[0].title, 'Friend Request Accepted');
	assert.strictEqual(show[0].body, 'Ben accepted your friend request.');
});

check('sent from this computer and accepted before the next list', () => {
	const { notices } = setUp();
	notices.friends(friends([]));
	notices.friendSettled(BEN, 'outgoing');
	assert.strictEqual(notices.friends(friends([friend(BEN, 'Ben', 'friends')])).show[0].title, 'Friend Request Accepted');
});

check('accepted on this computer is not told', () => {
	const { notices } = setUp();
	notices.friends(friends([]));
	notices.friendSettled(BEN, 'friends');
	assert.strictEqual(notices.friends(friends([friend(BEN, 'Ben', 'friends')])).show.length, 0);
});

check('a friend only listed now, in a list cut short, is not new', () => {
	const { notices } = setUp();
	notices.friends(friends([friend(ANA, 'Ana', 'friends')], { total: 300 }));
	assert.strictEqual(notices.friends(friends([friend(BEN, 'Ben', 'friends')], { total: 299 })).show.length, 0);
});

check('many requests at once are one notification', () => {
	const { notices } = setUp();
	notices.friends(friends([]));
	const many = [1, 2, 3, 4, 5].map((n) => friend(ANA.replace('5555', '555' + n), 'P' + n, 'incoming'));
	const { show } = notices.friends(friends(many));
	assert.strictEqual(show.length, 1);
	assert.strictEqual(show[0].title, '5 New Friend Requests');
});

check('friends turned off: learned, not told', () => {
	const { notices, muted } = setUp({ off: ['friends'] });
	notices.friends(friends([]));
	assert.strictEqual(notices.friends(friends([friend(ANA, 'Ana', 'incoming')])).show.length, 0);
	muted.clear();
	assert.strictEqual(notices.friends(friends([friend(ANA, 'Ana', 'incoming')])).show.length, 0);
});

const board = (yours, ana, ben, game = 'flappy') => ({ scope: 'friends', you: ME,
	[game]: [{ id: ME.toUpperCase(), username: 'Me', score: yours }, { id: ANA, username: 'Ana', score: ana }, { id: BEN, username: 'Ben', score: ben }] });

check('a friend passing a best is told, the highest one, once a day', () => {
	const { notices, clock } = setUp();
	assert.strictEqual(notices.scores(board(50, 60, 10)).show.length, 0, 'ahead already');
	const { show } = notices.scores(board(50, 70, 1251));
	assert.strictEqual(show.length, 1);
	assert.strictEqual(show[0].title, 'Ben beat your Flappy best');
	assert.strictEqual(show[0].body, '1,251 to your 50. Time to take it back?');
	assert.deepStrictEqual(show[0].route, { play: 'flappy' });
	notices.scores(board(2000, 70, 1251));
	assert.strictEqual(notices.scores(board(2000, 70, 2001)).show.length, 0, 'twice in a day');
	clock.at = new Date(2026, 5, 2, 12);
	assert.strictEqual(notices.scores(board(3000, 70, 2001)).show.length, 0);
	assert.strictEqual(notices.scores(board(3000, 70, 3001)).show.length, 1);
});

check('level is not beaten, no best is not beaten, and a new friend is not news', () => {
	const { notices } = setUp();
	notices.scores(board(50, 10, 10));
	assert.strictEqual(notices.scores(board(50, 50, 10)).show.length, 0);
	assert.strictEqual(notices.scores(board(0, 80, 10)).show.length, 0);
	const fresh = setUp().notices;
	fresh.scores({ scope: 'friends', you: ME, tower: [{ id: ME, score: 5 }] });
	assert.strictEqual(fresh.scores(board(5, 9, 1, 'tower')).show.length, 0);
});

check('everyone\'s board is not friends\'', () => {
	const { notices } = setUp();
	notices.scores(board(50, 10, 10));
	assert.strictEqual(notices.scores(Object.assign(board(50, 90, 10), { scope: 'everyone' })).show.length, 0);
});

check('scores turned on again start from now', () => {
	const { notices, muted } = setUp();
	notices.scores(board(50, 10, 10));
	muted.add('scores');
	notices.restart('scores');
	muted.clear();
	assert.strictEqual(notices.scores(board(50, 99, 10)).show.length, 0);
	assert.strictEqual(notices.scores(board(50, 99, 98)).show.length, 1);
});

const daily = (extra) => Object.assign({ claimed: false, streak: 3, reward: 18, resets_in: 4 * 3600 + 60 }, extra);

check('the daily reminder comes in the evening, once, and goes when claimed', () => {
	const { notices, clock } = setUp({ at: new Date(2026, 5, 1, 19, 59) });
	assert.strictEqual(notices.daily(daily()).show.length, 0);
	clock.at = new Date(2026, 5, 1, 20, 1);
	const { show } = notices.daily(daily());
	assert.strictEqual(show.length, 1);
	assert.match(show[0].title + show[0].body, /3.*18 peppers/);
	assert.match(show[0].body, /4 hours/);
	assert.strictEqual(notices.daily(daily()).show.length, 0);
	assert.deepStrictEqual(notices.daily(daily({ claimed: true })).over, ['daily']);
});

check('every wording has its numbers', () => {
	for (const streak of [0, 1, 12]) {
		for (let day = 1; day <= 3; day++) {
			const { notices } = setUp({ at: new Date(2026, 5, day, 21) });
			const [n] = notices.daily(daily({ streak, resets_in: 1200 })).show;
			assert.doesNotMatch(n.title + n.body, /undefined|NaN|1 days/);
			assert.match(n.body.toLowerCase(), /under an hour/);
		}
	}
});

check('three reminders ignored in a row stop them, until a claim or the switch', () => {
	const { notices, clock } = setUp();
	const on = (day) => { clock.at = new Date(2026, 5, day, 20, 30); return notices.daily(daily()).show.length; };
	assert.deepStrictEqual([1, 2, 3, 4, 5].map(on), [1, 1, 1, 0, 0]);
	notices.daily(daily({ claimed: true }));
	assert.strictEqual(on(6), 1);
	assert.deepStrictEqual([7, 8, 9].map(on), [1, 1, 0]);
	notices.restart('reminders');
	assert.strictEqual(on(10), 1);
});

check('an announcement is told once, and one taken down brings no old one back', () => {
	const { notices } = setUp();
	const post = (id, date) => ({ found: true, id, title: 'Post ' + id, date });
	assert.strictEqual(notices.post(post('a', '2026-01-01 10:00:00')).show.length, 0);
	const { show } = notices.post(post('b', '2026-02-01 10:00:00'));
	assert.strictEqual(show[0].body, 'Post b');
	assert.deepStrictEqual(show[0].route, { screen: 'updates', id: 'b' });
	assert.strictEqual(notices.post(post('b', '2026-02-01 10:00:00')).show.length, 0);
	assert.strictEqual(notices.post(post('a', '2026-01-01 10:00:00')).show.length, 0);
	assert.strictEqual(notices.post({ found: false }).show.length, 0);
});

check('a device asking is told, and comes off once answered', () => {
	const { notices } = setUp({ off: ['messages'] });
	const mac = { device: 'aa', label: 'Chrome on Mac' };
	const phone = { device: 'bb', label: '' };
	const first = notices.devices({ pairing_waiting: 1 }, [mac]).show;
	assert.strictEqual(first.length, 1);
	assert.strictEqual(first[0].body, 'Chrome on Mac is asking to read your encrypted messages. Click to approve it.');
	assert.strictEqual(notices.devices({ pairing_waiting: 1 }, [mac]).show.length, 0);
	assert.strictEqual(notices.devices({ pairing_waiting: 1 }).show.length, 0, 'told again because the site did not say');
	const next = notices.devices({ pairing_waiting: 1 }, [phone]);
	assert.ok(next.show[0].body.startsWith('A new device is asking'));
	assert.deepStrictEqual(next.over, ['pair-aa']);
	assert.deepStrictEqual(notices.devices({ pairing_waiting: 0 }).over, ['pair-bb']);
	assert.strictEqual(notices.devices({ pairing_waiting: 1 }).show.length, 1, 'not told when the site can\'t say which');
	assert.deepStrictEqual(notices.devices({ pairing_waiting: 0 }).over, ['pair-unnamed']);
	const inbox = { pairing_waiting: 0, restore_asks: [key(ANA)], conversations: [{ with: { id: ANA, username: 'Ana' } }] };
	const { show } = notices.devices(inbox);
	assert.strictEqual(show[0].title, 'Ana Asked for Your Copy');
	assert.strictEqual(notices.devices(inbox).show.length, 0);
	assert.ok(notices.devices({ pairing_waiting: 0, restore_asks: [] }).over.includes('restore-' + key(ANA)));
});

check('another account starts over', () => {
	const { notices, store } = setUp();
	notices.friends(friends([]));
	assert.strictEqual(notices.begin(ME.toUpperCase()), false);
	assert.strictEqual(notices.begin(BEN), true);
	assert.strictEqual(store.get().friends, undefined);
	assert.strictEqual(notices.friends(friends([friend(ANA, 'Ana', 'incoming')])).show.length, 0);
});

check('the switches: each kind under the main one, on by default and for older settings', () => {
	assert.ok(Object.keys(SWITCHES).every((kind) => wanted({ notifications: true }, kind) && wanted(DEFAULTS, kind)));
	assert.ok(!wanted({ notifications: false, notifyFriends: true }, 'friends'));
	assert.ok(!wanted({ notifications: true, notifyFriends: false }, 'friends'));
	assert.ok(wanted({ notifications: true, notifyMessages: false }, 'devices'));
	assert.ok(!wanted({ notifications: false }, 'devices'));
});

if (failures.length) {
	console.error('\n' + failures.length + ' notice check(s) failed');
	process.exit(1);
}
