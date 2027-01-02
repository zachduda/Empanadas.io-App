
import { h, icon, iconButton, avatar, replace, patch, clear, button, addToast } from './dom.js';
import { GAMES, openGames, num, short, ago, plural, pumpkinSeason } from './format.js';
import { gameArt, presenceOf } from './components.js';
import { createBanners } from './banners.js';
import { createGifts } from './gifts.js';
import { get } from './data.js';
import * as welcome from './screens/welcome.js';
import * as home from './screens/home.js';
import * as games from './screens/games.js';
import * as leaderboard from './screens/leaderboard.js';
import * as friends from './screens/friends.js';
import * as profile from './screens/profile.js';
import * as settings from './screens/settings.js';
import * as updates from './screens/updates.js';
import * as feedback from './screens/feedback.js';
import * as savepoints from './screens/savepoints.js';
import * as messages from './screens/messages.js';
import { markExistingInstall, needsAboutMessages, openAboutMessages } from './aboutmessages.js';

const native = window.native;

const SCREENS = { home, games, leaderboard, friends, messages, profile, settings, updates, feedback, savepoints };

// In the Go menu's order (⌘1 to ⌘6); Your account, at the bottom, is Settings.
const SECTIONS = [
	{ screen: 'home', label: 'Home', icon: 'homeFill' },
	{ screen: 'games', label: 'Games', icon: 'gamesFill' },
	{ screen: 'leaderboard', label: 'Leaderboards', icon: 'trophyFill' },
	{ screen: 'friends', label: 'Friends', icon: 'usersFill' },
	{ screen: 'messages', label: 'Messages', icon: 'messageFill' },
	{ screen: 'profile', label: 'My Profile', icon: 'userFill' }
];

// App Settings is the app's part of Settings now (empanadas-io://appsettings and older apps' menu item).
const ALIASES = { appsettings: { screen: 'settings', section: 'app' } };

const $ = (id) => document.getElementById(id);

const state = {
	info: null,
	session: { signedIn: false },
	games: null,
	game: null,
	dashboard: null,
	route: { screen: 'home' },
	stack: [],
	current: null,
	pendingFriends: 0,
	unreadMessages: 0,
	panel: null,
	hasNewUpdates: false,
	signin: null,
	fullscreen: false,
	refreshing: false
};

const listeners = new Map();

let closeConfirm = null;

// Tab, clicks and screen readers stay in the dialog while one is up.
function holdBehindModal() {
	$('app').inert = !!$('modal-root').firstChild;
}

// Cancels the dialog that is up. False when it can't be (a restore under way).
function dismissModal() {
	const root = $('modal-root');
	if (closeConfirm) closeConfirm();
	const cancel = root.querySelector('.modal .actions .btn, .status-sheet-bar .btn.primary, .dm-viewer-close');
	if (cancel) cancel.click();
	return !root.querySelector('.modal');
}

const sameRoute = (a, b) => a.screen === b.screen && String(a.id || '').toLowerCase() === String(b.id || '').toLowerCase();

// Back returns to where the screen was scrolled to, once enough of it is drawn again. Not over the player's own scrolling.
function returnTo(top) {
	if (!top) return;
	const content = $('content');
	const screen = state.current;
	const moves = ['wheel', 'pointerdown', 'keydown'];
	const stop = () => {
		drawn.disconnect();
		clearTimeout(timer);
		for (const move of moves) content.removeEventListener(move, stop);
	};
	const go = () => {
		if (state.current !== screen) { stop(); return; }
		if (content.scrollHeight - content.clientHeight < top) return;
		content.scrollTop = top;
		stop();
	};
	const drawn = new MutationObserver(go);
	const timer = setTimeout(stop, 3000);
	drawn.observe(content, { childList: true, subtree: true });
	for (const move of moves) content.addEventListener(move, stop, { passive: true });
	go();
}

