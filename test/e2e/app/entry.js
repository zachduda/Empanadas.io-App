'use strict';

// Starts the real app (main.js) against the fake site (../fakesite.js), for
// test/e2e/run.js. Only the network is different: empanadas.io and
// api.empanadas.io (and the status page's hosts) resolve to the fake site, whose certificate and
// release key are trusted here, and "open the browser" records the address instead of opening one.

const fs = require('fs');
const path = require('path');
const { app, shell } = require('electron');

const port = Number(process.env.E2E_PORT);
if (!port) throw new Error('E2E_PORT is not set: run this through test/e2e/run.js');

app.commandLine.appendSwitch('host-resolver-rules',
	'MAP empanadas.io 127.0.0.1:' + port + ', MAP api.empanadas.io 127.0.0.1:' + port +
	', MAP empanadas.statuspage.io 127.0.0.1:' + port + ', MAP 9c0yt9mrrj7l.statuspage.io 127.0.0.1:' + port +
	', MAP * ~NOTFOUND');
app.commandLine.appendSwitch('no-proxy-server');
if (process.env.E2E_USER_DATA) app.setPath('userData', process.env.E2E_USER_DATA);

app.on('session-created', (ses) => {
	ses.setCertificateVerifyProc((request, callback) =>
		callback(/(^|\.)empanadas\.io$|^(empanadas|9c0yt9mrrj7l)\.statuspage\.io$/.test(request.hostname) ? 0 : -2));
});

// Chromium's sandbox can't run as root (a container), where the run's --no-sandbox would be overridden by enableSandbox(). The app itself always enables it.
if (typeof process.getuid === 'function' && process.getuid() === 0) app.enableSandbox = () => {};

global.__e2eOpened = [];
shell.openExternal = async (url) => {
	global.__e2eOpened.push(String(url));
};

// The Tower Versus hub: what it would send is this run's to say, with __e2eHub(note).
const hubs = new Set();
globalThis.WebSocket = class extends EventTarget {
	constructor() {
		super();
		this.readyState = 0;
		hubs.add(this);
		setImmediate(() => { this.readyState = 1; this.dispatchEvent(new Event('open')); });
	}
	send() {}
	close() { this.readyState = 3; hubs.delete(this); }
};
global.__e2eHub = (note) => {
	for (const hub of hubs) hub.dispatchEvent(new MessageEvent('message', { data: JSON.stringify(note) }));
	return hubs.size;
};

const root = path.join(__dirname, '..', '..', '..');
if (process.env.E2E_RELEASE_KEYS) {
	require(path.join(root, 'updater.js')).loadReleaseKeys = () => JSON.parse(fs.readFileSync(process.env.E2E_RELEASE_KEYS, 'utf8'));
}
require(path.join(root, 'main.js'));
