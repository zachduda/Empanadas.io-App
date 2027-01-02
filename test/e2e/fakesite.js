'use strict';

// A stand-in for empanadas.io and api.empanadas.io, for driving the whole
// app end to end (test/e2e/run.js). The games are the site's real files,
// one made-up account, with a session cookie as the real one.
//
// The sign-in is checked as the site checks it: a code is only good with the
// verifier its challenge was made from.

const crypto = require('crypto');
const fs = require('fs');
const https = require('https');
const path = require('path');
const dme2ee = require('../../lib/dme2ee');
const resourcesLib = require('../../lib/resources');

const ME = '1a2b3c4d-0000-4000-8000-00000000c0de';
const SHELL = path.join(__dirname, '..', '..', 'shell');
const SHELL_API = Number(/const SHELL_API = (\d+);/.exec(fs.readFileSync(path.join(__dirname, '..', '..', 'main.js'), 'utf8'))[1]);
const FRIENDS = [
	['ab12cd34-1111-4111-8111-111111111111', 'SpinQueen', 'online', 'Online'],
	['ab12cd34-2222-4222-8222-222222222222', 'FlappyFan', 'away', 'Active 4m ago'],
	['ab12cd34-3333-4333-8333-333333333333', 'TowerTom', 'offline', 'Active 2d ago']
];

const b64url = (buf) => Buffer.from(buf).toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');