export const app = {
	state,

	// A sidebar section starts afresh; anything else is pushed on top and Back returns to it.
	navigate(route, { replaceTop = false } = {}) {
		if (route && ALIASES[route.screen]) route = Object.assign({}, route, ALIASES[route.screen]);
		if (!route || !SCREENS[route.screen]) return;
		if (route.screen === 'messages') {
			openMessages(route);
			return;
		}
		closeMessages();
		const isSection = SECTIONS.some((s) => s.screen === route.screen) && !route.id;
		if (isSection || route.screen === 'settings') {
			state.stack = [];
		} else if (!replaceTop && !sameRoute(route, state.route)) {
			state.stack.push(Object.assign({}, state.route, { scrollTop: $('content').scrollTop }));
		}
		show(route);
	},

	back() {
		if (state.game && !state.game.hidden) {
			native.games.close();
			return;
		}
		if (state.panel) {
			closeMessages();
			return;
		}
		const previous = state.stack.pop();
		if (!previous) return;
		show(previous);
		returnTo(previous.scrollTop);
	},

	play(name, query) {
		return native.games.play(name, query).then((result) => {
			if (result && !result.ok && result.error) app.toast(result.error.message, 'error');
			return result;
		}, () => {
			app.toast("The game couldn't be started. Try again.", 'error');
			return { ok: false };
		});
	},

	toast(message, kind, { timeout } = {}) {
		addToast($('toasts'), message, kind, timeout);
	},

	// Resolves true/false, or the typed text when `input` is given. `other` adds a second choice resolving 'other' (red with `otherDanger`).
	confirm({ title, message, body = null, confirm = 'OK', cancel = 'Cancel', danger = false, input = null, other = null, otherDanger = false }) {
		return new Promise((resolve) => {
			const root = $('modal-root');
			const dismissed = input ? null : false;
			let field = null;
			// One at a time: a second dialog answers the first as Cancel would.
			if (closeConfirm) closeConfirm();
			const returnFocus = document.activeElement;
			const close = (value) => {
				document.removeEventListener('keydown', onKey, true);
				closeConfirm = null;
				clear(root);
				holdBehindModal();
				if (returnFocus && returnFocus.isConnected) returnFocus.focus({ preventScroll: true });
				resolve(value);
			};
			closeConfirm = () => close(dismissed);
			const ok = button(confirm, () => close(input ? field.value : true), { kind: danger ? 'danger solid' : 'primary' });
			if (input) {
				field = h('input', { class: 'field', type: input.type === 'password' ? 'password' : 'text', inputmode: input.inputmode || null, placeholder: input.placeholder || '', 'aria-label': input.label || input.placeholder || title, autocomplete: 'off', spellcheck: 'false' });
				if (input.match) {
					ok.disabled = true;
					field.addEventListener('input', () => { ok.disabled = field.value !== input.match; });
				}
			}
			const onKey = (e) => {
				// Only this dialog: not what is behind it too.
				if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); close(dismissed); }
				// Enter from a text box confirms; on a button it is that button's.
				if (e.key === 'Enter' && !e.isComposing && !ok.disabled && e.target.matches('input:not([type=checkbox], [type=search])')) { e.preventDefault(); ok.click(); }
			};
			document.addEventListener('keydown', onKey, true);
			const no = cancel ? button(cancel, () => close(dismissed)) : null;
			const backdrop = h('div', { class: 'modal-backdrop' },
				h('div', { class: 'modal' + (body ? ' wide' : ''), role: 'dialog', 'aria-modal': 'true', 'aria-label': title, 'aria-describedby': message ? 'modal-message' : null },
					h('h2', null, title),
					message ? h('p', { id: 'modal-message' }, message) : null,
					body,
					field,
					h('div', { class: 'actions' }, no,
						other ? button(other, () => close('other'), otherDanger ? { kind: 'danger solid' } : {}) : null, ok)));
			backdrop.addEventListener('mousedown', (e) => { if (e.target === backdrop) close(dismissed); });
			replace(root, backdrop);
			holdBehindModal();
			(field || (danger && no) || ok).focus();
		});
	},

	// Forgetting this computer also deletes its message key: messages sent after can't be read here, and a new key can't read what came before.
	async signOut() {
		const sure = await app.confirm({ title: 'Sign out of Empanadas.io?',
			message: 'Your games stay downloaded on this computer. On a computer others use, Sign Out and Forget also stops it reading encrypted messages sent after you sign out.',
			confirm: 'Sign Out', danger: true, other: 'Sign Out and Forget' });
		if (sure === 'other') await native.data.act('forgetMessageKey', {}).catch(() => null);
		if (sure) await native.session.signOut();
		return !!sure;
	},

	async contextMenu(items, run) {
		// Opened with the keyboard, it goes by what has the focus and not the pointer.
		const el = byKeys && document.activeElement !== document.body ? document.activeElement : null;
		const box = el && (el.querySelector('.dm-bubble') || el).getBoundingClientRect();
		const id = await native.menu.popup(items, box ? { x: box.left, y: box.bottom + 4 } : null);
		if (id !== null && id !== undefined) run(id);
	},

	setTitle(text) {
		state.title = text || '';
		drawTitlebar();
	},

	setPendingFriends(count) {
		state.pendingFriends = Math.max(0, Number(count) || 0);
		drawSidebar();
		drawTitlebar();
	},

	setUnreadMessages(count) {
		const n = Math.max(0, Number(count) || 0);
		if (n === state.unreadMessages) return;
		const more = n > state.unreadMessages;
		state.unreadMessages = n;
		drawSidebar();
		const badge = more && document.querySelector('.nav-item .count.unread');
		if (badge) badge.classList.add('bump');
	},

	setDaily(daily, peppers) {
		if (!state.dashboard) return;
		if (daily) state.dashboard.daily = daily;
		if (Number.isFinite(peppers)) state.dashboard.peppers = peppers;
		drawSidebar();
	},

	// A dashboard just asked for: what it has from Jeff is offered.
	offerGifts(result) {
		if (gifts && result && result.ok && result.fresh && result.data) gifts.offer(result.data.rewards);
	},

	setHasNewUpdates(value) {
		state.hasNewUpdates = !!value;
		drawTitlebar();
	},

	on(event, fn) {
		if (!listeners.has(event)) listeners.set(event, new Set());
		listeners.get(event).add(fn);
		return () => listeners.get(event).delete(fn);
	},

	emit(event, payload) {
		for (const fn of listeners.get(event) || []) {
			try { fn(payload); } catch (err) { console.error(err); }
		}
	}
};

