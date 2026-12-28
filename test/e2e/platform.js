'use strict';

// What only a real Mac or Windows PC can show: the system's buttons in the title bar, the material behind the sidebar, the Dock or taskbar, links from another
// process, and closing. For CI (.github/workflows/node.js.yml), so against the fake site with stand-ins for the games: no checkout of the site.
// Pictures go to E2E_OUT (default: test/e2e/out).
//
//   npm run e2e:platform

const assert = require('assert');
const { execFileSync, spawn } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { createFakeSite } = require('./fakesite');
const { wait, until, certificate, createSteps } = require('./helpers');

const root = path.join(__dirname, '..', '..');
const out = path.resolve(process.env.E2E_OUT || path.join(__dirname, 'out'));
const port = Number(process.env.E2E_PORT || 8444);
const isMac = process.platform === 'darwin';
const isWindows = process.platform === 'win32';
const material = isMac || (isWindows && Number(os.release().split('.')[2]) >= 22621);
const electron = require(path.join(root, 'node_modules', 'electron'));
const { step, results } = createSteps({ limit: 60000, onFail: (n) => screenShot('failed-' + n) });

function standIns(dir) {
	for (const name of ['spin', 'flappy', 'tower', 'goop']) {
		fs.writeFileSync(path.join(dir, name + '.html'), '<!doctype html><title>' + name + '</title><body style="background:#2b6cb0">' + name + '</body>');
	}
}

