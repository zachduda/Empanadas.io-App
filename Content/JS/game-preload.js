'use strict';

// What the games see of the app: only what the site's games already ask for.
//
// window.electronWindow.background is the Keep Spinning When Closed switch in
// the Spin Game's settings (backgroundBridge() in the site's _spin.js). The
// window's own controls are the app's title bar now, so the games are told
// there are native ones and draw none of their own.
//
// Nothing here can reach the account or its data: the games already have
// the site's own cookies for their saves, as they would in a browser.

const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('electronWindow', {
	hasNativeControls: true,
	platform: process.platform,
	isMac: process.platform === 'darwin',
	// Keep Spinning When Closed (lib/background.js). status() and set(enabled)
	// resolve { available, enabled }.
	background: {
		status: () => ipcRenderer.invoke('background-status'),
		set: (enabled) => ipcRenderer.invoke('background-set', enabled === true)
	}
});

// Settings' Game Frame Rate (main.js passes it as --empanadas-fps; 0 is
// Auto): requestAnimationFrame callbacks run at most this often. Same as
// FrameRate.shim in the iOS app.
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