function show(route) {
	const content = $('content');
	if (state.current && state.current.destroy) {
		try { state.current.destroy(); } catch (err) { console.error(err); }
	}
	state.route = route;
	state.title = '';
	clear(content);
	content.scrollTop = 0;
	content.classList.remove('screen-in');
	void content.offsetWidth;
	content.classList.add('screen-in');
	const screen = SCREENS[route.screen];
	state.current = screen.mount(content, { params: route, app }) || null;
	if (state.current && state.current.title) state.title = state.current.title;
	drawSidebar();
	drawTitlebar();
	content.focus({ preventScroll: true });
}

// The title bar's arrow turns until the answer is in, for one turn at least.
async function refreshScreen() {
	if ($('modal-root').firstChild) return;
	const screen = state.panel && state.panel.screen ? state.panel.screen : state.current;
	let work = null;
	if (screen && screen.refresh) work = screen.refresh();
	else if (state.session.signedIn) show(state.route);
	if (state.refreshing) return;
	state.refreshing = true;
	drawTitlebar();
	await Promise.allSettled([work, new Promise((resolve) => setTimeout(resolve, 900))]);
	state.refreshing = false;
	drawTitlebar();
}

function openMessages(route) {
	if (state.panel && state.panel.closing) finishClose(state.panel);
	if (state.panel) {
		if (route.id) state.panel.screen.openConversation(route.id);
		return;
	}
	const body = h('div', { class: 'dm-sheet', role: 'dialog', 'aria-label': 'Messages', tabindex: '-1' });
	const layer = h('div', { class: 'dm-layer' }, body);
	layer.addEventListener('mousedown', (e) => { if (e.target === layer) closeMessages(); });
	const panel = { layer, body, screen: null, closing: false, returnFocus: document.activeElement };
	state.panel = panel;
	document.getElementById('app').appendChild(layer);
	$('content').classList.add('behind-panel');
	// The sidebar and title bar stay in reach.
	$('content').inert = true;
	panel.screen = messages.mount(body, { params: route, app, onClose: () => closeMessages() });
	if (!body.contains(document.activeElement)) body.focus({ preventScroll: true });
	drawSidebar();
	drawTitlebar();
}

