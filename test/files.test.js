'use strict';

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const jsonfile = require('../lib/jsonfile');
const { createImageCache } = require('../lib/imagecache');

const failures = [];
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'empanadas-files-'));

async function check(what, fn) {
	try {
		await fn();
		console.log('  ok    ' + what);
	} catch (err) {
		failures.push(what);
		console.log('  FAIL  ' + what + ' - ' + err.message);
	}
}

const DAY = 24 * 60 * 60 * 1000;
const PICTURE = 'https://empanadas.io/pfp/lg/jeff.png';
const png = (body) => new Response(body, { status: 200, headers: { 'content-type': 'image/png' } });

(async () => {
	await check('a JSON file that can\'t be replaced leaves nothing half-written beside it', () => {
		const taken = path.join(tmp, 'taken.json');
		fs.mkdirSync(path.join(taken, 'inside'), { recursive: true });
		assert.strictEqual(jsonfile.write(taken, { a: 1 }), false);
		assert.deepStrictEqual(fs.readdirSync(tmp), ['taken.json']);
		const file = path.join(tmp, 'ok.json');
		assert.strictEqual(jsonfile.write(file, { a: 1 }), true);
		assert.deepStrictEqual(jsonfile.read(file), { a: 1 });
		fs.writeFileSync(file, '{"a":');
		assert.strictEqual(jsonfile.read(file, 'nothing'), 'nothing');
	});

	await check('a picture is fetched once a day, and the old one shows without a connection', async () => {
		let now = Date.now();
		let asked = 0;
		let online = true;
		const pictures = createImageCache({ dir: path.join(tmp, 'pictures'), now: () => now, fetch: async () => {
			asked++;
			if (!online) throw new Error('offline');
			return png('picture ' + asked);
		} });
		assert.strictEqual(await pictures.get('https://example.com/a.png'), null);
		assert.strictEqual(asked, 0, 'asked another site for a picture');
		assert.strictEqual(String((await pictures.get(PICTURE)).body), 'picture 1');
		assert.strictEqual(String((await pictures.get(PICTURE)).body), 'picture 1');
		assert.strictEqual(asked, 1);
		now += 2 * DAY;
		online = false;
		assert.strictEqual(String((await pictures.get(PICTURE)).body), 'picture 1');
		assert.strictEqual(asked, 2);
	});

	await check('pictures nobody has seen for two months are let go, the rest stay', async () => {
		const dir = path.join(tmp, 'old');
		const pictures = createImageCache({ dir, fetch: async () => png('x') });
		await pictures.prune();
		await pictures.get(PICTURE);
		await pictures.get(PICTURE + '?old');
		const before = fs.readdirSync(dir);
		assert.strictEqual(before.length, 4);
		const old = before.filter((name) => name.endsWith('.json') && fs.readFileSync(path.join(dir, name), 'utf8').includes('?old')).map((name) => name.split('.')[0])[0];
		for (const name of before.filter((n) => n.startsWith(old))) fs.utimesSync(path.join(dir, name), new Date(Date.now() - 61 * DAY), new Date(Date.now() - 61 * DAY));
		await pictures.prune();
		assert.deepStrictEqual(fs.readdirSync(dir), before.filter((name) => !name.startsWith(old)));
	});

	fs.rmSync(tmp, { recursive: true, force: true });
	if (failures.length) process.exit(1);
})();
