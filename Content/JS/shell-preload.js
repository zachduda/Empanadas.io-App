'use strict';

// window.native: what the app's own screens (shell/, app://shell) may ask of the main process. Every call is checked again there (isShellSender() in main.js). Screens never see a cookie, csrf token or the network: they get the site's answer by name, or the offline copy with when it was saved.

const { contextBridge, ipcRenderer } = require('electron');

const invoke = (channel, ...args) => ipcRenderer.invoke(channel, ...args);

const EVENTS = new Set([
	'session', 'signin', 'data', 'games', 'game', 'route', 'refresh', 'back', 'toast', 'theme', 'window', 'background',
	'loading', 'statuspage', 'banner'
]);

contextBridge.exposeInMainWorld('native', {
	platform: process.platform,
	info: () => invoke('app:info'),
	// Screens from the site (lib/resources.js) that never say so are replaced with the app's own.
	ready: () => invoke('shell:ready'),

	// How the check of the screens' files is going; updates come as on('loading').
	loading: { state: () => invoke('loading:state') },
	resources: { status: () => invoke('resources:status'), check: () => invoke('resources:check') },

	session: {
		get: () => invoke('session:get'),
		signIn: (mode) => invoke('session:signIn', mode === 'create' ? 'create' : 'login'),
		cancel: () => invoke('session:cancelSignIn'),
		signOut: () => invoke('session:signOut'),
		// The waiting sign-in's address, to the clipboard; false when there is none.
		copyLink: () => invoke('session:copyLink')
	},

	// key: account, dashboard, leaderboard, profile ({ id }), search ({ q, page }), feedbackForm, savePoints ({ before }), announcement ({ page, id, fresh }), conversations, messages ({ id, before, after }). Each resolves { ok, data, savedAt, fresh, error }.
	data: {
		cached: (key, params) => invoke('data:cached', String(key), params || {}),
		load: (key, params) => invoke('data:load', String(key), params || {}),
		act: (action, params) => invoke('data:act', String(action), params || {})
	},

	games: {
		status: () => invoke('games:status'),
		update: () => invoke('games:update'),
		clear: () => invoke('games:clear'),
		// query, Tower only: 'vs=<match>', 'challenge=<player>' or 'versus=1'. versus says this build takes it.
		play: (name, query) => invoke('game:play', String(name), query === undefined ? '' : String(query)),
		versus: true,
		close: () => invoke('game:close'),
		show: () => invoke('game:show'),
		state: () => invoke('game:state')
	},

	site: { open: (name) => invoke('site:open', String(name)) },
	// The server status light (Statuspage's indicator): resolves { level, checkedAt }, level one of checking, operational, minor, major, critical, unknown; cached a minute unless forced.
	// The full status page is a sheet the screens draw: open(name) (status, privacy or terms) puts the page up off screen until layout() gives the sheet body's CSS-pixel bounds (null takes it off screen); close() removes it. State arrives as on('statuspage'): { open, hasContent, canGoBack, error, background, kind, title }.
	status: {
		get: (force) => invoke('status:get', force === true),
		open: (name) => invoke('status:open', name === undefined ? undefined : String(name)),
		layout: (rect) => invoke('status:layout', rect && typeof rect === 'object'
			? { x: Number(rect.x), y: Number(rect.y), width: Number(rect.width), height: Number(rect.height) } : null),
		back: () => invoke('status:back'),
		reload: () => invoke('status:reload'),
		close: () => invoke('status:close'),
		openInBrowser: (name) => invoke('status:browser', name === undefined ? undefined : String(name))
	},
	external: { open: (name) => invoke('external:open', String(name)) },

	background: {
		status: () => invoke('background-status'),
		set: (enabled) => invoke('background-set', enabled === true)
	},

	updater: {
		check: () => invoke('update-check'),
		state: () => invoke('update-state'),
		onState: (callback) => {
			const listener = (_event, state) => callback(state);
			ipcRenderer.on('updater:state', listener);
			return () => ipcRenderer.removeListener('updater:state', listener);
		}
	},

	cache: { size: () => invoke('cache:size'), clear: () => invoke('cache:clear') },
	prefs: { get: () => invoke('prefs:get'), set: (patch) => invoke('prefs:set', patch || {}) },
	theme: { get: () => invoke('theme:get'), set: (value) => invoke('theme:set', Number(value)) },
	// Resolves the id picked, or null.
	menu: { popup: (items, at) => invoke('menu:popup', items, at) },
	window: {
		toggleFullscreen: () => invoke('window:toggleFullscreen'),
		state: () => invoke('window:state'),
		zoom: () => invoke('window:zoom')
	},
	online: () => invoke('net:online'),

	on: (event, callback) => {
		if (!EVENTS.has(event) || typeof callback !== 'function') return () => {};
		const listener = (_event, payload) => callback(payload);
		ipcRenderer.on('native:' + event, listener);
		return () => ipcRenderer.removeListener('native:' + event, listener);
	}
});