function closeMessages(instant = false) {
	const panel = state.panel;
	if (!panel || panel.closing) {
		if (panel && instant) finishClose(panel);
		return;
	}
	panel.closing = true;
	$('content').classList.remove('behind-panel');
	$('content').inert = false;
	try { panel.screen.destroy(); } catch (err) { console.error(err); }
	drawSidebar();
	drawTitlebar();
	if (instant || getComputedStyle(panel.body).animationName === 'none') {
		finishClose(panel);
		return;
	}
	panel.layer.classList.add('closing');
	panel.body.addEventListener('animationend', (e) => { if (e.target === panel.body) finishClose(panel); });
	setTimeout(() => finishClose(panel), 400);
}

function finishClose(panel) {
	const at = document.activeElement;
	const held = !at || at === document.body || panel.layer.contains(at);
	if (panel.layer.parentNode) panel.layer.remove();
	if (state.panel !== panel) return;
	state.panel = null;
	// Not from what the player has moved on to since.
	if (!held) return;
	// The sidebar redraws while Messages is up, so its button may be a new one.
	const back = panel.returnFocus && panel.returnFocus !== document.body && panel.returnFocus.isConnected ? panel.returnFocus : $('sidebar').querySelector('[data-key="messages"]');
	(back || $('content')).focus({ preventScroll: true });
}

function ownId() {
	const account = state.dashboard && state.dashboard.account;
	return account && account.uuid ? String(account.uuid).toLowerCase() : null;
}

// Someone else's profile belongs to wherever it was opened from; a friend in the sidebar is selected itself (drawSidebar).
function sectionOf(route) {
	if (route.screen === 'profile' && (!route.id || String(route.id).toLowerCase() === ownId())) return 'profile';
	if (route.screen === 'profile') {
		const below = state.stack.length ? state.stack[0] : null;
		return below && below.screen !== 'profile' ? sectionOf(below) : 'friends';
	}
	if (route.screen === 'messages') return 'messages';
	if (SECTIONS.some((s) => s.screen === route.screen)) return route.screen;
	if (route.screen === 'settings' || route.screen === 'savepoints') return 'settings';
	const below = state.stack.length ? state.stack[0] : null;
	return below ? sectionOf(below) : null;
}

let banners = null;
let gifts = null;
let byKeys = false;
document.addEventListener('keydown', () => { byKeys = true; }, true);
document.addEventListener('pointerdown', () => { byKeys = false; }, true);

// The sidebar is symbols only then (app.css).
const narrow = window.matchMedia('(max-width: 760px)');

// Kept between redraws so it slides rather than jumps.
const navIndicator = h('span', { class: 'nav-indicator', 'aria-hidden': 'true' });

function navLabel(text, aside) {
	return h('div', { class: 'nav-section' }, h('span', null, text), aside ? h('span', { class: 'aside' }, aside) : null);
}

// Only who is online under Online Now; without anyone, the most recently active.
function sidebarFriends(friends) {
	const all = friends && Array.isArray(friends.list) ? friends.list : [];
	const online = all.filter((f) => f.state === 'online');
	return (online.length ? online : all).slice(0, 3);
}

function navFriends(friends, selected) {
	const list = sidebarFriends(friends);
	const online = list.length && list[0].state === 'online' ? Math.max(list.length, Number(friends.online) || 0) : 0;
	if (!list.length) {
		const find = h('button', { type: 'button', class: 'nav-friend empty' }, h('span', { class: 'nav-ic' }, icon('userPlus')), h('span', null, 'Find friends to play with'));
		find.addEventListener('click', () => app.navigate({ screen: 'friends', search: true }));
		return h('div', { class: 'nav-block nav-friends' }, navLabel('Friends'), find);
	}
	return h('div', { class: 'nav-block nav-friends' },
		navLabel(online ? 'Online Now' : 'Recently Active', online ? h('span', { class: 'live' }, h('span', { class: 'live-dot' }), num(online)) : null),
		list.map((f) => {
			const on = selected && String(f.uuid).toLowerCase() === selected;
			const row = h('button', { type: 'button', class: 'nav-friend', 'data-key': f.uuid, title: 'View ' + f.username + "'s profile", 'aria-current': on ? 'page' : null },
				avatar(f.pfp, 'sm', presenceOf(f.state)),
				h('span', { class: 'who' }, h('span', { class: 'name' }, f.username), h('span', { class: 'state' }, f.label || f.state)));
			row.addEventListener('click', () => app.navigate({ screen: 'profile', id: f.uuid }));
			return row;
		}));
}

