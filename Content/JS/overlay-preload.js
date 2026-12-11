'use strict';

// The views laid over a game (shell/bar.html, shell/toasts.html): the full screen bar, and toasts the screens below can't show.

const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('overlay', {
	platform: process.platform,
	bar: {
		state: () => ipcRenderer.invoke('bar:state'),
		close: () => ipcRenderer.invoke('bar:close'),
		toggleFullscreen: () => ipcRenderer.invoke('bar:fullscreen')
	},
	// The height in CSS pixels the toasts take up (0 when there are none).
	toastsSize: (height) => ipcRenderer.invoke('toasts:size', Number(height) || 0),
	on: (event, callback) => {
		if (!['bar', 'toast'].includes(event) || typeof callback !== 'function') return;
		ipcRenderer.on('overlay:' + event, (_event, payload) => callback(payload));
	}
});
