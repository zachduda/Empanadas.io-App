'use strict';

// Which URLs the shell will load, and where. Kept out of main.js for testing: a mistake here is a hole in the navigation filter or a silently broken sign-in.

// The one place that decides what is "our site". Prefix checks are not enough ('https://empanadas.io.example.com', 'https://empanadas.io@example.com'), so parse and compare the host.
const APP_HOST = 'empanadas.io';

// Hosts that sign a user in: the only off-site pages allowed in a window of their own, and only in the popup the site asks for, never the main window (preload and updater bridge live there).
// Exact hosts, no suffix matching, to keep the list small.
const AUTH_HOSTS = new Set([
	'accounts.google.com',
	'github.com',
	'www.github.com',
	'discord.com',
	'canary.discord.com',
	'ptb.discord.com',
	'discordapp.com',
	// The site has the button hidden for now; listing the host avoids an app release when it is enabled.
	'appleid.apple.com',
	// Google hops here to set its YouTube cookie on a fresh sign-in; a popup that can't follow sits on a blank page.
	'accounts.youtube.com'
]);

// Sites sharing an account with empanadas.io. After sign-in the site sends the browser round these so each sees the new session (non-empanadas.io entries of siteHosts() in the site's v2/_lib.php). Only the sign-in popup may visit them.
const SSO_HOSTS = new Set([
	'zachduda.com',
	'www.zachduda.com',
	'he1ium.com',
	'www.he1ium.com',
	'mountaineermetrics.com',
	'www.mountaineermetrics.com'
]);

// Pages a sign-in finishes on: the popup moves to the main window instead of a 520px popup (account page after linking GitHub, dashboard, login page showing a provider error).
// Everything else stays in the popup (/v2/auth/*, 2FA, captcha, "notify") since those are mid-flow and close themselves.
const HANDOFF_PATHS = [
	/^\/v2\/dashboard(\.php)?$/,
	/^\/v2\/account(\/|\/index\.php)?$/,
	/^\/v2\/login(\.php)?$/,
	/^\/v2\/profile(\.php)?$/
];

function hostOf(url) {
	let parsed;
	try {
		parsed = new URL(url);
	} catch (err) {
		return null;
	}
	// https only: an http hop in an auth flow is a downgrade carrying a token.
	if (parsed.protocol !== 'https:') return null;
	return parsed.hostname;
}

function isAppUrl(url) {
	const host = hostOf(url);
	if (!host) return false;
	return host === APP_HOST || host.endsWith('.' + APP_HOST);
}

function isAuthUrl(url) {
	const host = hostOf(url);
	return host !== null && AUTH_HOSTS.has(host);
}

function isSsoUrl(url) {
	const host = hostOf(url);
	return host !== null && SSO_HOSTS.has(host);
}

function isPopupUrl(url) {
	return isAppUrl(url) || isAuthUrl(url) || isSsoUrl(url);
}

function isHandoffUrl(url) {
	if (!isAppUrl(url)) return false;
	const pathname = new URL(url).pathname.replace(/\/+$/, '') || '/';
	return HANDOFF_PATHS.some((re) => re.test(pathname));
}

// Provider sign-in happens in the default browser: the site sends the app to /v2/auth/browser?t=<ticket>, the app opens it externally, and the browser returns an empanadas-io://auth link that authRedeemUrl() turns into the page finishing the sign-in.
// The site's half: appAuthIssue() in v2/_lib.php.
const BROWSER_SIGNIN_PATHS = ['/v2/auth/browser', '/v2/auth/browser.php'];

// Random letters and digits; see appAuthToken() in the site's v2/_lib.php.
const AUTH_TOKEN = /^[A-Za-z0-9]{32,128}$/;
const AUTH_SERVICE = /^[a-z]{2,16}$/;

function isBrowserSignInUrl(url) {
	if (!isAppUrl(url)) return false;
	const parsed = new URL(url);
	return BROWSER_SIGNIN_PATHS.includes(parsed.pathname) &&
		AUTH_TOKEN.test(parsed.searchParams.get('t') || '');
}

// Those links are the app's to handle and never go to the page.
function isAuthDeepLink(url) {
	try {
		const parsed = new URL(url);
		return parsed.protocol === 'empanadas-io:' && parsed.hostname === 'auth';
	} catch (err) {
		return false;
	}
}

// Null unless the link has the shape the site produces: anything on the machine can open an empanadas-io:// link.
function authRedeemUrl(url) {
	if (!isAuthDeepLink(url)) return null;
	const parsed = new URL(url);
	if (parsed.pathname !== '' && parsed.pathname !== '/') return null;
	const service = parsed.searchParams.get('service') || '';
	const ticket = parsed.searchParams.get('t') || '';
	const code = parsed.searchParams.get('c') || '';
	if (!AUTH_SERVICE.test(service) || !AUTH_TOKEN.test(ticket) || !AUTH_TOKEN.test(code)) {
		return null;
	}
	const out = new URL('https://' + APP_HOST + '/v2/auth/flow.php');
	out.searchParams.set('service', service);
	out.searchParams.set('app_ticket', ticket);
	out.searchParams.set('app_code', code);
	return out.href;
}

// Google refuses OAuth from an embedded-browser user agent ("disallowed_useragent"). Strip the app and Electron tokens for auth requests only; everything else identifies honestly.
function browserUserAgent(userAgent, appName) {
	const drop = ['Electron'];
	if (appName) drop.push(appName);
	let out = userAgent;
	for (const token of drop) {
		const escaped = token.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
		// Case-insensitive: package.json says 'empanadas.io', the user agent 'Empanadas.io'.
		out = out.replace(new RegExp('\\s*\\b' + escaped + '\\/\\S+', 'gi'), '');
	}
	return out.replace(/\s{2,}/g, ' ').trim();
}

module.exports = {
	APP_HOST, AUTH_HOSTS, SSO_HOSTS,
	isAppUrl, isAuthUrl, isSsoUrl, isPopupUrl, isHandoffUrl,
	isBrowserSignInUrl, isAuthDeepLink, authRedeemUrl,
	browserUserAgent
};