function navRecent() {
	const history = (state.games && state.games.history) || {};
	const order = openGames(state.dashboard).sort((a, b) => (history[b] || 0) - (history[a] || 0));
	if (!order.some((n) => history[n])) return null;
	return h('div', { class: 'nav-block nav-recent' },
		navLabel('Jump Back In'),
		h('div', { class: 'nav-games' }, order.map((name) => {
			const b = h('button', { type: 'button', class: 'nav-game', 'data-key': name, title: 'Play ' + GAMES[name].full + (history[name] ? ' (played ' + ago(history[name]) + ')' : '') },
				gameArt(name), h('span', null, GAMES[name].name));
			b.addEventListener('click', () => app.play(name));
			return b;
		})));
}

// Only while there is something to claim; the streak and countdown are on Home.
function navDaily(daily) {
	if (!daily || daily.claimed) return null;
	const b = h('button', { type: 'button', class: 'nav-daily ready', 'data-key': 'daily', title: 'Claim it on Home' },
		h('span', { class: 'nav-ic' }, icon('giftFill')),
		h('span', { class: 'who' }, h('span', { class: 'name' }, 'Daily Reward Ready'),
			h('span', { class: 'sub' }, 'Day ' + num(daily.day) + ' · +' + short(daily.reward) + ' peppers')));
	b.addEventListener('click', () => app.navigate({ screen: 'home' }));
	return b;
}

function navWallet(d) {
	const chip = (iconName, value, title, cls) => h('span', { class: 'nav-chip ' + cls, title }, iconName ? icon(iconName) : h('span', { 'aria-hidden': 'true' }, '🎃'), short(value));
	return [
		chip('pepper', d.peppers, num(d.peppers) + ' peppers', 'pepper'),
		pumpkinSeason() ? chip(null, d.pumpkins, num(d.pumpkins) + ' pumpkins', 'pumpkin') : null
	];
}

function drawSidebar() {
	const nav = $('sidebar');
	const d = state.dashboard;
	const route = state.route;
	const open = state.panel && !state.panel.closing;
	const viewing = !open && route.screen === 'profile' && route.id ? String(route.id).toLowerCase() : null;
	const friendList = sidebarFriends(d && d.friends);
	const friendSelected = viewing && friendList.some((f) => String(f.uuid).toLowerCase() === viewing);
	const current = open ? 'messages' : friendSelected ? 'friend:' + viewing : sectionOf(route);
	const symbols = narrow.matches;
	const item = (section) => {
		const waiting = section.screen === 'friends' ? state.pendingFriends : section.screen === 'messages' ? state.unreadMessages : 0;
		const b = h('button', {
			type: 'button',
			class: 'nav-item',
			'data-screen': section.screen,
			'data-key': section.screen,
			'data-same': [section.screen, current === section.screen, waiting, symbols].join(' '),
			title: symbols ? section.label : null,
			'aria-current': current === section.screen ? 'page' : null
		}, h('span', { class: 'nav-ic' }, icon(section.icon)), h('span', null, section.label),
		waiting && section.screen === 'friends' ? h('span', { class: 'count', title: plural(waiting, 'friend request') }, String(waiting)) : null,
		waiting && section.screen === 'messages' ? h('span', { class: 'count unread', title: num(waiting) + ' unread' }, waiting > 99 ? '99+' : String(waiting)) : null);
		b.addEventListener('click', () => app.navigate({ screen: section.screen }));
		return b;
	};

	const account = d && d.account;
	const xp = (d && d.xp) || {};
	const name = (account && account.username) || state.session.username || 'You';
	const rank = xp.rank ? (xp.icon ? xp.icon + ' ' : '') + xp.rank : 'Settings';
	const who = h('button', { type: 'button', class: 'nav-account', 'data-key': 'account', title: 'Settings', 'aria-current': current === 'settings' ? 'page' : null },
		avatar(account && account.pfp, 'md'),
		h('span', { class: 'who' },
			h('div', { class: 'name' }, name),
			h('div', { class: 'sub' }, !navigator.onLine ? 'Offline' : d ? navWallet(d) : rank),
			xp.rank ? h('div', { class: 'meter gold', title: rank + ' · ' + num(xp.total) + ' XP' + (xp.next_rank ? ', ' + num(Math.max(0, (xp.next || 0) - (xp.total || 0))) + ' to ' + xp.next_rank : '') },
				h('span', { style: { width: Math.max(0, Math.min(100, Number(xp.progress) || 0)) + '%' } })) : null),
		h('span', { class: 'gear' }, icon('settings')));
	who.addEventListener('click', () => app.navigate({ screen: 'settings' }));

	const parts = SECTIONS.map(item);
	if (d) parts.push(navFriends(d.friends || {}, friendSelected ? viewing : null));
	parts.push(navRecent(), h('div', { class: 'nav-spacer' }));
	if (d) parts.push(navDaily(d.daily));
	parts.push(who);

	patch(nav, navIndicator, parts);
	const active = nav.querySelector('.nav-item[aria-current], .nav-friend[aria-current]');

	const previous = nav.dataset.current || '';
	nav.dataset.current = current || '';
	if (!active || !active.offsetParent) {
		navIndicator.classList.remove('shown');
		return;
	}
	const place = () => {
		navIndicator.style.transform = 'translateY(' + active.offsetTop + 'px)';
		navIndicator.style.height = active.offsetHeight + 'px';
	};
	if (!navIndicator.classList.contains('shown')) {
		navIndicator.classList.add('instant');
		place();
		void navIndicator.offsetWidth;
		navIndicator.classList.remove('instant');
		navIndicator.classList.add('shown');
	} else {
		place();
	}
	if (previous !== nav.dataset.current && !friendSelected) {
		active.classList.add('just-selected');
		setTimeout(() => active.classList.remove('just-selected'), 500);
	}
}

