'use strict';

const assert = require('assert');
const { SIZE, badgeText, badgeBitmap } = require('../lib/badge');

assert.deepStrictEqual([0, -1, NaN, 1, 9, 10, 250].map(badgeText), ['', '', '', '1', '9', '9+', '9+']);
assert.strictEqual(badgeBitmap(0), null);
for (const n of [1, 9, 12]) {
	const pixels = badgeBitmap(n);
	assert.strictEqual(pixels.length, SIZE * SIZE * 4);
	assert.strictEqual(pixels[3], 0, 'the corner is not clear');
	assert.ok(pixels.includes(Buffer.from([255, 255, 255, 255])), 'no digit');
	for (let i = 0; i < pixels.length; i += 4) assert.ok(pixels[i] <= pixels[i + 3] && pixels[i + 2] <= pixels[i + 3], 'not premultiplied');
}
console.log('  ok    the taskbar badge');
