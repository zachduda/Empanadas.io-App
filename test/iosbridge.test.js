'use strict';

// ios/Empanadas/Resources/bridge.js runs here in a VM with a stand-in for WebKit. Covers navigator.vibrate() (native haptics), the page colour it reports (a gradient's too) and whether the page draws its own close button; and FrameRate.swift's frame cap.

const assert = require('assert');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const source = fs.readFileSync(path.join(__dirname, '..', 'ios', 'Empanadas', 'Resources', 'bridge.js'), 'utf8');

const failures = [];

function check(what, fn) {
	try {
		fn();
		console.log('  ok    ' + what);
	} catch (err) {
		failures.push(what + ': ' + err.message);
		console.log('  FAIL  ' + what + ' - ' + err.message);
	}
}

// Timers don't run by themselves: `advance` moves the clock and fires what is due.
function page(options) {
	const opts = Object.assign({ host: 'empanadas.io', background: 'rgb(47, 49, 63)', image: 'none' }, options);
	const sent = [];
	let now = 0;
	let nextId = 1;
	const timers = new Map();

	class Navigator {}
	const element = (background, image) => ({
		background,
		image,
		children: [],
		setAttribute() {},
		appendChild(child) { this.children.push(child); },
		addEventListener() {}
	});
	const sandbox = {
		location: { protocol: 'https:', hostname: opts.host, pathname: opts.path || '/' },
		Navigator,
		navigator: new Navigator(),
		document: {
			readyState: 'complete',
			documentElement: element('rgba(0, 0, 0, 0)'),
			body: element(opts.background, opts.image),
			createElement: () => ({ setAttribute() {} }),
			querySelector: (selector) => (selector === '[data-app-close]' && opts.closeButton ? {} : null),
			addEventListener() {}
		},
		getComputedStyle: (el) => ({ backgroundColor: el.background, backgroundImage: el.image || 'none' }),
		MutationObserver: class { observe() {} disconnect() {} },
		addEventListener() {},
		setTimeout(fn, ms, ...args) {
			const id = nextId++;
			timers.set(id, { at: now + (ms || 0), fn, args });
			return id;
		},
		clearTimeout(id) { timers.delete(id); },
		webkit: {
			messageHandlers: {
				empanadas: {
					postMessage(message) {
						sent.push(message);
						return Promise.resolve(true);
					}
				}
			}
		}
	};
	sandbox.window = sandbox;
	vm.createContext(sandbox);
	vm.runInContext(source.replace('__APP_VERSION__', '9.9.9'), sandbox);

	return {
		window: sandbox,
		sent,
		css: () => sandbox.document.documentElement.children.map((child) => child.textContent).join('\n'),
		rumbles: () => sent.filter((m) => m.cmd === 'rumble').map((m) => m.args.ms),
		haptics: () => sent.filter((m) => m.cmd === 'haptic').map((m) => m.args.style),
		advance(ms) {
			now += ms;
			for (const [id, timer] of [...timers].sort((a, b) => a[1].at - b[1].at)) {
				if (timer.at <= now) {
					timers.delete(id);
					timer.fn(...timer.args);
				}
			}
		},
		pending: () => timers.size
	};
}

check('a long vibrate is one continuous rumble, and the next call stops it', () => {
	const p = page();
	p.window.navigator.vibrate(900);
	assert.deepStrictEqual(p.rumbles(), [900]);
	assert.deepStrictEqual(p.haptics(), []);
	p.window.navigator.vibrate(5);
	assert.deepStrictEqual(p.rumbles(), [900, 0]);
	assert.deepStrictEqual(p.haptics(), ['light']);
});

check('fills in navigator.vibrate, which WebKit on iOS lacks', () => {
	const p = page();
	assert.strictEqual(typeof p.window.navigator.vibrate, 'function');
	assert.strictEqual(p.window.navigator.vibrate(35), true, 'returns true, as the API does');
});