// Shown once the screen's own heading has scrolled out of view.
let headingFrame = 0;
function syncHeading() {
	if (headingFrame) return;
	headingFrame = requestAnimationFrame(() => {
		headingFrame = 0;
		const root = $('app');
		const content = $('content');
		const heading = !(state.panel && !state.panel.closing) && !root.classList.contains('playing')
			? content.querySelector('.page-head h1, .home-hero h1, .profile-head h1') : null;
		root.classList.toggle('has-heading', !!heading);
		root.classList.toggle('scrolled', !!heading && heading.getBoundingClientRect().bottom < content.getBoundingClientRect().top + 4);
	});
}

const shortcut = (key) => (state.info && state.info.isMac ? '⌘' : 'Ctrl+') + key;

function drawTitlebar() {
	const lead = $('titlebar-lead');
	const title = $('titlebar-title');
	const trail = $('titlebar-trail');
	const root = $('app');

	if (!state.session.signedIn) {
		root.classList.remove('playing');
		patch(lead);
		patch(title);
		patch(trail);
		return;
	}

	const g = state.game;
	if (g && !g.hidden) {
		root.classList.add('playing');
		patch(lead, button('Home', () => native.games.close(), { kind: 'quiet small', icon: 'back', title: 'Close the game and go back (' + shortcut('W') + ')' }));
		patch(title, g.loading ? h('span', { class: 'row-flex', style: { justifyContent: 'center' } }, h('span', { class: 'spinner' }), 'Loading ' + g.title + '…') : (GAMES[g.name] ? GAMES[g.name].full : g.title));
		// The window's enter and leave events redraw this; on a Mac the change isn't done when the call returns.
		const full = g.fullscreen || state.fullscreen;
		patch(trail, iconButton(full ? 'exitFullscreen' : 'fullscreen', full ? 'Exit Full Screen' : 'Full Screen', () => native.window.toggleFullscreen()));
		return;
	}

	root.classList.remove('playing');
	$('content').setAttribute('aria-label', state.title || 'Empanadas.io');
	const inMessages = state.panel && !state.panel.closing;
	patch(lead, state.stack.length && !inMessages ? iconButton('back', 'Back', () => app.back(), { title: 'Back (' + shortcut('[') + ')' }) : null);
	patch(title, inMessages ? 'Messages' : state.title || '');
	syncHeading();

	const bell = iconButton('bell', state.hasNewUpdates ? 'Updates, something new' : 'Updates', () => app.navigate({ screen: 'updates' }), { title: 'Updates' });
	if (state.hasNewUpdates) bell.appendChild(h('span', { class: 'dot' }));
	patch(trail,
		g && g.hidden ? button('Return to ' + g.title, () => native.games.show(), { kind: 'primary small', icon: 'play' }) : null,
		iconButton('refresh', 'Refresh', () => refreshScreen(), { class: state.refreshing ? 'spinning' : '', title: 'Refresh (' + shortcut('R') + ')' }),
		bell);
}

