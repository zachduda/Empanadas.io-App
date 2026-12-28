'use strict';

// What to notify the player of, as the iPhone app is told by push: friend requests and answers, friends beating a best, the daily reward, announcements, and devices asking for messages.
// Worked out from the answers main.js already gets, against what was known before. Messages and Tower Versus come from elsewhere.
// Each check returns { show, over }: notices to show, and the keys of those that no longer stand.

// The switch for each kind (prefs.json). A device asking for messages has none: only the main one.
const SWITCHES = {
	messages: 'notifyMessages',
	friends: 'notifyFriends',
	challenges: 'notifyChallenges',
	scores: 'notifyScores',
	reminders: 'notifyReminders',
	posts: 'notifyPosts'
};
const DEFAULTS = Object.fromEntries(Object.values(SWITCHES).map((name) => [name, true]));

const GAMES = { flappy: 'Flappy', tower: 'Tower', goop: "Goop's Galaxy" };

const REMIND_FROM = 20;
const REMIND_IGNORED_MAX = 3;
const REQUESTS_EACH = 3;
const IDS_KEPT = 1000;
const UNNAMED = 'unnamed';

const same = (id) => String(id || '').toLowerCase().replace(/-/g, '');
const num = (n) => Math.round(Number(n) || 0).toLocaleString('en-US');
const dayOf = (d) => d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0');
const listOf = (value) => (Array.isArray(value) ? value : []);

function wanted(prefs, kind) {
	if (!prefs || prefs.notifications === false) return false;
	return !SWITCHES[kind] || prefs[SWITCHES[kind]] !== false;
}

function timeLeft(seconds) {
	const hours = Math.floor(seconds / 3600);
	if (hours < 1) return 'under an hour';
	return hours + (hours === 1 ? ' hour' : ' hours');
}

function reminder(daily, seconds, pick) {
	const streak = Math.max(0, Number(daily.streak) || 0);
	const reward = num(daily.reward);
	const left = timeLeft(seconds);
	const say = streak ? [
		['🔥 Your ' + streak + '-day streak is on the line', reward + ' peppers are waiting. Skip today and your streak slips back. Resets in ' + left + '.'],
		["Don't blow your " + streak + '-day streak now', "You've come this far for " + reward + ' peppers. Claim them before the reset in ' + left + '.'],
		['🔥 ' + streak + (streak === 1 ? ' day' : ' days') + '. Gone just like that?', 'Your streak is begging you. ' + reward + ' peppers, one click, ' + left + ' left.']
	] : [
		['🌶️ Your peppers are getting cold', reward + ' free peppers are just sitting there. Too busy? Resets in ' + left + '.'],
		['Forgot something? 🌶️', 'These ' + reward + " peppers won't claim themselves. " + left.charAt(0).toUpperCase() + left.slice(1) + ' left.'],
		['Free peppers, still unclaimed', reward + ' peppers, one click. Start a streak before the reset in ' + left + '.']
	];
	const [title, body] = say[pick % say.length];
	return { title, body };
}

