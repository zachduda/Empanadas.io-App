'use strict';

// The unread count over the taskbar button on Windows, drawn as raw pixels (BGRA, premultiplied). Plain Node.

const SIZE = 32;
const RED = [38, 38, 220];

const GLYPHS = {
	0: ['111', '101', '101', '101', '111'],
	1: ['010', '110', '010', '010', '111'],
	2: ['111', '001', '111', '100', '111'],
	3: ['111', '001', '111', '001', '111'],
	4: ['101', '101', '111', '001', '001'],
	5: ['111', '100', '111', '001', '111'],
	6: ['111', '100', '111', '101', '111'],
	7: ['111', '001', '010', '010', '010'],
	8: ['111', '101', '111', '101', '111'],
	9: ['111', '101', '111', '001', '111'],
	'+': ['000', '010', '111', '010', '000']
};

function badgeText(count) {
	const n = Math.floor(Number(count));
	if (!(n > 0)) return '';
	return n > 9 ? '9+' : String(n);
}

// Null when there is nothing to show.
function badgeBitmap(count) {
	const text = badgeText(count);
	if (!text) return null;
	const pixels = Buffer.alloc(SIZE * SIZE * 4);
	const middle = (SIZE - 1) / 2;
	for (let y = 0; y < SIZE; y++) {
		for (let x = 0; x < SIZE; x++) {
			const cover = Math.max(0, Math.min(1, SIZE / 2 - Math.hypot(x - middle, y - middle)));
			const at = (y * SIZE + x) * 4;
			for (let c = 0; c < 3; c++) pixels[at + c] = Math.round(RED[c] * cover);
			pixels[at + 3] = Math.round(255 * cover);
		}
	}
	const scale = text.length > 1 ? 3 : 4;
	const width = (text.length * 4 - 1) * scale;
	const left = Math.round((SIZE - width) / 2);
	const top = Math.round((SIZE - 5 * scale) / 2);
	[...text].forEach((char, i) => GLYPHS[char].forEach((row, gy) => [...row].forEach((bit, gx) => {
		if (bit !== '1') return;
		for (let dy = 0; dy < scale; dy++) {
			const from = ((top + gy * scale + dy) * SIZE + left + (i * 4 + gx) * scale) * 4;
			pixels.fill(255, from, from + scale * 4);
		}
	})));
	return pixels;
}

module.exports = { SIZE, badgeText, badgeBitmap };