check('one buzz is one tap, firmer the longer it asks for', () => {
	const p = page();
	p.window.navigator.vibrate(5);
	p.window.navigator.vibrate(35);
	p.window.navigator.vibrate(60);
	assert.deepStrictEqual(p.haptics(), ['light', 'medium', 'heavy']);
});

check("Spin's pattern [5, 200, 20]: a tap now, a firmer one after the pause", () => {
	const p = page();
	p.window.navigator.vibrate([5, 200, 20]);
	assert.deepStrictEqual(p.haptics(), ['light']);
	p.advance(204);
	assert.deepStrictEqual(p.haptics(), ['light'], 'not before the pause is over');
	p.advance(1);
	assert.deepStrictEqual(p.haptics(), ['light', 'medium']);
});

check('a new call cancels the pattern still playing', () => {
	const p = page();
	p.window.navigator.vibrate([5, 200, 20]);
	p.window.navigator.vibrate([5, 200, 20]);
	p.advance(1000);
	assert.deepStrictEqual(p.haptics(), ['light', 'light', 'medium'], 'only the last pattern finishes');
});

check('0 and [] only cancel', () => {
	const p = page();
	p.window.navigator.vibrate([5, 200, 20]);
	assert.strictEqual(p.window.navigator.vibrate(0), true);
	assert.strictEqual(p.window.navigator.vibrate([]), true);
	p.advance(1000);
	assert.deepStrictEqual(p.haptics(), ['light']);
	assert.strictEqual(p.pending(), 0);
});

check('nonsense is not a buzz, and a long pattern is cut short', () => {
	const p = page();
	p.window.navigator.vibrate(['soon', -5, null]);
	assert.deepStrictEqual(p.haptics(), []);
	p.window.navigator.vibrate(new Array(100).fill(10));
	p.advance(10000);
	assert.strictEqual(p.haptics().length, 10, '20 steps at most, half of them on');
});

check('does nothing off empanadas.io', () => {
	const p = page({ host: 'example.com' });
	assert.strictEqual(p.window.navigator.vibrate, undefined);
	assert.strictEqual(p.window.empanadasApp, undefined);
	assert.deepStrictEqual(p.sent, []);
});

check("reports the page's background, and nothing see-through", () => {
	assert.deepStrictEqual(page().sent.filter((m) => m.cmd === 'pageColor').map((m) => m.args.color),
		['rgb(47, 49, 63)']);
	assert.deepStrictEqual(page({ background: 'rgba(0, 0, 0, 0)' }).sent.filter((m) => m.cmd === 'pageColor'), [],
		'a transparent body and html say nothing');
});

check('a gradient with nothing under it reports the average of its stops', () => {
	const colors = (options) => page(options).sent.filter((m) => m.cmd === 'pageColor').map((m) => m.args.color);
	// login_v2.css, as getComputedStyle() writes it.
	assert.deepStrictEqual(colors({
		background: 'rgba(0, 0, 0, 0)',
		image: 'linear-gradient(90deg, rgb(45, 40, 135) 0%, rgb(9, 9, 121) 35%, rgb(0, 62, 145) 100%)'
	}), ['rgb(18, 37, 134)']);
	assert.deepStrictEqual(colors({
		background: 'rgba(0, 0, 0, 0)',
		image: 'linear-gradient(rgba(255, 255, 255, 0), rgb(0, 0, 0))'
	}), ['rgb(0, 0, 0)'], 'see-through stops say nothing');
	assert.deepStrictEqual(colors({ image: 'linear-gradient(rgb(255, 255, 255), rgb(255, 255, 255))' }),
		['rgb(47, 49, 63)'], 'a background colour comes first');
	assert.deepStrictEqual(colors({ background: 'rgba(0, 0, 0, 0)', image: 'url("x.png")' }), [],
		'a picture says nothing');
});

