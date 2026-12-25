
import { h, replace, button, icon, avatar } from '../dom.js';
import { num, short, plural, pumpkinSeason, GAMES, openGames, goopOpen } from '../format.js';
import { load, staleBanner, errorState, skeleton, skeletonCards } from '../data.js';
import { cardTitle, gameArt, numberTile, presenceOf, symbolTile, xpBreakdown } from '../components.js';
import { spinChart } from '../chart.js';
import { checkForNew } from './updates.js';
import { dailyCard } from '../daily.js';
import { alertBanners } from '../alerts.js';

const pct = (value) => Math.max(0, Math.min(100, Number(value) || 0)) + '%';
const tileGrid = (tiles) => {
	const grid = h('div', { class: 'grid tiles home-tiles' }, tiles);
	grid.style.setProperty('--cols', String(tiles.length));
	grid.style.setProperty('--half', String(Math.ceil(tiles.length / 2)));
	return grid;
};
const calm = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;

export function mount(container, { app }) {
	const inner = h('div', { class: 'content-inner home' });
	replace(container, inner);
	replace(inner, skeleton(2, 26), h('div', { style: { height: '20px' } }), skeletonCards(3, 90));

	let chart = null;
	let last = null;
	let shown = false;
	let counting = [];
	let gone = false;
	const alerts = alertBanners(app, 'home');

	// One card while Home is up, so the countdown and a claim under way survive refreshes.
	const daily = dailyCard({
		toast: (message, kind) => app.toast(message, kind),
		stale: () => { if (!gone) refresh(); },
		async claim() {
			const result = await window.native.data.act('claimDaily', {});
			if (result && result.ok && result.data && !gone) {
				if (app.state.dashboard && Number.isFinite(result.data.peppers)) app.state.dashboard.peppers = result.data.peppers;
				setTimeout(() => { if (!gone) refresh(); }, 2500);
			}
			return result;
		}
	});

	function partsOf(xp) {
		return Array.isArray(xp.breakdown) && xp.breakdown.length ? xpBreakdown(xp.breakdown) : null;
	}

	function countUp(el, value) {
		const target = Number(value);
		if (!el || !Number.isFinite(target) || target === 0 || calm()) return;
		const started = performance.now();
		const duration = 900 + Math.min(500, Math.log10(Math.abs(target) + 1) * 90);
		const frame = (now) => {
			const t = Math.min(1, (now - started) / duration);
			const eased = 1 - Math.pow(1 - t, 4);
			el.textContent = short(t < 1 ? Math.round(target * eased) : target);
			if (t < 1) counting.push(requestAnimationFrame(frame));
		};
		el.textContent = short(0);
		counting.push(requestAnimationFrame(frame));
	}

	function render(result) {
		if (!result || gone) return;
		if (!result.data) {
			if (!last) replace(inner, errorState(result, refresh));
			return;
		}
		last = result;
		counting.forEach(cancelAnimationFrame);
		counting = [];
		const d = result.data;
		app.state.dashboard = d;
		app.setPendingFriends(d.friends && d.friends.pending);
		alerts.draw();

		const account = d.account || {};
		const xp = d.xp || {};
		const spin = d.spin || {};
		const flappy = d.flappy || {};
		const tower = d.tower || {};
		const goop = d.goop || {};
		const friends = d.friends || { list: [] };

		// The first draw rises in card by card; later refreshes just swap numbers.
		const entering = !shown;
		shown = true;
		inner.classList.toggle('entering', entering);
		let order = 0;
		const rise = (el) => {
			if (el) {
				el.classList.add('rise');
				el.style.setProperty('--i', String(order++));
			}
			return el;
		};

		const tileDefs = [
			['Peppers', d.peppers, 'pepper', 't-peppers'],
			['Lifetime Spins', spin.lifetime, 'spin', 't-spin'],
			['Flappy Best', flappy.high, 'flappy', 't-flappy'],
			['Tower Best', tower.high, 'tower', 't-tower']
		];
		if (goopOpen(d)) tileDefs.push(["Goop's Galaxy Best", goop.high, 'goop', 't-goop']);
		if (pumpkinSeason()) tileDefs.push(['Pumpkins 🎃', d.pumpkins, 'giftFill', 't-pumpkin']);
		const tiles = tileDefs.map(([label, value, symbol, tint]) => {
			const t = numberTile(label, value, symbol, tint);
			if (entering) countUp(t.querySelector('.value'), value);
			return t;
		});

		const whole = (value) => Math.round(Number(value) || 0) + '%';
		const gameCards = {
			spin: { rows: [['Manual spins', spin.lifetime], ['Prestige', spin.prestige], ['Ascensions', spin.ascends]], progress: spin.progress,
				label: 'Prestige ' + num(spin.prestige) + ' of 100', value: (Number(spin.progress) || 0).toFixed(1) + '% to Ascension' },
			flappy: { rows: [['Highest score', flappy.high], ['Most recent', flappy.recent], ['Rounds played', flappy.played]], progress: flappy.progress,
				label: 'Last round vs. your best', value: whole(flappy.progress) },
			tower: { rows: [['Tallest tower', tower.high], ['Most recent', tower.recent], ['Runs played', tower.played]], progress: tower.progress,
				label: 'Last tower vs. your best', value: whole(tower.progress) },
			goop: { rows: [['Highest score', goop.high], ['Furthest level', goop.furthest], ['Runs played', goop.played]], progress: goop.progress,
				label: 'Last run vs. your best', value: whole(goop.progress) }
		};

		const miniGames = h('div', { class: 'home-games' }, openGames(d).map((name) => {
			const g = gameCards[name];
			return rise(h('button', { type: 'button', class: 'card mini-game t-' + name, title: 'Play ' + GAMES[name].full, onclick: () => app.play(name) },
				h('span', { class: 'mini-head' }, gameArt(name), h('span', { class: 'name' }, GAMES[name].name), h('span', { class: 'go' }, 'Play', icon('chevron'))),
				g.rows.map(([label, value]) => h('span', { class: 'mini-row' }, h('span', null, label), h('b', { class: 'num' }, num(value)))),
				h('span', { class: 'meter t-' + name }, h('span', { style: { width: pct(g.progress) } })),
				h('span', { class: 'mini-foot' }, h('span', null, g.label), h('span', { class: 'num' }, g.value))));
		}));

		if (chart) chart.destroy();
		chart = spinChart(d.spin_history || []);
		const chartCard = h('div', { class: 'card' },
			cardTitle('chart', 't-chart', 'Spin Progress'),
			chart.el,
			h('div', { class: 'card-foot' }, h('span', { class: 'muted' }, 'Missing or overwrote your progress?'),
				button('Manage Game Data', () => app.navigate({ screen: 'savepoints' }), { kind: 'sky', icon: 'history' })));

		const partsHost = h('div', { class: 'xp-parts' }, partsOf(xp));

		const toNext = xp.next_rank && xp.next;
		const xpCard = h('div', { class: 'card' },
			cardTitle('starFill', 't-xp', 'Experience', num(xp.total) + ' XP'),
			h('div', { class: 'xp-name' }, h('span', { 'aria-hidden': 'true' }, xp.icon || '⭐'), xp.rank || 'Rookie'),
			h('div', { class: 'meter t-xp' }, h('span', { style: { width: toNext ? pct(xp.progress) : '100%' } })),
			h('div', { class: 'mini-foot' },
				h('span', null, toNext ? num(Math.max(0, xp.next - xp.total)) + ' XP to ' + xp.next_rank : 'Top rank reached'),
				h('span', { class: 'num' }, toNext ? whole(xp.progress) : '100%')),
			partsHost);

		const list = (Array.isArray(friends.list) ? friends.list : []).slice(0, 5);
		const friendsCard = h('div', { class: 'card' },
			cardTitle('usersFill', 't-friends', 'Friends', num(friends.online) + ' online'),
			friends.pending ? h('div', { class: 'banner', style: { marginBottom: '10px' } },
				icon('userPlus'), plural(friends.pending, 'friend request') + ' waiting',
				h('div', { class: 'actions' }, button('Review', () => app.navigate({ screen: 'friends' }), { kind: 'small primary pill' }))) : null,
			list.length
				? h('div', null, list.map((f) => {
					const chip = h('button', { type: 'button', class: 'friend-chip' },
						avatar(f.pfp, null, presenceOf(f.state)),
						h('div', { class: 'main' }, h('div', { class: 'name' }, f.username), h('div', { class: 'state' }, f.label || f.state)), icon('chevron'));
					chip.addEventListener('click', () => app.navigate({ screen: 'profile', id: f.uuid }));
					return chip;
				}))
				: h('div', { class: 'muted', style: { padding: '8px 0' } }, 'No friends yet. Find some!'),
			list.length
				? button(friends.total > list.length ? 'See all ' + num(friends.total) + ' friends' : 'See Your Friends', () => app.navigate({ screen: 'friends' }), { kind: 'wide' })
				: button('Find Friends', () => app.navigate({ screen: 'friends', search: true }), { kind: 'wide', icon: 'search' }));

		const peppersCard = h('div', { class: 'card peppers-card' },
			symbolTile('pepper', 't-peppers', 'large'),
			h('div', null,
				h('div', { class: 'title' }, 'You have ' + plural(d.peppers, 'pepper')),
				h('div', { class: 'muted' }, "As you play games you'll earn peppers. Spend them in the games to unlock neat features.")));

		const days = Number(account.days) || 0;
		const hero = h('section', { class: 'home-hero wave-banner greeting' },
			h('div', { class: 'hero-avatar' }, avatar(account.pfp, 'lg')),
			h('div', { class: 'hero-text' },
				h('h1', null, h('span', { class: 'name' }, 'Hey ' + (account.username || 'friend')), h('span', { class: 'wave', 'aria-hidden': 'true' }, '👋')),
				h('div', { class: 'sub' }, days < 1
					? 'Welcome to your very own Empanadas.io account!'
					: ["You've been an Empanada for ", h('b', null, num(days)), days === 1 ? ' day.' : ' days.'])),
			h('div', { class: 'hero-actions' },
				button('My Profile', () => app.navigate({ screen: 'profile' }), { icon: 'user' }),
				button('Find Friends', () => app.navigate({ screen: 'friends', search: true }), { icon: 'search' })));

		const footer = h('div', { class: 'home-footer wave-banner' },
			h('div', { class: 'name' }, 'Empanadas.io'),
			h('div', null, 'Made with ', icon('heartFill'), h('span', { class: 'sr-only' }, 'love'), ' by ', h('b', null, 'Zach')));

		replace(inner,
			staleBanner(result, refresh),
			alerts.el,
			rise(hero),
			account.email_verified === false ? rise(h('div', { class: 'banner warn' }, icon('mail'),
				'Verify your email address to unlock your bio, friend requests and more.',
				h('div', { class: 'actions' }, button('Verify', () => window.native.site.open('verifyEmail'), { kind: 'small' })))) : null,
			d.daily ? rise(daily.el) : null,
			tileGrid(tiles.map(rise)),
			h('div', { class: 'stack' },
				miniGames,
				h('div', { class: 'grid two' },
					h('div', { class: 'stack' }, rise(chartCard), rise(peppersCard)),
					h('div', { class: 'stack' }, rise(friendsCard), rise(xpCard))),
				rise(footer)));
		if (d.daily) daily.update(d.daily, result.savedAt);
		if (chart) requestAnimationFrame(() => chart.update(d.spin_history || []));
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
			off();
			alerts.destroy();
			counting.forEach(cancelAnimationFrame);
			daily.destroy();
			if (chart) chart.destroy();
		}
	};
}
