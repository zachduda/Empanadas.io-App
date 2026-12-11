'use strict';

// The full screen bar drawn over a game (shell/bar.html): only closing the game and leaving full screen.

const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('bar', {
	platform: process.platform,
	state: () => ipcRenderer.invoke('bar:state'),
	close: () => ipcRenderer.invoke('bar:close'),
	toggleFullscreen: () => ipcRenderer.invoke('bar:fullscreen'),
	on: (callback) => {
		if (typeof callback !== 'function') return;
		ipcRenderer.on('bar:state', (_event, state) => callback(state));
	}
});