check('says when the page draws its own close button, and only then', () => {
	assert.deepStrictEqual(page({ closeButton: true }).sent.filter((m) => m.cmd === 'ownCloseButton').length, 1);
	assert.deepStrictEqual(page().sent.filter((m) => m.cmd === 'ownCloseButton'), [],
		'without one the native button stays');
});

check("hides the site's footer on the legal pages, and only there", () => {
	for (const path of ['/privacy', '/terms/', '/privacy.php', '/terms.html']) assert.ok(page({ path }).css().includes('footer'), path);
	for (const path of ['/', '/updates.php', '/privacy/more']) assert.ok(!page({ path }).css().includes('footer'), path);
});

check('window.empanadasApp is there, frozen, without the old deep link hook', () => {
	const app = page().window.empanadasApp;
	assert.strictEqual(app.platform, 'ios');
	assert.strictEqual(app.version, '9.9.9');
	assert.strictEqual(typeof app.haptic, 'function');
	assert.strictEqual(app.onDeepLink, undefined);
	assert(Object.isFrozen(app));
});

check('passes a Spin achievement on to the app, quiet only when asked', () => {
	const p = page();
	p.window.empanadasApp.achievement('first_spin');
	p.window.empanadasApp.achievement('ten_burnt', true);
	p.window.empanadasApp.achievement(42, 'yes');
	assert.deepStrictEqual(p.sent.filter((m) => m.cmd === 'achievement').map((m) => [m.args.id, m.args.quiet]),
		[['first_spin', false], ['ten_burnt', true], ['42', false]]);
});

check('asks the app for a fresh copy of Tower on a Versus version mismatch', () => {
	const p = page();
	p.window.empanadasApp.refreshGame('vs=abcdefgh12345678');
	p.window.empanadasApp.refreshGame();
	assert.deepStrictEqual(p.sent.filter((m) => m.cmd === 'refreshGame').map((m) => m.args.query),
		['vs=abcdefgh12345678', '']);
});

// FrameRate.swift's frame cap, on a screen that calls back when `frame` says.
function capped(fps, screenFps) {
	const swift = fs.readFileSync(path.join(__dirname, '..', 'ios', 'Empanadas', 'Web', 'FrameRate.swift'), 'utf8');
	const shim = /static let shim = """\n([\s\S]*?)\n\s*"""/.exec(swift)[1];
	let waiting = [];
	const sandbox = { requestAnimationFrame: (cb) => waiting.push(cb), cancelAnimationFrame() {}, setTimeout };
	sandbox.window = sandbox;
	vm.createContext(sandbox);
	vm.runInContext('(' + shim + ')(' + fps + ', ' + screenFps + ');', sandbox);
	return {
		window: sandbox,
		frame(t) {
			const due = waiting;
			waiting = [];
			due.forEach((cb) => cb(t));
		}
	};
}

check('the frame cap draws every other frame of a 60 Hz screen at 30', () => {
	const p = capped(30, 60);
	const drawn = [];
	const draw = (t) => {
		drawn.push(Math.round(t));
		p.window.requestAnimationFrame(draw);
	};
	p.window.requestAnimationFrame(draw);
	for (let i = 0; i < 6; i++) p.frame(i * 1000 / 60);
	assert.deepStrictEqual(drawn, [0, 33, 67]);
});

check('under the frame cap, a frame cancelled by another in the same one never runs', () => {
	const p = capped(30, 60);
	const ran = [];
	let second = 0;
	p.window.requestAnimationFrame(() => {
		ran.push('first');
		p.window.cancelAnimationFrame(second);
	});
	second = p.window.requestAnimationFrame(() => ran.push('second'));
	p.window.cancelAnimationFrame(p.window.requestAnimationFrame(() => ran.push('third')));
	p.frame(0);
	p.frame(100);
	assert.deepStrictEqual(ran, ['first']);
});

if (failures.length) {
	console.error('\n' + failures.length + ' failed');
	process.exit(1);
}
