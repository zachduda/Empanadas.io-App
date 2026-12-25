'use strict';

// format.js and chart.js are ES modules for the app's page, so they are loaded here from source.

const assert = require('assert');
const fs = require('fs');
const path = require('path');

const failures = [];

async function check(what, fn) {
	try {
		await fn();
		console.log('  ok    ' + what);
	} catch (err) {
		failures.push(what + ': ' + err.message);
		console.log('  FAIL  ' + what + ' - ' + err.message);
	}
}

(async () => {
	const source = (name) => fs.readFileSync(path.join(__dirname, '..', 'shell', 'js', name), 'utf8');
	const asUrl = (code) => 'data:text/javascript,' + encodeURIComponent(code);
	const formatUrl = asUrl(source('format.js'));
	const format = await import(formatUrl);
	// Without dom.js, which needs a page: only the chart's sums are tested.
	const chart = await import(asUrl(source('chart.js').replace(/^import .* from '\.\/dom\.js';$/m, '').replace("'./format.js'", JSON.stringify(formatUrl))));

	await check("Goop's Galaxy only for players the site lets in", () => {
		const { openGames } = format;
		assert.deepStrictEqual(openGames({ goop: { high: 0 } }), ['spin', 'flappy', 'tower', 'goop']);
		for (const d of [null, undefined, {}, { goop: null }]) assert.deepStrictEqual(openGames(d), ['spin', 'flappy', 'tower']);
	});

	await check('how long ago counts hours, and never says "yesterday" or "last year"', () => {
		const { ago } = format;
		const now = Date.UTC(2026, 11, 25, 12);
		const HOUR = 3600000;
		assert.strictEqual(ago(0, now), 'never');
		assert.strictEqual(ago(now - 20000, now), 'just now');
		assert.strictEqual(ago(now - 5 * 60000, now), '5 minutes ago');
		assert.strictEqual(ago(now - HOUR, now), '1 hour ago');
		assert.strictEqual(ago(now - 24 * HOUR, now), '1 day ago');
		assert.strictEqual(ago(now - 23.8 * HOUR, now), '1 day ago', '24 hours ago');
		assert.strictEqual(ago(now - 360 * 24 * HOUR, now), '1 year ago');
		assert.strictEqual(ago(now - 800 * 24 * HOUR, now), '2 years ago');
	});

	await check('the spin chart counts real days, and what was gained from the day before the range', () => {
		const now = new Date(2026, 11, 25, 15);
		const all = chart.points([
			{ date: '2026-12-25', spins: 1000 }, { date: '2026-12-10', spins: 400 }, { date: 'nonsense', spins: 9 }, { date: '2026-12-20', spins: 700 }, { date: '2026-12-22', spins: 650 }
		]);
		assert.deepStrictEqual(all.map((p) => p.total), [400, 700, 650, 1000], 'not in order of day');
		assert.deepStrictEqual(all.map((p) => p.gained), [0, 300, 0, 350], 'a total that went down counts as a loss');
		assert.deepStrictEqual(chart.inRange(all, 7, now).map((p) => p.total), [700, 650, 1000]);
		assert.strictEqual(chart.gained(all, 7, now), 600, 'not counted from the last total before the week');
		assert.strictEqual(chart.gained(all, 4, now), 300);
		assert.strictEqual(chart.gained(all, Infinity, now), 600);
		assert.deepStrictEqual(chart.inRange(all, 7, new Date(2027, 1, 1)), []);
		assert.strictEqual(chart.gained(all, 7, new Date(2027, 1, 1)), 0);
		assert.deepStrictEqual(chart.points(null), []);
		assert.strictEqual(chart.gained([], 7), 0);
	});

	await check('pumpkins only in September and October, by the clock in New York', () => {
		const { pumpkinSeason } = format;
		assert.strictEqual(pumpkinSeason(new Date('2026-09-01T04:00:00Z')), true, 'midnight on 1 September in New York');
		assert.strictEqual(pumpkinSeason(new Date('2026-09-01T03:59:00Z')), false, 'still 31 August in New York');
		assert.strictEqual(pumpkinSeason(new Date('2026-10-15T12:00:00Z')), true);
		assert.strictEqual(pumpkinSeason(new Date('2026-11-01T03:30:00Z')), true, 'November in UTC, still October in New York');
		assert.strictEqual(pumpkinSeason(new Date('2026-11-01T04:30:00Z')), false, 'November in New York');
		assert.strictEqual(pumpkinSeason(new Date('2026-11-24T12:00:00Z')), false);
		assert.strictEqual(pumpkinSeason(new Date('2027-03-01T12:00:00Z')), false);
	});

	await check('the screens ask the clock, not the answer, for pumpkins', () => {
		for (const screen of ['home.js', 'profile.js']) {
			const code = fs.readFileSync(path.join(__dirname, '..', 'shell', 'js', 'screens', screen), 'utf8');
			assert(/pumpkinSeason\(\)/.test(code), screen + ' no longer asks pumpkinSeason()');
			assert(!/pumpkin_season|\|\|\s*(d|stats)\.pumpkins\)/.test(code), screen + ' shows pumpkins out of season again');
		}
	});

	if (failures.length) {
		console.error('\n' + failures.length + ' format test(s) failed');
		process.exit(1);
	}
})();