function applyWindow(w) {
	if (!w) return;
	const root = $('app');
	if ('fullscreen' in w) {
		state.fullscreen = !!w.fullscreen;
		root.classList.toggle('fullscreen', state.fullscreen);
		if (!state.fullscreen) root.classList.remove('bar-revealed');
		drawTitlebar();
	}
	if ('barRevealed' in w) root.classList.toggle('bar-revealed', !!w.barRevealed && state.fullscreen);
}

function applySession(session) {
	const was = state.session.signedIn;
	state.session = Object.assign({}, state.session, session);
	const root = $('app');
	root.classList.toggle('signed-out', !state.session.signedIn);
	if (!state.session.signedIn) {
		if (was) dismissModal();
		messages.forgetKept();
		profile.forgetProfiles();
		feedback.forgetDraft();
		state.stack = [];
		state.dashboard = null;
		state.pendingFriends = 0;
		state.unreadMessages = 0;
		closeMessages(true);
		if (banners) banners.clear();
		if (gifts) gifts.forget();
		if (state.current && state.current.destroy) state.current.destroy();
		state.current = welcome.mount($('content'), { app, session: state.session, signin: state.signin, onStart: () => { state.signin = null; } });
		drawTitlebar();
		return;
	}
	state.signin = null;
	if (!was || !state.current || state.route.screen === 'welcome' || session.justSignedIn) {
		state.route = { screen: 'home' };
		show(state.route);
	} else {
		drawSidebar();
		drawTitlebar();
	}
	if (needsAboutMessages()) openAboutMessages({ mandatory: true });
}

function tookDashboard(result) {
	if (!result || !result.data) return;
	state.dashboard = result.data;
	app.setPendingFriends(result.data.friends && result.data.friends.pending);
	if (result.data.messages) app.setUnreadMessages(result.data.messages.unread);
	app.offerGifts(result);
}

// Not over a game, another dialog, Messages or something being typed.
function giftsWait() {
	return !state.session.signedIn || !navigator.onLine || document.hidden || !!(state.game && !state.game.hidden) || !!state.panel ||
		!!$('modal-root').firstChild || !!document.querySelector('.about-messages') || document.activeElement.matches('input, textarea, select');
}

async function followRoute(route) {
	// A cancelled restore takes a moment to put its dialog away.
	if (!dismissModal()) await new Promise((resolve) => setTimeout(resolve, 50));
	if (!state.session.signedIn || $('modal-root').querySelector('.modal')) return;
	const messagesOpen = state.panel && !state.panel.closing;
	if (route.find && messagesOpen && state.panel.screen.focusSearch()) return;
	const r = Object.assign({}, route);
	if (r.screen === 'profile' && !r.id) delete r.id;
	app.navigate(r);
	if (r.search && state.current && state.current.focusSearch) state.current.focusSearch();
}