function createNotices({ store, wants = () => true, now = () => new Date() }) {
	const nothing = () => ({ show: [], over: [] });

	function requestOf(p) {
		const name = p.username || 'Someone';
		return {
			kind: 'friends', key: 'friend-' + same(p.id), group: 'friends', title: 'Friend Request', body: name + ' wants to be your friend.',
			picture: p.pfp || null, route: { screen: 'profile', id: String(p.id).toLowerCase() }, about: { friend: { id: p.id, name } }
		};
	}

	return {
		// The player signed in, by their id. True when it isn't who the last answers were about: what was known is dropped.
		begin(account) {
			const id = same(account);
			if (!id || store.get().account === id) return false;
			store.reset();
			store.set({ account: id });
			return true;
		},

		// Whether the dashboard's counts of friends changed since it last gave them.
		friendsMoved(friends) {
			const before = store.get().friendCounts;
			const counts = [Number(friends && friends.pending) || 0, Number(friends && friends.total) || 0];
			if (before && before.join() === counts.join()) return false;
			store.set({ friendCounts: counts });
			return true;
		},

		// friends: the player's own profile's { list, total, pending }.
		friends(friends) {
			if (!friends || !Array.isArray(friends.list)) return nothing();
			const state = store.get();
			const rows = friends.list.filter((f) => f && f.id);
			const ids = (relation) => rows.filter((f) => f.relation === relation).map((f) => same(f.id));
			const total = Number(friends.total) || 0;
			const next = {
				requests: ids('incoming'),
				asked: ids('outgoing').slice(0, IDS_KEPT),
				friends: ids('friends').slice(0, IDS_KEPT)
			};
			const known = { requests: new Set(state.requests), asked: new Set(state.asked), friends: new Set(state.friends) };
			store.set(next);
			if (!state.friends) return nothing();

			const waiting = new Set(next.requests);
			const over = [...known.requests].filter((id) => !waiting.has(id)).map((id) => 'friend-' + id);
			if (!waiting.size) over.push('friend-requests');
			if (!wants('friends')) return { show: [], over };

			const show = [];
			const asking = rows.filter((f) => f.relation === 'incoming' && !known.requests.has(same(f.id)));
			if (asking.length > REQUESTS_EACH) {
				show.push({ kind: 'friends', key: 'friend-requests', group: 'friends', title: asking.length + ' New Friend Requests',
					body: 'See who wants to be your friend.', route: { screen: 'friends' } });
			} else {
				show.push(...asking.map(requestOf));
			}
			// A friend past the end of a full list isn't new, only listed now.
			const whole = next.friends.length >= total;
			for (const f of rows) {
				const id = same(f.id);
				if (f.relation !== 'friends' || known.friends.has(id) || known.requests.has(id)) continue;
				const accepted = known.asked.has(id);
				if (!accepted && !whole) continue;
				const name = f.username || 'Someone';
				show.push({ kind: 'friends', key: 'friends-' + id, group: 'friends', picture: f.pfp || null, route: { screen: 'profile', id: String(f.id).toLowerCase() },
					title: accepted ? 'Friend Request Accepted' : 'New Friend', body: accepted ? name + ' accepted your friend request.' : 'You and ' + name + ' are now friends.' });
			}
			return { show: show.slice(0, REQUESTS_EACH + 1), over };
		},

		// Asked, answered or removed from this computer, which the player knows of.
		friendSettled(id, relation) {
			const state = store.get();
			if (!state.friends) return;
			const one = same(id);
			const lists = { requests: 'incoming', asked: 'outgoing', friends: 'friends' };
			store.set(Object.fromEntries(Object.entries(lists).map(([name, is]) => {
				const rest = listOf(state[name]).filter((x) => x !== one);
				return [name, is === relation ? [one, ...rest].slice(0, IDS_KEPT) : rest];
			})));
		},

		// board: the leaderboards among friends. The best one a game, once a day.
		scores(board) {
			if (!board || board.scope !== 'friends' || !board.you) return nothing();
			const state = store.get();
			const you = same(board.you);
			const today = dayOf(now());
			const bests = {};
			const told = Object.assign({}, state.told);
			const show = [];
			for (const [game, title] of Object.entries(GAMES)) {
				const rows = listOf(board[game]).filter((r) => r && r.id && Number.isFinite(r.score));
				if (!rows.length) {
					if (state.bests && state.bests[game]) bests[game] = state.bests[game];
					continue;
				}
				const mine = rows.find((r) => same(r.id) === you);
				const yours = mine ? mine.score : Number(board.scores && board.scores[game]) || 0;
				const before = (state.bests && state.bests[game]) || {};
				bests[game] = Object.fromEntries(rows.filter((r) => r !== mine).slice(0, IDS_KEPT).map((r) => [same(r.id), r.score]));
				if (yours <= 0 || told[game] === today || !wants('scores')) continue;
				const passed = rows.filter((r) => r !== mine && r.score > yours && Object.hasOwn(before, same(r.id)) && before[same(r.id)] <= yours)
					.sort((a, b) => b.score - a.score)[0];
				if (!passed) continue;
				told[game] = today;
				const name = passed.username || 'A friend';
				show.push({ kind: 'scores', key: 'score-' + game, group: 'scores', title: name + ' beat your ' + title + ' best',
					body: num(passed.score) + ' to your ' + num(yours) + '. Time to take it back?', picture: passed.pfp || null, route: { play: game }, inApp: { screen: 'leaderboard' } });
			}
			store.set({ bests, told });
			return { show, over: [] };
		},

		// In the evening while today's peppers are unclaimed, once a day, until three in a row went unanswered.
		daily(daily) {
			if (!daily) return nothing();
			const state = store.get();
			if (daily.claimed) {
				if (state.ignored) store.set({ ignored: 0 });
				return { show: [], over: ['daily'] };
			}
			const at = now();
			const today = dayOf(at);
			const seconds = Number(daily.resets_in) || 0;
			if (at.getHours() < REMIND_FROM || seconds <= 0 || state.reminded === today || (state.ignored || 0) >= REMIND_IGNORED_MAX || !wants('reminders')) return nothing();
			store.set({ reminded: today, ignored: (state.ignored || 0) + 1 });
			const pick = Math.floor(Date.UTC(at.getFullYear(), at.getMonth(), at.getDate()) / 86400000);
			return { show: [Object.assign({ kind: 'reminders', key: 'daily', group: 'daily', route: { screen: 'home' }, lasts: seconds }, reminder(daily, seconds, pick))], over: [] };
		},

		// The newest announcement. An older one there now means the newest was taken down.
		post(body) {
			if (!body || !body.found || !body.id) return nothing();
			const state = store.get();
			const date = String(body.date || '');
			const last = state.post;
			if (last && (last.id === String(body.id) || date <= last.date)) return nothing();
			store.set({ post: { id: String(body.id), date } });
			if (!last || !wants('posts')) return nothing();
			return { show: [{ kind: 'posts', key: 'post', group: 'posts', title: 'News From Empanadas.io', body: String(body.title || 'There is a new announcement.'),
				route: { screen: 'updates', id: String(body.id) } }], over: [] };
		},

		// The inbox: the player's other devices waiting to be let in, and friends asking for their copy of a conversation.
		// asks: those devices, [{ device, label }], or null when the site couldn't say.
		devices(inbox, asks = null) {
			if (!inbox) return nothing();
			const state = store.get();
			const show = [];
			const over = [];
			const waiting = Math.max(0, Number(inbox.pairing_waiting) || 0);
			const paired = listOf(state.pairs);
			const devices = !waiting ? [] : asks ? asks.filter((a) => a && a.device).slice(0, REQUESTS_EACH) : paired.length ? paired.map((device) => ({ device })) : [{ device: UNNAMED }];
			for (const { device, label } of devices) {
				if (paired.includes(device) || !wants('devices')) continue;
				const name = String(label || '').trim().slice(0, 60) || 'A new device';
				show.push({ kind: 'devices', key: 'pair-' + device, group: 'devices', title: 'New Device Wants Your Messages', toast: name + ' wants your messages.',
					body: name + ' is asking to read your encrypted messages. Click to approve it.', route: { screen: 'messages' } });
			}
			for (const device of paired) if (!devices.some((a) => a.device === device)) over.push('pair-' + device);
			const pairs = devices.map((a) => a.device);
			const restores = listOf(inbox.restore_asks).map(same).filter(Boolean);
			const known = listOf(state.asks);
			for (const id of known) if (!restores.includes(id)) over.push('restore-' + id);
			for (const id of restores) {
				const c = listOf(inbox.conversations).find((x) => x && x.with && same(x.with.id) === id);
				if (known.includes(id) || !c || !wants('devices')) continue;
				const name = c.with.username || 'A friend';
				show.push({ kind: 'devices', key: 'restore-' + id, group: 'devices', title: name + ' Asked for Your Copy', picture: c.with.pfp || null,
					body: name + " is on a new device and can't read your encrypted messages. Click to review sending them your copy.", route: { screen: 'messages', id: String(c.with.id).toLowerCase() } });
			}
			if (pairs.join() !== paired.join() || restores.join() !== known.join()) store.set({ pairs, asks: restores });
			return { show, over };
		},

		// A kind turned on again starts from now, not from when it was turned off.
		restart(kind) {
			if (kind === 'scores') store.set({ bests: undefined });
			if (kind === 'reminders') store.set({ ignored: 0 });
		},

		clear: () => store.reset()
	};
}

module.exports = { createNotices, wanted, SWITCHES, DEFAULTS };