// The whole screen, as the system draws it: a page's own screenshot has nothing behind it.
function screenShot(name) {
	const file = path.join(out, name + '.png');
	if (isMac) {
		execFileSync('screencapture', ['-x', file]);
	} else if (isWindows) {
		execFileSync('powershell', ['-NoProfile', '-Command', 'Add-Type -AssemblyName System.Windows.Forms, System.Drawing; '
			+ '$b = [System.Windows.Forms.SystemInformation]::VirtualScreen; $p = New-Object System.Drawing.Bitmap $b.Width, $b.Height; '
			+ '[System.Drawing.Graphics]::FromImage($p).CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size); '
			+ "$p.Save('" + file.replace(/'/g, "''") + "')"]);
	} else {
		return null;
	}
	return file;
}

async function main() {
	const { _electron } = require('playwright');
	fs.mkdirSync(out, { recursive: true });
	const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'empanadas-platform-'));
	const siteDir = path.join(tmp, 'site');
	fs.mkdirSync(siteDir);
	standIns(siteDir);
	certificate(tmp);
	const site = createFakeSite({ siteDir, certDir: tmp });
	await site.listen(port);

	const env = Object.assign({}, process.env, { E2E_PORT: String(port), E2E_USER_DATA: path.join(tmp, 'userData'), ELECTRON_ENABLE_LOGGING: '1', EMPANADAS_RESOURCES: 'off' });
	const asRoot = typeof process.getuid === 'function' && process.getuid() === 0;
	const flags = asRoot ? ['--no-sandbox'] : [];
	const entry = path.join(__dirname, 'app');
	const start = async () => {
		const app = await _electron.launch({ executablePath: electron, args: [...flags, entry, '--no-update'], env, colorScheme: null });
		const win = await app.firstWindow();
		await win.waitForURL(/^app:\/\/shell\//, { timeout: 40000 });
		return { app, win };
	};
	let { app, win } = await start();
	const consoleErrors = [];
	win.on('pageerror', (err) => consoleErrors.push(String(err)));

	const window = (code, arg) => app.evaluate(({ BrowserWindow }, [body, value]) =>
		new Function('w', 'arg', body)(BrowserWindow.getAllWindows().find((x) => x.webContents.getURL().startsWith('app://shell')), value), [code, arg]);
	// As the system does it: another copy of the app is started with the link, and hands it over.
	const secondCopy = (args, options = {}) => new Promise((resolve, reject) => {
		const child = spawn(electron, args, Object.assign({ env, stdio: 'ignore' }, options));
		const late = setTimeout(() => {
			screenShot('second-copy');
			child.kill();
			reject(new Error('the second copy did not hand over and end: ' + args.join(' ')));
		}, 20000);
		child.once('error', reject);
		child.once('exit', (code) => { clearTimeout(late); resolve(code); });
	});
	const openLink = (link) => (isMac ? app.evaluate(({ app: a }, url) => a.emit('open-url', { preventDefault() {} }, url), link) : secondCopy([...flags, entry, link]));
	const game = () => win.evaluate(() => window.native.games.state());
	// The bar's own height and the last button in it, and where the system's buttons leave off.
	const bar = () => win.evaluate(() => {
		const wco = navigator.windowControlsOverlay;
		const free = wco && wco.visible ? wco.getTitlebarAreaRect() : null;
		const box = document.querySelector('.titlebar').getBoundingClientRect();
		const buttons = [...document.querySelectorAll('.titlebar-trail button')].map((b) => b.getBoundingClientRect().right);
		return { height: box.height, buttons: Math.max(0, ...buttons), free: free && { right: free.right, height: free.height } };
	});
	const barFits = async () => {
		const b = await until('the system\'s buttons to be as tall as the bar', async () => {
			const now = await bar();
			return now.free && Math.abs(now.free.height - now.height) <= 1.5 && now;
		}).catch(async () => assert.fail('the bar and the system\'s buttons differ: ' + JSON.stringify(await bar())));
		assert.ok(b.buttons <= b.free.right, 'the app\'s buttons are under the system\'s: ' + JSON.stringify(b));
	};

	// Drawn, with nothing over it and what plays once done.
	const settled = async () => {
		await until('the page to settle', () => win.evaluate(() => !document.querySelector('.about-messages') && !document.querySelector('.toast')
			&& !document.getAnimations().some((a) => a.playState === 'running' && a.effect.getTiming().iterations !== Infinity)));
		await win.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
		await wait(500);
	};

	console.log(os.type() + ' ' + os.release() + ', material: ' + material);

	await step('a sign-in link from another process signs the app in', async () => {
		await win.waitForSelector('.welcome', { timeout: 20000 });
		await win.click('text=Yup! Sign In');
		const [address] = await until('the browser to open', async () => { const all = await app.evaluate(() => global.__e2eOpened); return all.length && all; });
		await openLink('empanadas-io://signin?code=' + site.mint(new URL(address).searchParams.get('challenge')));
		await win.waitForSelector('.greeting', { timeout: 20000 });
		await win.click('.about-messages .about-done');
	});

	await step('links open the app\'s screens', async () => {
		await openLink('empanadas-io://friends');
		await win.waitForSelector('.nav-item[aria-current="page"]:has-text("Friends")');
		await openLink('empanadas-io://home');
		await win.waitForSelector('.home .chart');
	});

	if (isWindows) {
		await step('the caption buttons are as tall as the title bar and clear of its buttons', barFits);

		await step('and still are zoomed in', async () => {
			for (let i = 0; i < 2; i++) await app.evaluate(({ Menu }) => Menu.getApplicationMenu().items.find((x) => x.label === 'View').submenu.items.find((x) => x.label === 'Zoom In').click());
			await until('the zoom', () => window('return w.webContents.getZoomFactor() > 1.1;'));
			await barFits();
			screenShot('platform-zoomed');
		});
	}

	if (isMac) {
		await step('the traffic lights are in the middle of the title bar and clear of the name', async () => {
			const lights = await window('return w.getWindowButtonPosition();');
			const { height, left } = await win.evaluate(() => ({ height: document.querySelector('.titlebar').offsetHeight, left: document.querySelector('.side-brand').getBoundingClientRect().left }));
			assert.ok(Math.abs(lights.y + 7 - height / 2) <= 2, JSON.stringify({ lights, height }));
			assert.ok(left >= lights.x + 54, 'the name starts at ' + left);
		});
	}

	await step(material ? 'the system\'s material shows through the sidebar of a maximized window, light and dark' : 'the sidebar has its own colour without a system material', async () => {
		await window('w.maximize();');
		const sidebar = await win.evaluate(() => ({ material: document.documentElement.classList.contains('material'), colour: getComputedStyle(document.getElementById('sidebar')).backgroundColor }));
		assert.strictEqual(sidebar.material, material);
		assert.strictEqual(sidebar.colour === 'rgba(0, 0, 0, 0)', material, 'the sidebar is ' + sidebar.colour);
		for (const theme of ['light', 'dark']) {
			await app.evaluate(({ nativeTheme }, t) => { nativeTheme.themeSource = t; }, theme);
			await window('w.show(); w.focus(); w.moveTop();');
			assert.strictEqual(await win.evaluate(() => (matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light')), theme);
			await settled();
			const file = screenShot('platform-' + theme);
			if (!file) continue;
			// The strip under the sidebar's last section, where nothing is drawn.
			const spot = await win.evaluate(() => {
				const box = document.querySelector('.nav-spacer').getBoundingClientRect();
				const at = { x: box.left + box.width / 2, y: box.top + box.height / 2 };
				return document.elementFromPoint(at.x, at.y).closest('.sidebar') && at;
			});
			assert.ok(spot, 'something is over the sidebar');
			const colour = await app.evaluate(({ nativeImage, screen, BrowserWindow }, [picture, at]) => {
				const w = BrowserWindow.getAllWindows().find((x) => x.webContents.getURL().startsWith('app://shell'));
				const image = nativeImage.createFromPath(picture);
				const { width } = image.getSize();
				const scale = width / screen.getPrimaryDisplay().size.width;
				const b = w.getContentBounds();
				const zoom = w.webContents.getZoomFactor();
				const pixel = image.crop({ x: Math.round((b.x + at.x * zoom) * scale), y: Math.round((b.y + at.y * zoom) * scale), width: 1, height: 1 }).toBitmap();
				return [pixel[2], pixel[1], pixel[0]];
			}, [file, spot]);
			const light = (colour[0] + colour[1] + colour[2]) / 3;
			console.log('        ' + theme + ' sidebar: rgb(' + colour.join(', ') + ')');
			assert.ok(theme === 'light' ? light > 170 : light > 8 && light < 100, theme + ' sidebar is rgb(' + colour.join(', ') + ')');
		}
		await app.evaluate(({ nativeTheme }) => { nativeTheme.themeSource = 'system'; });
		if (isWindows) await barFits();
		await window('w.unmaximize();');
	});

	if (isMac) {
		await step('the Dock has a badge, and plays a game from its menu', async () => {
			await until('a badge', () => app.evaluate(({ app: a }) => Number(a.dock.getBadge()) > 0));
			const labels = await app.evaluate(({ app: a }) => a.dock.getMenu().items.map((i) => i.label));
			assert.strictEqual(labels.length, 4);
			assert.ok(labels.every((l) => l.startsWith('Play ')), labels.join(', '));
			await app.evaluate(({ app: a }) => a.dock.getMenu().items.find((i) => i.label.includes('Flappy')).click());
			await until('Flappy to open', async () => { const g = await game(); return g && g.name === 'flappy'; });
			assert.match(await app.evaluate(({ app: a }) => a.dock.getMenu().items[0].label), /Flappy/, 'the last played is not first');
		});
	}

	if (isWindows) {
		await step('the taskbar has a badge, and plays a game from the jump list', async () => {
			await app.evaluate(({ app: a, BrowserWindow }) => {
				global.seen = { tasks: null, badge: '' };
				const w = BrowserWindow.getAllWindows()[0];
				const setTasks = a.setUserTasks;
				const setOverlay = w.setOverlayIcon;
				a.setUserTasks = (tasks) => { const ok = setTasks.call(a, tasks); global.seen.tasks = { tasks, ok }; return ok; };
				w.setOverlayIcon = (icon, text) => { if (icon && !icon.isEmpty()) global.seen.badge = text; return setOverlay.call(w, icon, text); };
			});
			await win.click('[aria-label="Refresh"]');
			assert.match(await until('a badge', () => app.evaluate(() => global.seen.badge)), /^[1-9]\d* unread$/);
			await openLink('empanadas-io://play/tower');
			await until('Tower to open', async () => { const g = await game(); return g && g.name === 'tower'; });
			const { tasks, ok } = await until('the jump list', () => app.evaluate(() => global.seen.tasks));
			assert.ok(ok, 'Windows refused the jump list');
			assert.strictEqual(tasks.length, 4);
			assert.match(tasks[0].title, /Tower/, 'the last played is not first');
			const flappy = tasks.find((t) => /Flappy/.test(t.title));
			assert.strictEqual(path.resolve(flappy.program).toLowerCase(), path.resolve(electron).toLowerCase());
			// Run from source, the app's folder comes first, and under Playwright what it takes for that is one of Playwright's own arguments.
			assert.match(flappy.arguments, /^"[^"]+" empanadas-io:\/\/play\/flappy$/);
			await secondCopy([flappy.arguments.replace(/^"[^"]+"/, () => '"' + entry + '"')], { windowsVerbatimArguments: true });
			await until('Flappy to open', async () => { const g = await game(); return g && g.name === 'flappy'; });
		});
	}

	await step('a game fills the window under the title bar, and all of it in full screen', async () => {
		const open = await game();
		if (!open || open.name !== 'flappy') await win.evaluate(() => window.native.games.play('flappy'));
		const placed = () => window('const v = w.contentView.children.find((x) => x.webContents && x.webContents.getURL().includes("/flappy")); return v && { view: v.getBounds(), size: w.getContentSize(), zoom: w.webContents.getZoomFactor() };');
		const at = await until('the game', placed);
		assert.strictEqual(at.view.y, Math.round(44 * at.zoom));
		assert.deepStrictEqual([at.view.width, at.view.y + at.view.height], at.size);
		await window('w.setFullScreen(true);');
		await until('full screen', async () => { const p = await placed(); return await window('return w.isFullScreen();') && p.view.y === 0 && p.view.height === p.size[1]; });
		await window('w.setFullScreen(false);');
		await until('the bar back', async () => (await placed()).view.y > 0);
		await win.evaluate(() => window.native.games.close());
		await until('the game to close', async () => !(await game()));
	});

	await step(isMac ? 'closing the window leaves the app running, and its Dock icon opens it again' : 'closing the window ends the app', async () => {
		const gone = new Promise((resolve) => app.process().once('exit', resolve));
		if (isMac) {
			await window('setImmediate(() => w.close());');
			await until('the window to close', () => app.evaluate(({ BrowserWindow }) => !BrowserWindow.getAllWindows().length));
			await app.evaluate(({ app: a }) => a.emit('activate', {}, false));
			await until('a new window', () => app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().some((w) => w.isVisible())));
			await app.close();
		} else {
			await window('setImmediate(() => w.close());').catch(() => {});
			assert.strictEqual(await Promise.race([gone, wait(20000).then(() => 'still running')]), 0);
		}
	});

	if (isWindows) {
		await step('started again, the caption buttons fit the zoom that was kept', async () => {
			({ app, win } = await start());
			await win.waitForSelector('.welcome, .greeting', { timeout: 20000 });
			assert.ok(await window('return w.webContents.getZoomFactor() > 1.1;'), 'the zoom was not kept');
			await barFits();
			await app.close();
		});
	}

	await site.close();
	fs.rmSync(tmp, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });

	const failed = results.filter((r) => r[0] === 'FAIL');
	for (const line of consoleErrors) console.log('page error: ' + line);
	console.log('\n' + (results.length - failed.length) + ' of ' + results.length + ' platform steps passed; pictures in ' + out);
	process.exit(failed.length || consoleErrors.length ? 1 : 0);
}

main().catch((err) => {
	console.error(err);
	process.exit(1);
});