async function start() {
	const root = $('app');
	state.info = await native.info();
	document.documentElement.classList.add('platform-' + state.info.platform);
	// An app from before Mica doesn't say.
	document.documentElement.classList.toggle('material', state.info.material ?? state.info.platform === 'darwin');
	document.documentElement.style.setProperty('--titlebar', state.info.titlebar + 'px');
	const content = $('content');
	content.addEventListener('scroll', syncHeading, { passive: true });
	new MutationObserver(holdBehindModal).observe($('modal-root'), { childList: true });
	new MutationObserver(syncHeading).observe(content, { childList: true, subtree: true });
	narrow.addEventListener('change', () => { if (state.session.signedIn) drawSidebar(); });
	const rest = () => document.documentElement.classList.toggle('resting', !document.hasFocus());
	window.addEventListener('focus', rest);
	window.addEventListener('blur', rest);
	rest();

	native.on('session', (session) => applySession(session));
	native.on('signin', (signin) => {
		state.signin = signin;
		if (!state.session.signedIn && state.current && state.current.onSignIn) state.current.onSignIn(signin);
		if (signin && signin.state === 'failed' && state.session.signedIn) app.toast(signin.error.message, 'error');
	});
	native.on('route', (route) => followRoute(route));
	gifts = createGifts({
		root: $('modal-root'),
		busy: giftsWait,
		toast: app.toast,
		async claimed(peppers) {
			app.setDaily(null, peppers);
			const result = await get('dashboard');
			if (!state.session.signedIn) return;
			tookDashboard(result);
			app.emit('dashboard', result);
		}
	});
	banners = createBanners($('heads-ups'), { app, open: followRoute });
	native.on('banner', (notice) => banners.show(notice));
	native.on('back', () => { if (!$('modal-root').firstChild) app.back(); });
	native.on('refresh', () => refreshScreen());
	native.on('toast', (t) => t && app.toast(t.message, t.kind || 'info'));
	native.on('data', ({ key, result }) => {
		if (key === 'dashboard') tookDashboard(result);
		if (key === 'conversations' && result && result.ok && result.data) {
			app.setUnreadMessages(result.data.unread);
			messages.siteAnswered();
		}
		if (key === 'replyUnsent' && result) messages.keepReply(result.id, result.text);
		app.emit(key, result);
	});
	native.on('games', (status) => {
		const before = JSON.stringify((state.games && state.games.history) || {});
		state.games = status;
		if (state.session.signedIn && before !== JSON.stringify((status && status.history) || {})) drawSidebar();
		app.emit('games', status);
	});
	native.on('game', (g) => {
		state.game = g;
		drawTitlebar();
		app.emit('game', g);
	});
	native.on('window', (w) => applyWindow(w));
	native.on('background', (status) => app.emit('background', status));
	native.on('theme', (t) => app.emit('theme', t));

	window.addEventListener('online', () => { native.online(); drawSidebar(); drawTitlebar(); app.toast("You're back online.", 'success'); refreshScreen(); });
	window.addEventListener('offline', () => { drawSidebar(); drawTitlebar(); app.toast("You're offline. Games you've downloaded still work.", 'info'); });

	document.addEventListener('keydown', (e) => {
		// Never out of a game: Home and the menu are for that.
		if (e.key !== 'Escape' || e.defaultPrevented || $('modal-root').firstChild || (state.game && !state.game.hidden)) return;
		if (state.panel && !state.panel.closing) {
			e.preventDefault();
			closeMessages();
		} else if (state.stack.length && !/INPUT|TEXTAREA|SELECT/.test(document.activeElement && document.activeElement.tagName)) {
			app.back();
		}
	});

	const [session, gameState, games, windowState] = await Promise.all([native.session.get(), native.games.state(), native.games.status(), native.window.state()]);
	state.game = gameState;
	applyWindow(windowState);
	state.games = games;
	const kept = session.signedIn ? await native.data.cached('dashboard') : null;
	if (kept && kept.data) {
		state.dashboard = kept.data;
		if (kept.data.messages) state.unreadMessages = Math.max(0, Number(kept.data.messages.unread) || 0);
	}
	let usedBefore = !!kept;
	try { usedBefore = usedBefore || Object.keys(localStorage).length > 0; } catch (err) { /* no storage: shown once a launch */ }
	markExistingInstall(usedBefore);
	applySession(session);
	root.classList.remove('booting');
	root.removeAttribute('aria-busy');
	native.ready();
}

start().catch((err) => {
	console.error(err);
	$('app').classList.remove('booting');
	$('app').removeAttribute('aria-busy');
	replace($('content'), h('div', { class: 'empty-state' }, h('h2', null, "The app couldn't start"),
		h('p', null, "Try again. If that doesn't help, quit Empanadas.io and open it again."),
		h('div', { class: 'actions' }, button('Try Again', () => location.reload(), { kind: 'primary' }))));
});
