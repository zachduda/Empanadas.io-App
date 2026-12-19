'use strict';

// What the games see of the app: only what the site's games already ask for. window.electronWindow.background is the Keep Spinning When Closed switch in the Spin Game's settings (backgroundBridge() in the site's _spin.js). The app's title bar replaces window controls, so games draw none.
// Nothing here reaches the account or its data: games already have the site's cookies for their saves.

const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('electronWindow', {
	hasNativeControls: true,
	platform: process.platform,
	isMac: process.platform === 'darwin',
	// status() and set(enabled) resolve { available, enabled }.
	background: {
		status: () => ipcRenderer.invoke('background-status'),
		set: (enabled) => ipcRenderer.invoke('background-set', enabled === true)
	},
	// Tower Versus on a version mismatch: the app updates its copy of the game and opens it again to query ('vs=<match>'). Resolves { ok, reason } (offline, too_soon); on ok the page is replaced.
	refreshGame: (query) => ipcRenderer.invoke('game:refresh', query === undefined ? '' : String(query))
});

// Settings' Game Frame Rate (main.js passes --empanadas-fps; 0 is Auto). Same as FrameRate.shim in the iOS app.
function capFrames(fps) {
	const interval = 1000 / fps;
	const raf = window.requestAnimationFrame.bind(window);
	let queue = new Map();
	let nextId = 0;
	let last = -Infinity;
	let ticking = false;
	function tick(t) {
		if (t - last < interval - 1) { raf(tick); return; }
		last = t - last < interval * 2 ? last + interval : t;
		ticking = false;
		const due = queue;
		queue = new Map();
		due.forEach((cb) => {
			try { cb(t); } catch (e) { setTimeout(() => { throw e; }); }
		});
	}
	window.requestAnimationFrame = (cb) => {
		const id = ++nextId;
		queue.set(id, cb);
		if (!ticking) { ticking = true; raf(tick); }
		return id;
	};
	window.cancelAnimationFrame = (id) => { queue.delete(id); };
}

const fpsArg = process.argv.find((a) => a.startsWith('--empanadas-fps='));
const fps = fpsArg ? Number(fpsArg.split('=')[1]) : 0;
if ([30, 60, 120].includes(fps) && contextBridge.executeInMainWorld) {
	contextBridge.executeInMainWorld({ func: capFrames, args: [fps] });
}

// Settings' Low Power Mode: <html data-app-low-power> for the games, which hide their own effects switch while it is there. Same as PowerMode.markScript in the iOS app.
const lowPower = process.argv.includes('--empanadas-lowpower=1');
function markLowPower(root) {
	root.setAttribute('data-app-low-power', lowPower ? 'on' : 'off');
	window.dispatchEvent(new Event('empanadas:lowpower'));
}
if (document.documentElement) {
	markLowPower(document.documentElement);
} else {
	new MutationObserver((_records, observer) => {
		if (!document.documentElement) return;
		observer.disconnect();
		markLowPower(document.documentElement);
	}).observe(document, { childList: true });
}
