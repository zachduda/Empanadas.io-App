'use strict';

// Where a link goes in the app. deepLinkRoute() maps empanadas-io:// links (same set as the iOS app's Routes.swift);
// ://signin and ://auth finish sign-ins and are handled before this. siteRoute() maps links to the site from a game or page to the app's own screen when there is one.
// A route is { screen, ...params } or { play: <game>, query? }; null for "not ours".

const { isAppUrl } = require('./urls');

const GAMES = ['spin', 'flappy', 'tower', 'goop'];
const SCREENS = new Set(['home', 'games', 'leaderboard', 'settings', 'appsettings', 'friends', 'messages', 'updates', 'feedback']);

const PLAYER_ID = /^[0-9a-fA-F]{8}-?[0-9a-fA-F]{4}-?[0-9a-fA-F]{4}-?[0-9a-fA-F]{4}-?[0-9a-fA-F]{12}$/;
const POST_ID = /^[A-Za-z0-9_-]{1,32}$/;
const MATCH_ID = /^[A-Za-z0-9]{16}$/;

// What a game is opened to: Tower Versus's match (vs), a challenge to a friend, or its friends sheet (versus). '' for none.
function gameQuery(name, query) {
	if (name !== 'tower' || !query) return '';
	const q = query instanceof URLSearchParams ? query : new URLSearchParams(String(query));
	const vs = q.get('vs');
	if (vs && MATCH_ID.test(vs)) return 'vs=' + vs;
	const to = q.get('challenge');
	if (to && PLAYER_ID.test(to)) return 'challenge=' + to.toLowerCase().replace(/-/g, '');
	return q.has('versus') ? 'versus=1' : '';
}

function playRoute(name, params) {
	const query = gameQuery(name, params);
	return query ? { play: name, query } : { play: name };
}

function reasonOf(url) {
	const reason = Number(url.searchParams.get('reason'));
	return Number.isInteger(reason) && reason >= 0 && reason < 100 ? reason : null;
}

function deepLinkRoute(link) {
	let url;
	try {
		url = new URL(link);
	} catch (err) {
		return null;
	}
	if (url.protocol !== 'empanadas-io:') return null;
	const host = url.hostname.toLowerCase();
	const parts = url.pathname.split('/').filter(Boolean);

	if (host === 'play' && parts.length === 1 && GAMES.includes(parts[0].toLowerCase())) {
		return playRoute(parts[0].toLowerCase(), url.searchParams);
	}
	if (host === 'profile') {
		if (parts.length === 0) return { screen: 'profile' };
		if (parts.length === 1 && PLAYER_ID.test(parts[0])) return { screen: 'profile', id: parts[0].toLowerCase() };
		return null;
	}
	if (host === 'updates' && parts.length === 1 && POST_ID.test(parts[0])) return { screen: 'updates', id: parts[0] };
	if (host === 'messages' && parts.length === 1) return PLAYER_ID.test(parts[0]) ? { screen: 'messages', id: parts[0].toLowerCase() } : null;
	if (parts.length) return null;
	if (host === 'feedback') return { screen: 'feedback', reason: reasonOf(url) };
	if (SCREENS.has(host)) return { screen: host };
	return null;
}

// The link that opens a route: what deepLinkRoute() reads back.
function linkOf(route) {
	if (route.play) return 'empanadas-io://play/' + route.play + (route.query ? '?' + route.query : '');
	return 'empanadas-io://' + route.screen + (route.id ? '/' + route.id : '') + (Number.isInteger(route.reason) ? '?reason=' + route.reason : '');
}

function normalizedPath(url) {
	return url.pathname.replace(/\.(html|php)$/, '').replace(/\/+$/, '') || '/';
}

// A game's own close button goes to the homepage (/#games) or dashboard; in the app's player that means "close the game".
function isGameExitUrl(link) {
	if (!isAppUrl(link)) return false;
	const p = normalizedPath(new URL(link));
	return p === '/' || p === '/index' || p === '/v2/dashboard';
}

function gameOfUrl(link) {
	if (!isAppUrl(link)) return null;
	const p = normalizedPath(new URL(link));
	const name = p.slice(1);
	return GAMES.includes(name) ? name : null;
}

function siteRoute(link) {
	if (!isAppUrl(link)) return null;
	const url = new URL(link);
	const p = normalizedPath(url);
	const game = gameOfUrl(link);
	if (game) return playRoute(game, url.searchParams);
	if (p === '/' || p === '/index' || p === '/v2/dashboard') return { screen: 'home' };
	if (p === '/leaderboard' || p === '/v2/beta/leader') return { screen: 'leaderboard' };
	if (p === '/updates') {
		const post = url.searchParams.get('post');
		return post && POST_ID.test(post) ? { screen: 'updates', id: post } : { screen: 'updates' };
	}
	if (p === '/v2/feedback') return { screen: 'feedback', reason: reasonOf(url) };
	if (p === '/v2/profile') {
		return url.searchParams.get('search') ? { screen: 'friends' } : { screen: 'profile' };
	}
	const profile = /^\/v2\/profile\/([^/]+)$/.exec(p);
	if (profile && PLAYER_ID.test(profile[1])) return { screen: 'profile', id: profile[1].toLowerCase() };
	if (p === '/v2/account') return { screen: 'settings' };
	if (p === '/v2/messages') {
		const other = url.searchParams.get('with');
		return other && PLAYER_ID.test(other) ? { screen: 'messages', id: other.toLowerCase() } : { screen: 'messages' };
	}
	return null;
}

module.exports = { GAMES, deepLinkRoute, linkOf, siteRoute, isGameExitUrl, gameOfUrl, gameQuery };