function history(days) {
	const out = [];
	let total = 840000;
	const today = new Date();
	for (let i = days - 1; i >= 0; i--) {
		const d = new Date(today.getFullYear(), today.getMonth(), today.getDate() - i);
		total += Math.round(4000 + 6000 * Math.abs(Math.sin(i / 3)) + (i % 7 === 0 ? 9000 : 0));
		out.push({ date: d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0'), spins: total });
	}
	return out;
}

// sign(statement): the release key's signature over the published screens (none: unsigned, which the app ignores).
function createFakeSite({ siteDir, certDir, sign = null }) {
	const state = {
		daily: { streak: 3, claimed: false },
		rewards: [],
		claimedRewards: [],
		sessions: new Set(),
		codes: new Map(),
		requests: [],
		down: false,
		settings: { publicaccount: 1, starsign: 1, allownf: 1, analytics: 1, theme: 0, promoemails: 0, otheremails: 1, recapemails: 1, newsignins: 1 },
		bio: 'Spinning since 2021 🌀',
		alerts: [
			{ id: 7, key: '7.1', title: 'Maintenance Tonight', message: 'Saving may pause for a few minutes around 11 PM ET while we upgrade the servers.', style: 'warning', screens: ['home', 'games'], dismissible: true, link: { url: 'https://empanadas.io/v2/updates', label: 'Details' }, ends: null },
			{ id: 8, key: '8.1', title: '', message: 'Version 2.1 is out on the App Store and for desktop.', style: 'info', screens: ['settings'], dismissible: false, link: null, ends: null }
		],
		outgoing: new Set(),
		answered: [],
		pairing: [],
		friends: new Set(FRIENDS.map((f) => f[0])),
		incoming: new Set(['ab12cd34-4444-4444-8444-444444444444']),
		saves: [],
		pings: 0,
		early: true,
		photos: new Map(),
		uploads: new Map(),
		photoLimit: false,
		// Conversations with encryption on, the friend's devices besides theirKey, and what the next sends are refused with.
		e2ee: new Set(),
		theirMore: [],
		refuse: [],
		messages: new Map([[FRIENDS[0][0], [
			{ id: 1, from_me: true, text: 'gg on that last prestige!', sent: Math.floor(Date.now() / 1000) - 7200, read: true },
			{ id: 2, from_me: false, text: 'thanks!! want to race to 25?', sent: Math.floor(Date.now() / 1000) - 600, read: false }
		]]]),
		messageId: 2,
		// By id, as a player's: { name, owner, state, members: the others, by when they came, blocked }. Its messages are in `messages`.
		groups: new Map(),
		groupKeys: new Map(),
		typing: [],
		blocked: new Set(),
		marked: new Set(),
		reports: [],
		photoDays: 0,
		clearing: 0,
		searches: [],
		// rel => contents: shell files changed by a deploy since the app shipped.
		resourceOverrides: new Map(),
		// ms.
		resourcesDelay: 0,
		statusIndicator: 'minor'
	};

	// This checkout's screens, published to the site with the changes a deploy made.
	function desktopFiles(shell) {
		const files = new Map();
		if (shell !== SHELL_API) return files;
		for (const entry of fs.readdirSync(SHELL, { recursive: true, withFileTypes: true })) {
			const file = path.join(entry.parentPath, entry.name);
			const rel = path.relative(SHELL, file).split(path.sep).join('/');
			if (entry.isFile() && resourcesLib.isSafePath(rel)) files.set(rel, fs.readFileSync(file));
		}
		for (const [rel, body] of state.resourceOverrides) files.set(rel, Buffer.from(body));
		return files;
	}

	const csrf = 'csrf-' + crypto.randomBytes(6).toString('hex');

	const pfp = (name) => '/pfp/lg/' + name + '.png';
	const friendRow = ([id, username, s, label], relation = 'friends') => ({
		username, id, uuid: id, pfp: pfp(username), default_pfp: false, relation, state: s, label, is_you: false
	});

	function dashboard() {
		const h = history(120);
		const lifetime = h[h.length - 1].spins;
		return {
			ok: true, api: 1,
			account: { username: 'Empanadero', uuid: ME, pfp: pfp('me'), has_custom_pfp: true, email_verified: true, days: 1342 },
			peppers: 1287, pumpkins: 14, pumpkin_season: true,
			spin: { lifetime, prestige: 23, ascends: 4, spins: 61234, progress: 22.61 },
			flappy: { high: 87, recent: 64, played: 412, progress: 73.56 },
			tower: { high: 142, recent: 97, played: 203, progress: 68.3 },
			goop: !state.early ? undefined : { high: 48250, recent: 31900, played: 37, progress: 66.1, furthest: 14, rats: 2140 },
			xp: { total: 48250, rank: 'Golden Folder', icon: '🥟', next: 60000, next_rank: 'Empanada Legend', progress: 61.2, breakdown: [{ label: 'Lifetime Spins', xp: 30120, percent: 62 }, { label: 'Flappy Highscore', xp: 8700, percent: 18 }, { label: 'Tower Highscore', xp: 6430, percent: 13 }, { label: 'Account Longevity', xp: 3000, percent: 7 }] },
			friends: {
				total: state.friends.size, online: 1, pending: state.incoming.size,
				list: FRIENDS.filter((f) => state.friends.has(f[0])).map((f) => ({ username: f[1], uuid: f[0], pfp: pfp(f[1]), default_pfp: false, state: f[2], label: f[3] }))
			},
			spin_history: h,
			daily: daily(),
			alerts: state.alerts,
			rewards: state.rewards,
			generated: Math.floor(Date.now() / 1000)
		};
	}

	function daily() {
		const { streak, claimed } = state.daily;
		const day = claimed ? Math.max(1, streak) : streak + 1;
		const pays = (n) => [10, 12, 15, 18, 22, 26, 30][Math.min(n, 7) - 1];
		const first = Math.max(1, day - 6);
		const week = Array.from({ length: 7 }, (_, i) => {
			const n = first + i;
			return { day: n, reward: pays(n), done: n < day || (n === day && claimed), today: n === day };
		});
		return { claimed, streak, day, reward: pays(day), tomorrow: pays(day + 1), best: Math.max(9, streak), total: 40, week,
			base_reward: 10, streak_reward: 30, streak_days: 7, next_in: claimed ? 5 * 3600 + 12 * 60 : null };
	}

	function board(game) {
		const names = ['SpinQueen', 'Empanadero', 'FlappyFan', 'MasaMaster', 'TowerTom', 'CrispyCrust', 'Jeff', 'Chorizo', 'Golden1', 'PepperPal'];
		return names.map((username, i) => {
			const id = username === 'Empanadero' ? ME : 'ab12cd34-' + String(i).padStart(4, '0') + '-4000-8000-000000000000';
			const row = { rank: i + 1, id, username, pfp: pfp(username), default_pfp: false, private: i === 7 };
			if (!row.private) {
				row.score = game === 'spin' ? 2900000 - i * 210000 : game === 'flappy' ? 140 - i * 9 : game === 'tower_daily' ? 64 - i * 4 : game === 'goop' ? 96400 - i * 7350 : 260 - i * 15;
				if (game === 'spin') Object.assign(row, { ascends: 9 - Math.floor(i / 2), prestige: 40 - i * 2 });
				else if (game === 'goop') row.level = 24 - i * 2;
				else if (game !== 'tower_daily') row.recent = Math.max(1, row.score - 20);
			}
			return row;
		});
	}

	function profile(id) {
		const self = !id || id === ME;
		if (self) {
			return {
				ok: true, api: 1,
				profile: { id: ME, username: 'Empanadero', pfp: pfp('me'), default_pfp: false, is_self: true, admin: false, supporter: true, private: false, email_verified: true, member_since: '2022-07-14', days: 1342, presence: { state: 'online', label: 'Online' }, bio: state.bio, star_sign: { name: 'Cancer', symbol: '♋', blurb: 'Loyal, protective, and very into comfort food.' } },
				relationship: { state: 'self', accepts_requests: true },
				xp: { total: 48250, rank: 'Golden Folder', icon: '🥟', range: [40000, 60000], next: 60000, next_rank: 'Empanada Legend', progress: 61.2, breakdown: [{ label: 'Spin Game', xp: 30120, percent: 62 }, { label: 'Flappy', xp: 8700, percent: 18 }, { label: 'Tower', xp: 6430, percent: 13 }, { label: 'Account age', xp: 3000, percent: 7 }] },
				stats: { spin: { lifetime: 1500000, current: 61234, ascends: 4, prestige: 23 }, flappy: { high: 87, played: 412, recent: 64 }, tower: { high: 142, played: 203, recent: 97, best_streak: 31, perfects: 88 }, goop: { high: 48250, played: 37, recent: 31900, furthest: 14, rats: 2140, bosses: 5 }, peppers: { current: 1287, lifetime: 9120 }, pumpkins: 14, pumpkin_season: true },
				friends: {
					total: state.friends.size, pending: state.incoming.size,
					list: [
						...[...state.incoming].map((fid) => ({ username: 'NewChallenger', id: fid, pfp: pfp('new'), default_pfp: false, relation: 'incoming', state: 'online', label: 'Online', is_you: false })),
						...FRIENDS.filter((f) => state.friends.has(f[0])).map((f) => friendRow(f)),
						...[...state.outgoing].map((fid) => ({ username: 'MasaMaster', id: fid, pfp: pfp('masa'), default_pfp: false, relation: 'outgoing', state: 'offline', label: '', is_you: false }))
					]
				},
				csrf
			};
		}
		const f = FRIENDS.find((x) => x[0] === id) || [id, 'MasaMaster', 'offline', 'Active 1w ago'];
		const relation = state.friends.has(id) ? 'friends' : state.outgoing.has(id) ? 'outgoing' : state.incoming.has(id) ? 'incoming' : 'none';
		return {
			ok: true, api: 1,
			profile: { id, username: f[1], pfp: pfp(f[1]), default_pfp: false, is_self: false, admin: f[1] === 'SpinQueen', supporter: false, private: false, email_verified: null, member_since: '2023-02-02', days: 1001, presence: relation === 'friends' ? { state: f[2], label: f[3] } : null, bio: 'gg', star_sign: null },
			relationship: { state: relation, accepts_requests: true },
			xp: { total: 21000, rank: 'Crimper', icon: '🌀', next: 25000, next_rank: 'Golden Folder', progress: 40, breakdown: [] },
			stats: { spin: { lifetime: 900000, current: 1200, ascends: 1, prestige: 9 }, flappy: { high: 50, played: 99, recent: 21 }, tower: null, peppers: { current: 20, lifetime: 900 }, pumpkins: 0, pumpkin_season: true },
			friends: { total: 2, pending: 0, list: [friendRow(FRIENDS[0])] },
			csrf
		};
	}

	const person = (id) => {
		const f = FRIENDS.find((x) => x[0] === id) || [id, 'MasaMaster', 'offline', ''];
		const friends = state.friends.has(id);
		return { id, username: f[1], pfp: pfp(f[1]), default_pfp: false, relation: friends ? 'friends' : 'none', state: friends ? f[2] : null, label: friends ? f[3] : null };
	};
	const LIMITS = { max: 20, name_length: 40 };
	const nameOf = (id) => (id === ME ? 'Empanadero' : person(id).username);
	const groupTitle = (g) => g.name || (g.members.length ? g.members.map(nameOf).join(', ') : 'Empty Group');
	const groupPerson = (id) => ({ id, username: groupTitle(state.groups.get(id)), pfp: pfp('group'), default_pfp: true, relation: 'group', state: null, label: null });
	const groupPlayer = (g, id) => Object.assign({}, person(id), id === ME ? { username: 'Empanadero', pfp: pfp('me'), relation: 'self' } : {},
		{ me: id === ME, owner: g.owner === id, blocked: state.blocked.has(id), has_keys: id === ME || state.groupKeys.has(id), joined: 1 });
	const groupTag = (g) => crypto.createHash('sha256').update(JSON.stringify([g, [...state.groupKeys].map(([who, k]) => who + k.device), [...state.blocked], state.deviceId])).digest('hex').slice(0, 16);
	const withWhom = (id) => (state.groups.has(id) ? groupPerson(id) : person(id));
	function groupShape(id, tag) {
		const g = state.groups.get(id), isIn = g.state === 'member', all = isIn ? [ME, ...g.members] : [];
		const shape = { id, name: g.name, state: g.state, owner: isIn ? g.owner : null, count: all.length, max: LIMITS.max, created: 1, tag: groupTag(g), people: FRIENDS.filter((f) => !all.includes(f[0])).map((f) => Object.assign(groupPlayer(g, f[0]), { devices: state.groupKeys.has(f[0]) ? [state.groupKeys.get(f[0]).device] : [] })) };
		if (tag === shape.tag) return shape;
		const keys = all.filter((who) => (who === ME ? state.deviceKey : state.groupKeys.has(who)))
			.map((who) => [who, [who === ME ? { device: state.deviceId, key: state.deviceKey } : { device: state.groupKeys.get(who).device, key: state.groupKeys.get(who).publicKey }]]);
		return Object.assign(shape, { members: all.map((who) => groupPlayer(g, who)), keys: Object.fromEntries(keys) });
	}
	// The site's word on something that happened in one.
	function groupNote(id, kind, who, extra) {
		const list = state.messages.get(id) || [];
		const said = { group_created: 'started the group with', group_added: 'added', group_removed: 'removed', group_left: 'left.', group_renamed: 'named the group ' + extra + '.' }[kind];
		list.push({ id: ++state.messageId, from_me: true, sender: ME, kind, who, name: extra || null, text: 'You ' + said + (kind === 'group_left' || kind === 'group_renamed' ? '' : ' ' + who.map(nameOf).join(' and ') + '.'), sent: Math.floor(Date.now() / 1000), read: true });
		state.messages.set(id, list);
	}
	function groupAction(action, form, other) {
		const no = (status, reason, more) => ({ status, body: Object.assign({ ok: false, api: 1, reason }, more) });
		const members = String(form.get('members') || '').split(',').filter(Boolean).map(dashed);
		const strangers = members.filter((m) => !state.friends.has(m));
		if (strangers.length) return no(403, 'not_friends', { who: strangers });
		let id = other, g = state.groups.get(other);
		if (action === 'group_create') {
			if (members.length < 2) return no(400, 'too_few');
			id = '9f00aa00-' + String(state.groups.size + 1).padStart(4, '0') + '-4000-8000-000000000000';
			g = { name: form.get('name'), owner: ME, state: 'member', members };
			state.groups.set(id, g);
			groupNote(id, 'group_created', members);
		} else if (!g) return no(404, 'not_found');
		if (action === 'group_add') { g.members.push(...members); groupNote(id, 'group_added', members); }
		if (action === 'group_remove') {
			const gone = dashed(form.get('member'));
			if (g.owner !== ME) return no(403, 'not_owner');
			g.members = g.members.filter((m) => m !== gone);
			groupNote(id, 'group_removed', [gone]);
		}
		if (action === 'group_rename') { g.name = form.get('name'); groupNote(id, 'group_renamed', [], g.name); }
		if (action === 'group_leave') {
			state.messages.delete(id);
			g.state = 'left';
		}
		return { ok: true, api: 1, ...me, with: groupPerson(id), group: groupShape(id), can_message: !canMessage(id), reason: canMessage(id), duplicate: false, unread: allWaiting(), csrf };
	}

	const canMessage = (id) => (state.groups.has(id) ? (state.groups.get(id).state !== 'member' ? state.groups.get(id).state : state.groups.get(id).members.length ? null : 'alone') : state.blocked.has(id) ? 'blocked' : state.friends.has(id) ? null : 'not_friends');
	const dashed = (raw) => String(raw || '').toLowerCase().replace(/-/g, '').replace(/^(.{8})(.{4})(.{4})(.{4})(.{12})$/, '$1-$2-$3-$4-$5');

	const raw = (id) => id.replace(/-/g, '');
	const waitingFrom = (id) => (state.messages.get(id) || []).filter((m) => !m.from_me && !m.read).length || (state.marked.has(id) ? 1 : 0);
	const allWaiting = () => [...state.messages.keys()].reduce((n, id) => n + waitingFrom(id), 0);
	const me = { me: raw(ME) };
	const PHOTOS = { max_bytes: 1884188, webp: true };
	const sentPhotos = () => [...state.messages.values()].flat().filter((m) => m.from_me && state.photos.has(m.id)).map((m) => m.id);
	const storage = () => ({ used: 460e6, limit: 500e6, photos: sentPhotos().length, clearing: state.clearing });
	const erase = (gone) => { for (const [id, list] of state.messages) state.messages.set(id, list.filter((m) => !gone(m))); };
	function messages(req, url, form) {
		if (req.method !== 'POST') {
			const photo = url.searchParams.get('photo');
			if (photo) return state.photos.has(Number(photo)) ? { bytes: state.photos.get(Number(photo)) } : { status: 404, body: { ok: false, api: 1, reason: 'not_found' } };
			if (url.searchParams.get('storage')) return { ok: true, api: 1, storage: storage(), settings: { photo_days: state.photoDays }, csrf };
			if (url.searchParams.get('pairing')) return { ok: true, api: 1, pairing: state.pairing, csrf };
			const id = url.searchParams.get('with');
			const q = url.searchParams.get('search');
			if (q) {
				const words = q.toLowerCase().split(/\s+/);
				const results = [...state.messages].flatMap(([other, list]) => list
					.filter((m) => words.every((w) => String(m.text).toLowerCase().includes(w)))
					.map((m) => ({ with: withWhom(other), message: m })))
					.sort((a, b) => b.message.id - a.message.id);
				state.searches.push(q);
				return { ok: true, api: 1, terms: words, results, has_more: false, next: null, too_short: false, encrypted: [], csrf };
			}
			if (!id) {
				const conversations = [...state.messages].map(([other, list]) => {
					const last = list[list.length - 1];
					const g = state.groups.get(other);
					const more = g && { kind: last.kind, who: last.who, sender: last.sender, sender_name: nameOf(last.sender), blocked: state.blocked.has(last.sender), cipher: last.cipher, nonce: last.nonce };
					return { with: withWhom(other), group: g && { id: other, name: g.name, state: g.state, count: g.members.length + 1, members: g.members.slice(0, 3).map(person) },
						last: { id: last.id, from_me: last.from_me, preview: last.text, sent: last.sent, read: last.read, ...more },
						unread: waitingFrom(other), marked_unread: state.marked.has(other) && list.every((m) => m.from_me || m.read), can_message: !canMessage(other), reason: canMessage(other) };
				}).sort((a, b) => b.last.id - a.last.id);
				return { ok: true, api: 1, conversations, pairing_waiting: state.pairing.length, unread: conversations.reduce((n, c) => n + c.unread, 0),
					blocked: [...state.blocked].map((b) => person(b)), max_length: 1000, ...me, groups: LIMITS, csrf };
			}
			const other = dashed(id);
			const list = state.messages.get(other) || [];
			const after = Number(url.searchParams.get('after')) || 0;
			const opened = !after && !url.searchParams.get('peek') && state.marked.delete(other) ? { unread: allWaiting() } : {};
			const since = Number(url.searchParams.get('since')) || 0;
			const listed = (k) => ({ device: k.device, key: k.publicKey });
			const keys = state.theirKey ? { keys: { mine: state.deviceId ? [{ device: state.deviceId, key: state.deviceKey }] : [], theirs: [state.theirKey, ...state.theirMore].map(listed) } } : {};
			if (state.groups.has(other)) {
				return { ...me, ...opened, ok: true, api: 1, with: groupPerson(other), group: groupShape(other, url.searchParams.get('tag')), can_message: !canMessage(other), reason: canMessage(other), blocked: false,
					e2ee: { on: true, by: null }, keys: { mine: [], theirs: [] }, now: Math.floor(Date.now() / 1000), typing: state.typing.length > 0, typing_who: state.typing,
					messages: list.filter((m) => m.id > after).map((m) => Object.assign({}, m, { blocked: !m.kind && state.blocked.has(m.sender) })), changed: list.filter((m) => after && since && m.id <= after && m.changed >= since), has_more: false,
					seen: state.groupSeen || [], seen_up_to: 0, seen_at: null, plain_left: null, restore: null, max_length: 1000, photos: PHOTOS, csrf };
			}
			return { ...me, ...keys, ...opened, ok: true, api: 1, with: person(other), can_message: !canMessage(other), reason: canMessage(other), blocked: state.blocked.has(other),
				e2ee: { on: state.e2ee.has(other), by: null }, now: Math.floor(Date.now() / 1000),
				messages: list.filter((m) => m.id > after), changed: list.filter((m) => after && since && m.id <= after && m.changed >= since), has_more: false,
				seen_up_to: list.filter((m) => m.from_me && m.read).reduce((n, m) => Math.max(n, m.id), 0), max_length: 1000, photos: PHOTOS, csrf };
		}
		if (form.get('csrf') !== csrf) return { status: 403, body: { ok: false, api: 1, reason: 'csrf' } };
		const action = form.get('action');
		const other = dashed(form.get('to') || form.get('with'));
		if (action.startsWith('group_')) return groupAction(action, form, other);
		if (action === 'react') {
			const m = [...state.messages.values()].flat().find((x) => x.id === Number(form.get('message')));
			const emoji = form.get('emoji') || null;
			const all = ((m.reactions && m.reactions.all) || []).map((r) => ({ emoji: r.emoji, who: r.who.filter((w) => w !== ME) }));
			if (emoji) { const same = all.find((r) => r.emoji === emoji); if (same) same.who.push(ME); else all.push({ emoji, who: [ME] }); }
			m.reactions = { mine: emoji, theirs: null, all: all.filter((r) => r.who.length) };
			m.changed = Math.floor(Date.now() / 1000) + 1;
			return { ok: true, api: 1, message: m };
		}
		if (action === 'photo') {
			if (state.photoLimit) return { status: 429, body: { ok: false, api: 1, reason: 'photo_limit' } };
			const upload = crypto.randomBytes(16).toString('hex');
			state.uploads.set(upload, form.file);
			return { ok: true, api: 1, photo: upload };
		}
		if (action === 'send') {
			if (canMessage(other)) return { status: 403, body: { ok: false, api: 1, reason: canMessage(other) } };
			if (state.refuse.length) return { status: 429, body: Object.assign({ ok: false, api: 1 }, state.refuse.shift()) };
			const list = state.messages.get(other) || [];
			const again = list.find((m) => m.nonce && m.nonce === form.get('nonce'));
			if (again) return { ok: true, api: 1, message: again, duplicate: true };
			const message = { id: ++state.messageId, from_me: true, text: form.get('text'), sent: Math.floor(Date.now() / 1000), read: false, nonce: form.get('nonce') };
			if (state.groups.has(other)) Object.assign(message, { sender: ME, reply_to: Number(form.get('reply_to')) || null, reactions: { mine: null, theirs: null, all: [] } });
			if (form.get('cipher')) Object.assign(message, { text: 'Encrypted message', cipher: form.get('cipher') });
			if (form.get('photo')) {
				if (!state.uploads.has(form.get('photo'))) return { status: 409, body: { ok: false, api: 1, reason: 'photo_gone' } };
				state.photos.set(message.id, state.uploads.get(form.get('photo')));
			}
			list.push(message);
			state.messages.set(other, list);
			return { ok: true, api: 1, message, duplicate: false };
		}
		if (action === 'read') {
			for (const m of state.messages.get(other) || []) if (!m.from_me) m.read = true;
			state.marked.delete(other);
			return { ok: true, api: 1, marked: 1, unread: allWaiting() };
		}
		if (action === 'unread') {
			state.marked.add(other);
			return { ok: true, api: 1, marked_unread: true, unread: allWaiting() };
		}
		if (action === 'block' || action === 'unblock') {
			if (action === 'block') { state.blocked.add(other); state.friends.delete(other); } else state.blocked.delete(other);
			return { ok: true, api: 1, blocked: action === 'block', unread: 0 };
		}
		if (action === 'report') {
			state.reports.push({ message: Number(form.get('message')), reason: form.get('reason'), note: form.get('note'), text: form.get('text'), photo: form.get('photo_info') });
			return { ok: true, api: 1, reported: true };
		}
		if (action === 'clear_photos' || (action === 'settings' && form.has('photo_days'))) {
			const ids = action === 'clear_photos' ? sentPhotos() : [];
			if (action === 'settings') state.photoDays = Number(form.get('photo_days'));
			erase((m) => ids.includes(m.id));
			if (ids.length) state.clearing = 460e6;
			return { ok: true, api: 1, settings: { photo_days: state.photoDays }, messages: ids, deleted: ids.length, storage: storage(), unread: allWaiting() };
		}
		if (action === 'erase_all') {
			const deleted = [...state.messages.values()].flat().filter((m) => m.from_me).length;
			state.messages.clear();
			return { ok: true, api: 1, deleted, storage: storage(), unread: 0 };
		}
		if (action === 'register_key') {
			state.deviceKey = form.get('public_key');
			dme2ee.deviceId(state.deviceKey).then((id) => { state.deviceId = id; });
			return { ok: true, api: 1 };
		}
		return { status: 400, body: { ok: false, api: 1, reason: 'unknown_action' } };
	}

	state.reply = (id, text) => {
		const list = state.messages.get(id) || [];
		list.push({ id: ++state.messageId, from_me: false, text, sent: Math.floor(Date.now() / 1000), read: false });
		state.messages.set(id, list);
		for (const m of list) if (m.from_me) m.read = true;
	};

	state.encrypt = async (id, on = true) => {
		state.theirKey = state.theirKey || await dme2ee.newDeviceKey(true);
		if (on) state.e2ee.add(id);
		else state.e2ee.delete(id);
	};

	// Sealed for the app's key, as another player's app sends it. stamp: when it says it was sent, and after which. Its id.
	state.sendSealed = async (id, text, { stamp = null, photo = null, nonce = crypto.randomBytes(16).toString('hex') } = {}) => {
		const theirs = state.theirKey = state.theirKey || await dme2ee.newDeviceKey(true);
		const message = { id: ++state.messageId, from_me: false, text: 'Encrypted message', sent: Math.floor(Date.now() / 1000), read: false, nonce };
		message.cipher = await dme2ee.seal(text, [{ device: await dme2ee.deviceId(state.deviceKey), key: state.deviceKey }],
			{ from: theirs, sender: raw(id), recipient: raw(ME), nonce, photo: photo && photo.info, stamp });
		if (photo) state.photos.set(message.id, Buffer.from(photo.sealed));
		state.messages.set(id, (state.messages.get(id) || []).concat(message));
		return message.id;
	};
	state.sendPhoto = async (id, jpeg, caption) => state.sendSealed(id, dme2ee.photoWords(caption), { photo: await dme2ee.sealPhoto(jpeg) });
	// One of a group's others writes in it, sealed for the app's key. Its id.
	state.inGroup = async (id, who, text, extra) => {
		if (!state.groupKeys.has(who)) await state.groupDevice(who);
		const nonce = crypto.randomBytes(16).toString('hex');
		const message = Object.assign({ id: ++state.messageId, from_me: false, sender: who, text: 'Encrypted message', sent: Math.floor(Date.now() / 1000), read: false, nonce, reactions: { mine: null, theirs: null, all: [] } }, extra);
		message.cipher = await dme2ee.seal(text, [{ device: await dme2ee.deviceId(state.deviceKey), key: state.deviceKey }],
			{ from: state.groupKeys.get(who), sender: raw(who), recipient: await dme2ee.groupContext(raw(id)), nonce });
		state.messages.set(id, (state.messages.get(id) || []).concat(message));
		return message.id;
	};
	state.groupDevice = async (who) => state.groupKeys.set(who, await dme2ee.newDeviceKey(true));
	state.openInGroup = async (id, message, who) => dme2ee.opening(message.cipher, state.groupKeys.get(who), { sender: raw(ME), recipient: await dme2ee.groupContext(raw(id)), nonce: message.nonce });
	state.FRIENDS = FRIENDS;
	// As that friend's other messages name it.
	state.reference = (id, nonce) => dme2ee.reference({ sender: raw(id), recipient: raw(ME), nonce });

	// The friend deletes one of theirs.
	state.unsend = (id, message) => {
		const m = state.messages.get(id).find((x) => x.id === message);
		delete m.cipher;
		Object.assign(m, { deleted: true, text: '', changed: Math.floor(Date.now() / 1000) + 1 });
	};

	// A message sent from the app, as the other player's app opens it.
	state.openWords = (id, message, key = state.theirKey) => dme2ee.opening(message.cipher, key, { sender: raw(ME), recipient: raw(id), nonce: message.nonce });
	state.openSent = async (id, message) => {
		const got = await state.openWords(id, message);
		return { text: got.text, picture: Buffer.from(await dme2ee.openPhoto(state.photos.get(message.id), got.photo)) };
	};
	// The code the friend's own app shows.
	state.friendCode = (id) => dme2ee.verifyCode({ player: raw(id), devices: [state.theirKey, ...state.theirMore].map((k) => k.device) }, { player: raw(ME), devices: [state.deviceId] });

	// Its fields, and its one file as `file`.
	function multipart(body, boundary) {
		const form = new URLSearchParams();
		for (const part of body.toString('latin1').split('--' + boundary).slice(1, -1)) {
			const at = part.indexOf('\r\n\r\n');
			const value = Buffer.from(part.slice(at + 4, -2), 'latin1');
			if (part.slice(0, at).includes('filename=')) form.file = value;
			else form.append(/name="([^"]+)"/.exec(part)[1], value.toString('utf8'));
		}
		return form;
	}

	function signedIn(req) {
		const cookie = req.headers.cookie || '';
		const m = /(?:^|;\s*)UAK=([^;]+)/.exec(cookie);
		return !!(m && state.sessions.has(m[1]));
	}

	const send = (res, status, body, headers = {}) => {
		res.writeHead(status, Object.assign({ 'content-type': 'application/json; charset=utf-8', 'cache-control': 'private, no-store' }, headers));
		res.end(typeof body === 'string' || Buffer.isBuffer(body) ? body : JSON.stringify(body));
	};

	const TYPES = { '.html': 'text/html; charset=utf-8', '.css': 'text/css', '.js': 'application/javascript', '.png': 'image/png', '.gif': 'image/gif', '.webp': 'image/webp', '.mp3': 'audio/mpeg', '.wav': 'audio/wav', '.woff2': 'font/woff2', '.ico': 'image/x-icon', '.svg': 'image/svg+xml', '.json': 'application/json' };

	function serveStatic(req, res, pathname) {
		let rel = pathname;
		if (['/spin', '/flappy', '/tower', '/goop'].includes(rel)) rel += '.html';
		if (rel.startsWith('/pfp/')) {
			const pics = ['/Content/Images/Jeff/jeff.png', '/Content/Images/empanada.png', '/Content/Images/floppa.png', '/Content/Images/pumpkin.png', '/Content/Images/Jeff/jeffhd.png'];
			const n = [...rel].reduce((sum, c) => sum + c.charCodeAt(0), 0);
			rel = pics[n % pics.length];
		}
		const file = path.normalize(path.join(siteDir, rel));
		if (!file.startsWith(siteDir + path.sep)) return send(res, 404, 'no', { 'content-type': 'text/plain' });
		fs.stat(file, (err, stat) => {
			if (err || !stat.isFile()) return send(res, 404, '<h1>404</h1>', { 'content-type': 'text/html' });
			const etag = '"' + stat.size.toString(16) + '-' + Math.floor(stat.mtimeMs).toString(16) + '"';
			if (req.headers['if-none-match'] === etag) {
				res.writeHead(304, { etag });
				return res.end();
			}
			const headers = { 'content-type': TYPES[path.extname(file).toLowerCase()] || 'application/octet-stream', etag, 'content-length': stat.size, 'cache-control': 'public, max-age=3600' };
			if (rel.endsWith('.html')) headers['content-security-policy'] = "frame-ancestors 'self'";
			res.writeHead(200, headers);
			if (req.method === 'HEAD') return res.end();
			fs.createReadStream(file).pipe(res);
		});
	}

	function handle(req, res, body) {
		const url = new URL(req.url, 'https://' + (req.headers.host || 'empanadas.io'));
		const host = (req.headers.host || '').split(':')[0];
		if (!req.delayed) state.requests.push({ host, method: req.method, path: url.pathname, query: url.search, cookie: req.headers.cookie || '', ua: req.headers['user-agent'] || '', at: Date.now() });
		const parts = /^multipart\/form-data; boundary=(.+)$/.exec(req.headers['content-type'] || '');
		const form = parts ? multipart(body, parts[1]) : new URLSearchParams(body.toString('utf8'));
		const p = url.pathname.replace(/^\/v2\/ios\//, '/v2/app/');

		if (host === '9c0yt9mrrj7l.statuspage.io') {
			if (p === '/api/v2/status.json') return send(res, 200, { page: { id: '9c0yt9mrrj7l' }, status: { indicator: state.statusIndicator, description: 'Minor Service Outage' } });
			return send(res, 404, { error: 'not found' });
		}
		if (host === 'empanadas.statuspage.io') {
			const page = (title, main) => '<!doctype html><html><head><meta charset="utf-8"><title>' + title + '</title>' +
				'<style>body{margin:0;background:#1e1e91;color:#fff;font-family:Georgia,serif}.masthead{padding:28px}.container{padding:0 28px}' +
				'.box{background:#fff;color:#222;border-radius:6px;padding:16px;margin-bottom:16px}.updates-dropdown-container{float:right}' +
				'a{color:#9cf}</style></head><body><div class="masthead"><a class="logo-container" href="https://empanadas.io/"><b>Empanadas.io</b></a>' +
				'<div class="updates-dropdown-container"><button class="show-updates-dropdown">Subscribe to Updates</button></div></div>' +
				'<div class="container">' + main + '<div class="powered-by"><a href="https://www.atlassian.com/software/statuspage">Powered by Atlassian Statuspage</a></div></div></body></html>';
			if (p === '/') {
				return send(res, 200, page('Empanadas.io Status', '<div class="box"><b>Partial System Outage</b></div>' +
					'<div class="box">Website — Degraded Performance</div><div class="box">Games — Operational</div>' +
					'<a class="incident" href="/incidents/abc123">Slow leaderboards</a> · <a class="history" href="/history">Incident History</a> · ' +
					'<a class="away" href="https://example.com/elsewhere">Elsewhere</a>'), { 'content-type': 'text/html; charset=utf-8' });
			}
			if (p === '/incidents/abc123') {
				return send(res, 200, page('Slow leaderboards', '<div class="box"><b>Slow leaderboards</b><p>Investigating.</p></div>'), { 'content-type': 'text/html; charset=utf-8' });
			}
			return send(res, 404, 'not found', { 'content-type': 'text/plain' });
		}

		if (host === 'api.empanadas.io') {
			if (p === '/v1/updates.php') {
				const posts = [
					{ id: 'nw2026', title: 'The desktop app goes native', content: '<p>The <b>Empanadas.io</b> app for Mac and Windows is now <i>native</i>: faster screens, games that work offline, and sign-in with your browser.</p><ul><li>Games start from this computer</li><li>Friends and leaderboards in the app</li></ul><script>alert(1)</script><p><a href="https://empanadas.io/updates">Read more</a></p>', date: '2026-11-20 18:00:00', author: { username: 'zach', pfp: '/pfp/lg/zach.png', is_admin: true } },
					{ id: 'pk2026', title: 'Pumpkin season is here 🎃', content: '<p>Find pumpkins in Spin through October.</p>', date: '2026-09-01 12:00:00', author: { username: 'zach', pfp: '/pfp/lg/zach.png', is_admin: true } }
				];
				const page = Number(url.searchParams.get('page')) || 0;
				const post = posts[page];
				return send(res, 200, post ? Object.assign({ found: true, page, total: posts.length }, post) : { found: false, page, total: posts.length }, { 'access-control-allow-origin': 'https://empanadas.io' });
			}
			return send(res, 404, { ok: false });
		}

		if (p === '/v2/ping.php') return send(res, 200, 'Pong!', { 'content-type': 'text/plain' });

		if (p === '/v2/app/resources.php' && state.resourcesDelay && !req.delayed) {
			req.delayed = true;
			setTimeout(() => handle(req, res, body), state.resourcesDelay);
			return undefined;
		}
		if (p === '/v2/app/resources.php') {
			const shell = Number(url.searchParams.get('shell'));
			const listed = {};
			for (const [rel, body] of desktopFiles(shell)) listed[rel] = { sha256: crypto.createHash('sha256').update(body).digest('hex'), size: body.length };
			const app = require('../../package.json').version;
			const from = resourcesLib.revisionOfDir(SHELL);
			const revision = resourcesLib.revisionOf(listed);
			const signature = sign ? sign(resourcesLib.statementOf({ api: shell, app, from, revision })).toString('base64') : undefined;
			return send(res, 200, { ok: true, api: 1, shell, app, from, revision, signature, files: listed });
		}
		const desktop = /^\/Content\/Desktop\/v(\d+)\/(.+)$/.exec(p);
		if (desktop) {
			const file = desktopFiles(Number(desktop[1])).get(desktop[2]);
			return file ? send(res, 200, file, { 'content-type': TYPES[path.extname(p)] || 'application/octet-stream' }) : send(res, 404, 'no', { 'content-type': 'text/plain' });
		}

		if (p === '/v2/app/signin.php') {
			const entry = state.codes.get(form.get('code'));
			const verifier = form.get('verifier') || '';
			if (!entry || entry.used || b64url(crypto.createHash('sha256').update(verifier).digest()) !== entry.challenge) {
				return send(res, 400, { ok: false, api: 1, reason: 'expired' });
			}
			entry.used = true;
			const token = 'sess' + crypto.randomBytes(8).toString('hex');
			state.sessions.add(token);
			return send(res, 200, { ok: true, api: 1, account: { username: 'Empanadero' } }, {
				'set-cookie': 'UAK=' + token + '; Path=/; Secure; HttpOnly; SameSite=Lax'
			});
		}

		if (p === '/v2/auth/logout.php') {
			state.sessions.clear();
			res.writeHead(302, { location: '/', 'set-cookie': 'UAK=deleted; Path=/; Max-Age=0; Secure; HttpOnly' });
			return res.end();
		}
		if (p === '/v2/auth/js.php') {
			return send(res, 200, '<!doctype html><script>localStorage.setItem("AFSC", JSON.stringify({theme:0,user:"Empanadero"}));location.replace("/v2/dashboard")</script>', { 'content-type': 'text/html' });
		}

		if (p.startsWith('/v2/')) {
			const inSession = signedIn(req);
			if (p === '/v2/getdata.php') {
				if (url.searchParams.get('type') === 'session') return send(res, 200, inSession ? '1' : 'no_session', { 'content-type': 'text/plain' });
				if (!inSession) return send(res, 200, 'no_session', { 'content-type': 'text/plain' });
				if (url.searchParams.get('type') === 'early') return send(res, 200, { result: true, games: state.early ? ['goop'] : [] });
				return send(res, 200, { result: true });
			}
			if (p === '/v2/updatedata.php') {
				if (!inSession) return send(res, 200, 'no_session', { 'content-type': 'text/plain' });
				state.saves.push(Object.fromEntries(form));
				return send(res, 200, { result: true });
			}
			if (!inSession) {
				if (p.startsWith('/v2/app/')) return send(res, 401, { ok: false, api: 1, reason: 'no_session' });
				if (p === '/v2/gamehistory.php') return send(res, 200, { result: false, reason: 'no_session' });
				if (p === '/v2/account_edit.php') return send(res, 200, { result: 0, reason: 'no_session' });
				res.writeHead(302, { location: '/v2/login' });
				return res.end();
			}
			switch (p) {
			case '/v2/app/dashboard.php': return send(res, 200, dashboard());
			case '/v2/app/leaderboard.php': {
				const friends = url.searchParams.get('friends') === '1';
				const among = (rows) => (friends ? rows.slice(0, 3) : rows);
				// This week's goop board doesn't list the player: their place comes apart.
				return send(res, 200, {
					ok: true, api: 1, scope: friends ? 'friends' : 'everyone',
					spin: among(board('spin')), flappy: among(board('flappy')), tower: among(board('tower')), tower_daily: among(board('tower_daily')),
					goop: state.early ? among(board('goop')) : undefined, goop_weekly: state.early ? board('goop').filter((r) => r.id !== ME) : undefined,
					daily_day: Number(new Date().toISOString().slice(0, 10).replace(/-/g, '')), daily_best: 60, weekly_best: 8200,
					places: { spin: 2, flappy: 2, tower: 2, tower_daily: 2, goop: state.early ? 2 : undefined, goop_weekly: state.early ? 14 : undefined },
					you: ME, generated: Math.floor(Date.now() / 1000) - 12, age: 12, ttl: 45
				});
			}
			case '/v2/app/profile.php': return send(res, 200, profile((url.searchParams.get('id') || '').toLowerCase()));
			case '/v2/app/account.php': return send(res, 200, {
				ok: true, api: 1,
				account: { id: 7, username: 'Empanadero', email: 'empanadero@example.com', email_verified: true, pending_email: null, pfp: pfp('me'), pfp_small: pfp('me'), has_custom_pfp: true, created_at: '2022-07-14', birthday: '2000-07-01', star_sign: 'Cancer', connections: ['google', 'discord'], two_factor: true, passkeys: 2 },
				has_birthday: true, settings: state.settings, csrf
			});
			case '/v2/app/search.php': {
				const q = (url.searchParams.get('q') || '').toLowerCase();
				const all = [['SpinQueen', FRIENDS[0][0], 'friends'], ['Spinster', 'ab12cd34-5555-4555-8555-555555555555', 'none'], ['SpinDoctor', 'ab12cd34-6666-4666-8666-666666666666', 'none']];
				return send(res, 200, { ok: true, api: 1, query: q, page: 0, has_more: false, results: all.filter((r) => r[0].toLowerCase().includes(q)).map(([username, id, relation]) => ({ id, username, pfp: pfp(username), default_pfp: false, admin: false, supporter: username === 'Spinster', vip: false, private: false, relation: state.outgoing.has(id) ? 'outgoing' : relation, accepts_requests: true })) });
			}
			case '/v2/app/feedback.php': return send(res, 200, { ok: true, api: 1, subjects: [{ id: 1, key: 'general', label: 'General Feedback', input: 'message', placeholder: "What's on your mind?", reply: true, message_required: true }, { id: 5, key: 'bug_report', label: 'Bug Report', input: 'message', placeholder: 'What went wrong?', reply: true, message_required: true }], default_subject: 1, min_length: 6, max_length: 2000, email: 'empanadero@example.com', email_verified: true, csrf });
			case '/v2/account_edit.php': {
				const action = form.get('account_change');
				if (action === 'ping') {
					state.pings++;
					return send(res, 200, { result: 1 });
				}
				if (form.get('csrf') !== csrf) return send(res, 200, { result: 0, reason: 'csrf' });
				if (action === 'delete_account' && state.oldSignIn) return send(res, 200, { result: 0, reason: 'Confirm first.', reauth_required: true });
				if (action === 'settings') {
					for (const [k, v] of form) if (k in state.settings) state.settings[k] = Number(v);
				} else if (action === 'bio') {
					state.bio = form.get('m');
				} else if (action === 'add_friend') {
					const uuid = form.get('uuid');
					state.outgoing.add(uuid.replace(/^(.{8})(.{4})(.{4})(.{4})(.{12})$/, '$1-$2-$3-$4-$5'));
				} else if (action === 'pending_friend') {
					const id = [...state.incoming][0];
					state.incoming.delete(id);
					if (form.get('r') === '1') state.friends.add(id);
				}
				return send(res, 200, { result: 1 });
			}
			case '/v2/app/versus.php':
				if (form.get('action') === 'respond') state.answered.push([form.get('id'), form.get('accept')]);
				return send(res, 200, { ok: true, api: 1, ticket: 't', url: 'wss://empanadas.io/live/hub' });
			case '/v2/app/messages.php': {
				const answer = messages(req, url, form);
				if (answer.bytes) return send(res, 200, answer.bytes, { 'content-type': 'application/octet-stream' });
				return answer.status ? send(res, answer.status, answer.body) : send(res, 200, answer);
			}
			case '/v2/app/daily.php': {
				if (req.method !== 'POST') return send(res, 405, { ok: false, api: 1, reason: 'wrong_method' });
				if (form.get('csrf') !== csrf) return send(res, 403, { ok: false, api: 1, reason: 'csrf' });
				if (state.daily.claimed) return send(res, 409, { ok: false, api: 1, reason: 'claimed', daily: daily() });
				state.daily = { streak: state.daily.streak + 1, claimed: true };
				const now = daily();
				return send(res, 200, { ok: true, api: 1, granted: now.reward, peppers: 1287 + now.reward, daily: now });
			}
			case '/v2/app/rewards.php': {
				if (req.method !== 'POST') return send(res, 405, { ok: false, api: 1, reason: 'wrong_method' });
				if (form.get('csrf') !== csrf) return send(res, 403, { ok: false, api: 1, reason: 'csrf' });
				const id = Number(form.get('id'));
				if (state.claimedRewards.includes(id)) return send(res, 409, { ok: false, api: 1, reason: 'claimed' });
				const reward = state.rewards.find((r) => r.id === id);
				if (!reward) return send(res, 410, { ok: false, api: 1, reason: 'gone' });
				state.claimedRewards.push(id);
				state.rewards = state.rewards.filter((r) => r !== reward);
				return send(res, 200, { ok: true, api: 1, reward, peppers: 1787 });
			}
			case '/v2/gamehistory.php':
				return send(res, 200, { result: true, current: { prestige: 23, ascensions: 4, manual_spins: 1500000, peppers: 1287, flappy_best: 87, tower_best: 142, goop_best: 48250 }, points: [
					{ id: 902, date: '2026-11-19 21:04:00', label: 'Nov 19, 2026 9:04 PM', prestige: 23, ascensions: 4, manual_spins: 1490000, peppers: 1250, flappy_best: 87, tower_best: 140, goop_best: 41000, full: true, restorable: true },
					{ id: 877, date: '2026-11-12 08:30:00', label: 'Nov 12, 2026 8:30 AM', prestige: 22, ascensions: 4, manual_spins: 1380000, peppers: 1100, flappy_best: 80, tower_best: 131, goop_best: null, full: true, restorable: true }
				], more: false, before: null });
			case '/v2/auth/confirm':
				if (req.method === 'POST') {
					state.oldSignIn = false;
					res.writeHead(303, { location: url.searchParams.get('next') });
					return res.end();
				}
				res.writeHead(200, { 'content-type': 'text/html' });
				return res.end('<!doctype html><title>Confirm</title><form method="post"><button>Confirm</button></form>');
			default:
				res.writeHead(200, { 'content-type': 'text/html' });
				return res.end('<!doctype html><title>Empanadas.io</title><h1>' + p + '</h1>');
			}
		}
		return serveStatic(req, res, p);
	}

	const server = https.createServer({
		key: fs.readFileSync(path.join(certDir, 'key.pem')),
		cert: fs.readFileSync(path.join(certDir, 'cert.pem'))
	}, (req, res) => {
		if (state.down) {
			req.socket.destroy();
			return;
		}
		const chunks = [];
		req.on('data', (c) => chunks.push(c));
		req.on('end', () => {
			try {
				handle(req, res, Buffer.concat(chunks));
			} catch (err) {
				send(res, 500, String(err.stack));
			}
		});
	});

	return {
		state,
		listen: (port, host = '127.0.0.1') => new Promise((resolve) => server.listen(port, host, resolve)),
		close: () => new Promise((resolve) => server.close(resolve)),
		mint(challenge) {
			const code = crypto.randomBytes(24).toString('hex');
			state.codes.set(code, { challenge, used: false });
			return code;
		}
	};
}

module.exports = {
	SHELL_API, createFakeSite, ME };
