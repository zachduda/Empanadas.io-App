'use strict';

// When updater.js asks about an update, with 'electron' and GitHub stubbed. As Linux, whose prompt is the download page's.

const assert = require('assert');
const { EventEmitter } = require('events');
const Module = require('module');

Object.defineProperty(process, 'platform', { value: 'linux' });

const dialogs = [];
let latest = '1.0.0';
let asked = 0;
let answer = null;

const electronStub = {
	app: { getVersion: () => '1.0.0', getPath: () => '/tmp', isPackaged: true },
	dialog: { showMessageBox: async (options) => { dialogs.push(options); return { response: options.cancelId || 0 }; } },
	net: {
		request() {
			asked++;
			const req = Object.assign(new EventEmitter(), { setHeader() {}, abort() {}, followRedirect() {} });
			req.end = () => setImmediate(() => {
				if (answer && answer.error) { req.emit('error', new Error(answer.error)); return; }
				const res = Object.assign(new EventEmitter(), { statusCode: (answer && answer.status) || 200, headers: {}, resume() {} });
				req.emit('response', res);
				setImmediate(() => {
					res.emit('data', Buffer.from((answer && answer.body) || JSON.stringify({ tag_name: 'v' + latest, assets: [] })));
					res.emit('end');
				});
			});
			return req;
		}
	},
	shell: {},
	BrowserWindow: { getAllWindows: () => [] }
};

const load = Module._load;
Module._load = function (request, ...rest) {
	return request === 'electron' ? electronStub : load.call(this, request, ...rest);
};
const updater = require('../updater');
Module._load = load;
console.log = ((log) => (...args) => { if (args[0] !== '[updater]') log(...args); })(console.log);

async function main() {
	await updater.checkFromRenderer();
	assert.strictEqual(dialogs.pop().message, 'You are up to date!');
	const before = asked;
	await updater.checkFromRenderer();
	assert.strictEqual(dialogs.pop().message, 'You are up to date!', 'a second check said nothing');
	assert.strictEqual(asked, before, 'GitHub was asked again within the minute');
	console.log('  ok    a check asked for always answers');

	latest = '1.1.0';
	let playing = true;
	updater.setHoldProvider(() => playing);
	await updater.checkForUpdates({ silent: true });
	assert.strictEqual(dialogs.length, 0, 'asked over a game');
	assert.strictEqual(updater.getState().status, 'available');
	playing = false;
	await updater.checkForUpdates({ silent: true });
	assert.strictEqual(dialogs.length, 1, 'never asked after the game');
	const prompt = dialogs.pop();
	assert.strictEqual(prompt.defaultId, prompt.cancelId, 'Enter accepts an update nobody asked about');
	console.log('  ok    an update is not offered over a game, and Enter does not accept it');

	const running = updater.checkForUpdates({ silent: true });
	updater.checkFromRenderer();
	await running;
	assert.strictEqual(dialogs.length, 1, 'a check asked for during another was not answered');
	console.log('  ok    asking during an unasked check answers when it finishes');

	dialogs.length = 0;
	for (const [what, words] of [
		[{ error: 'net::ERR_INTERNET_DISCONNECTED' }, /offline/], [{ error: 'net::ERR_CONNECTION_RESET' }, /interrupted/],
		[{ status: 403 }, /in an hour/], [{ status: 502 }, /couldn't be reached/], [{ body: '<html>Sign in to the Wi-Fi</html>' }, /couldn't be reached/]
	]) {
		answer = what;
		await updater.checkForUpdates({ silent: false });
		const said = dialogs.pop();
		assert.strictEqual(said.message, "Couldn't check for updates.");
		assert(words.test(said.detail) && !/net::|HTTP|https:|token/.test(said.detail), 'said: ' + said.detail);
		assert.deepStrictEqual([updater.getState().status, updater.getState().error, updater.getState().version], ['error', said.detail, null]);
	}
	console.log('  ok    a check that fails says why in words');
}

main().then(() => process.exit(0), (err) => {
	console.log('  FAIL  ' + err.stack);
	process.exit(1);
});
