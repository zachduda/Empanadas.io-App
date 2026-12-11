'use strict';

// shell/ must have LF endings: its hash ("from") has to match what the site serves, or the signed set is refused.
const fs = require('fs');
const path = require('path');

const TEXT = /\.(html|js|mjs|css|json|svg)$/i;

function crlfFiles(dir) {
	const found = [];
	const walk = (at, prefix) => {
		for (const entry of fs.readdirSync(at, { withFileTypes: true })) {
			const rel = prefix ? prefix + '/' + entry.name : entry.name;
			const full = path.join(at, entry.name);
			if (entry.isDirectory()) walk(full, rel);
			else if (entry.isFile() && TEXT.test(entry.name) && fs.readFileSync(full).includes('\r\n')) found.push(rel);
		}
	};
	walk(dir, '');
	return found;
}

function assertLf(dir) {
	const bad = crlfFiles(dir);
	if (bad.length) {
		throw new Error(bad.length + ' file(s) in shell/ have CRLF line endings (e.g. ' + bad[0] + '). ' +
			'Run: git add --renormalize . && git checkout -- shell');
	}
}

// electron-builder beforePack hook.
module.exports = async function beforePack() {
	assertLf(path.join(__dirname, '..', 'shell'));
};
module.exports.crlfFiles = crlfFiles;
module.exports.assertLf = assertLf;
