
import { h, replace, patch, button, icon, avatar } from '../dom.js';
import { num, short, plural, pumpkinSeason, GAMES, openGames, goopOpen } from '../format.js';
import { act, load, staleBanner, errorState, skeleton, skeletonCards } from '../data.js';
import { cardTitle, gameArt, numberTile, presenceOf, symbolTile, xpBreakdown } from '../components.js';
import { spinChart } from '../chart.js';
import { checkForNew } from './updates.js';
import { dailyCard } from '../daily.js';
import { alertBanners } from '../alerts.js';

const pct = (value) => Math.max(0, Math.min(100, Number(value) || 0)) + '%';
const whole = (value) => Math.round(Number(value) || 0) + '%';
const calm = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;

const meter = (tint, width) => h('span', { class: 'meter ' + tint, 'data-same': 'meter' }, h('span', { style: { width } }));
// On the meter patch() kept, so it slides to its new length.
const fill = (card, width) => { card.querySelector('.meter > span').style.width = width; };

export function mount(container, { app }) {
	const inner = h('div', { class: 'content-inner home' });
	replace(container, inner);
	replace(inner, skeleton(2, 26), h('div', { style: { height: '20px' } }), skeletonCards(3, 90));

	let last = null;
	let gone = false;
	let entered = null;
	const alerts = alertBanners(app, 'home');
	const chart = spinChart();
	const rolls = new Map();

	// One card while Home is up, so the countdown and a claim under way survive refreshes.
	const daily = dailyCard({
		toast: (message, kind) => app.toast(message, kind),
		stale: () => { if (!gone) refresh(); },
		async claim() {
			const result = await act('claimDaily', {});
			if (result.ok && result.data && !gone) {
				if (app.state.dashboard && Number.isFinite(result.data.peppers)) app.state.dashboard.peppers = result.data.peppers;
				setTimeout(() => { if (!gone) refresh(); }, 2500);
			}
			return result;
		}
	});

	// The page's pieces, each made once, so a refresh only swaps what changed in them. They rise in one by one the first time.
	const parts = new Map();
	function part(name, make) {
		if (!parts.has(name)) {
			const el = make();
			el.classList.add('rise');
			el.style.setProperty('--i', String(parts.size));
			parts.set(name, el);
		}
		return parts.get(name);
	}
	const tileRow = h('div', { class: 'grid tiles home-tiles' });
	const gameRow = h('div', { class: 'home-games' });
	const friendRows = h('div');
	const below = h('div', { class: 'stack' });

	// Rolls from the number shown to the new one.
	function tile([label, value, symbol, tint]) {
		const el = part('tile ' + label, () => numberTile(label, 0, symbol, tint));
		const target = Number(value) || 0;
		const roll = rolls.get(el) || { at: 0, target: 0, frame: 0 };
		rolls.set(el, roll);
		if (roll.target === target) return el;
		cancelAnimationFrame(roll.frame);
		roll.target = target;
		el.title = num(target);
		const text = el.querySelector('.value');
		const from = roll.at;
		const started = performance.now();
		const duration = calm() ? 0 : 900 + Math.min(500, Math.log10(Math.abs(target - from) + 1) * 90);
		const step = (now) => {
			const t = duration ? Math.min(1, Math.max(0, now - started) / duration) : 1;
			roll.at = Math.round(from + (target - from) * (1 - Math.pow(1 - t, 4)));
			text.textContent = short(roll.at);
			if (t < 1) roll.frame = requestAnimationFrame(step);
		};
		step(started);
		return el;
	}

	function gameCard(name, { rows, progress, label, value }) {
		const card = part('game ' + name, () => h('button', { type: 'button', class: 'card mini-game t-' + name, title: 'Play ' + GAMES[name].full, onclick: () => app.play(name) }));
		patch(card,
			h('span', { class: 'mini-head' }, gameArt(name), h('span', { class: 'name' }, GAMES[name].name), h('span', { class: 'go' }, 'Play', icon('chevron'))),
			rows.map(([title, n]) => h('span', { class: 'mini-row' }, h('span', null, title), h('b', { class: 'num' }, num(n)))),
			meter('t-' + name, pct(progress)),
			h('span', { class: 'mini-foot' }, h('span', null, label), h('span', { class: 'num' }, value)));
		fill(card, pct(progress));
		return card;
	}

	function friendChip(f) {
		return h('button', { type: 'button', class: 'friend-chip', 'data-key': f.uuid, onclick: () => app.navigate({ screen: 'profile', id: f.uuid }) },
			avatar(f.pfp, null, presenceOf(f.state)),
			h('div', { class: 'main' }, h('div', { class: 'name' }, f.username), h('div', { class: 'state' }, f.label || f.state)), icon('chevron'));
	}

	function drawFriends(friends) {
		const list = (Array.isArray(friends.list) ? friends.list : []).slice(0, 5);
		patch(friendRows, list.length ? list.map(friendChip) : h('div', { class: 'muted', style: { padding: '8px 0' } }, 'No friends yet. Find some!'));
		return patch(part('friends', () => h('div', { class: 'card' })),
			cardTitle('usersFill', 't-friends', 'Friends', num(friends.online) + ' online'),
			friends.pending ? h('div', { class: 'banner', style: { marginBottom: '10px' } },
				icon('userPlus'), plural(friends.pending, 'friend request') + ' waiting',
				h('div', { class: 'actions' }, button('Review', () => app.navigate({ screen: 'friends' }), { kind: 'small primary pill' }))) : null,
			friendRows,
			list.length
				? button(friends.total > list.length ? 'See all ' + num(friends.total) + ' friends' : 'See Your Friends', () => app.navigate({ screen: 'friends' }), { kind: 'wide' })
				: button('Find Friends', () => app.navigate({ screen: 'friends', search: true }), { kind: 'wide', icon: 'search' }));
	}

	function drawXp(xp) {
		const toNext = xp.next_rank && xp.next;
		const width = toNext ? pct(xp.progress) : '100%';
		const card = patch(part('xp', () => h('div', { class: 'card' })),
			cardTitle('starFill', 't-xp', 'Experience', num(xp.total) + ' XP'),
			h('div', { class: 'xp-name' }, h('span', { 'aria-hidden': 'true' }, xp.icon || '⭐'), xp.rank || 'Rookie'),
			meter('t-xp', width),
			h('div', { class: 'mini-foot' },
				h('span', null, toNext ? num(Math.max(0, xp.next - xp.total)) + ' XP to ' + xp.next_rank : 'Top rank reached'),
				h('span', { class: 'num' }, toNext ? whole(xp.progress) : '100%')),
			Array.isArray(xp.breakdown) && xp.breakdown.length ? h('div', { class: 'xp-parts' }, xpBreakdown(xp.breakdown)) : null);
		fill(card, width);
		return card;
	}

	function drawHero(account) {
		const days = Number(account.days) || 0;
		return patch(part('hero', () => h('section', { class: 'home-hero wave-banner greeting' })),
			h('div', { class: 'hero-avatar' }, avatar(account.pfp, 'lg')),
			h('div', { class: 'hero-text' },
				h('h1', null, h('span', { class: 'name' }, 'Hey ' + (account.username || 'friend')), h('span', { class: 'wave', 'aria-hidden': 'true' }, '👋')),
				h('div', { class: 'sub' }, days < 1
					? 'Welcome to your very own Empanadas.io account!'
					: ["You've been an Empanada for ", h('b', null, num(days)), days === 1 ? ' day.' : ' days.'])),
			h('div', { class: 'hero-actions' },
				button('My Profile', () => app.navigate({ screen: 'profile' }), { icon: 'user' }),
				button('Find Friends', () => app.navigate({ screen: 'friends', search: true }), { icon: 'search' })));
	}

	function render(result) {
		if (!result || gone) return;
		if (!result.data) {
			if (!last) replace(inner, errorState(result, refresh));
			return;
		}
		last = result;
		const d = result.data;
		app.state.dashboard = d;
		app.setPendingFriends(d.friends && d.friends.pending);
		alerts.draw();

		if (!entered) {
			inner.classList.add('entering');
			entered = setTimeout(() => inner.classList.remove('entering'), 2000);
		}

		const account = d.account || {};
		const spin = d.spin || {};
		const flappy = d.flappy || {};
		const tower = d.tower || {};
		const goop = d.goop || {};

		const hero = drawHero(account);
		const verify = account.email_verified !== false ? null : part('verify', () => h('div', { class: 'banner warn' }, icon('mail'),
			'Verify your email address to unlock your bio, friend requests and more.',
			h('div', { class: 'actions' }, button('Verify', () => window.native.site.open('verifyEmail'), { kind: 'small' }))));
		const reward = d.daily ? part('daily', () => daily.el) : null;

		const tiles = [
			['Peppers', d.peppers, 'pepper', 't-peppers'],
			['Lifetime Spins', spin.lifetime, 'spin', 't-spin'],
			['Flappy Best', flappy.high, 'flappy', 't-flappy'],
			['Tower Best', tower.high, 'tower', 't-tower'],
			goopOpen(d) ? ["Goop's Galaxy Best", goop.high, 'goop', 't-goop'] : null,
			pumpkinSeason() ? ['Pumpkins 🎃', d.pumpkins, 'giftFill', 't-pumpkin'] : null
		].filter(Boolean).map(tile);
		tileRow.style.setProperty('--cols', String(tiles.length));
		tileRow.style.setProperty('--half', String(Math.ceil(tiles.length / 2)));
		patch(tileRow, tiles);

		const games = {
			spin: { rows: [['Manual spins', spin.lifetime], ['Prestige', spin.prestige], ['Ascensions', spin.ascends]], progress: spin.progress,
				label: 'Prestige ' + num(spin.prestige) + ' of 100', value: (Number(spin.progress) || 0).toFixed(1) + '% to Ascension' },
			flappy: { rows: [['Highest score', flappy.high], ['Most recent', flappy.recent], ['Rounds played', flappy.played]], progress: flappy.progress,
				label: 'Last round vs. your best', value: whole(flappy.progress) },
			tower: { rows: [['Tallest tower', tower.high], ['Most recent', tower.recent], ['Runs played', tower.played]], progress: tower.progress,
				label: 'Last tower vs. your best', value: whole(tower.progress) },
			goop: { rows: [['Highest score', goop.high], ['Furthest level', goop.furthest], ['Runs played', goop.played]], progress: goop.progress,
				label: 'Last run vs. your best', value: whole(goop.progress) }
		};
		patch(gameRow, openGames(d).map((name) => gameCard(name, games[name])));

		const chartCard = part('chart', () => h('div', { class: 'card' },
			cardTitle('chart', 't-chart', 'Spin Progress'),
			chart.el,
			h('div', { class: 'card-foot' }, h('span', { class: 'muted' }, 'Missing or overwrote your progress?'),
				button('Manage Game Data', () => app.navigate({ screen: 'savepoints' }), { kind: 'sky', icon: 'history' }))));
		const peppers = patch(part('peppers', () => h('div', { class: 'card peppers-card' })),
			symbolTile('pepper', 't-peppers', 'large'),
			h('div', null,
				h('div', { class: 'title' }, 'You have ' + plural(d.peppers, 'pepper')),
				h('div', { class: 'muted' }, "As you play games you'll earn peppers. Spend them in the games to unlock neat features.")));
		const friends = drawFriends(d.friends || {});
		const xp = drawXp(d.xp || {});
		if (!below.firstChild) {
			replace(below,
				gameRow,
				h('div', { class: 'grid two' }, h('div', { class: 'stack' }, chartCard, peppers), h('div', { class: 'stack' }, friends, xp)),
				part('footer', () => h('div', { class: 'home-footer wave-banner' },
					h('div', { class: 'name' }, 'Empanadas.io'),
					h('div', null, 'Made with ', icon('heartFill'), h('span', { class: 'sr-only' }, 'love'), ' by ', h('b', null, 'Zach')))));
		}

		patch(inner, staleBanner(result, refresh), alerts.el, hero, verify, reward, tileRow, below);
		if (d.daily) daily.update(d.daily, result.savedAt);
		chart.update(d.spin_history);
	}

	function refresh() {
		return load('dashboard', {}, render, { cached: false });
	}

	load('dashboard', {}, render);
	checkForNew(app);
	const off = app.on('dashboard', render);

	return {
		title: 'Home',
		refresh,
		destroy() {
			gone = true;
			clearTimeout(entered);
			off();
			alerts.destroy();
			for (const roll of rolls.values()) cancelAnimationFrame(roll.frame);
			daily.destroy();
			chart.destroy();
		}
	};
}
