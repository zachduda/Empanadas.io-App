'use strict';

// Small JSON files written aside and renamed, so a crash mid-write can't leave half a file.
// Readers cope with a missing or unreadable file.

const fs = require('fs');
const path = require('path');

function read(file, fallback = null) {
	try {
		return JSON.parse(fs.readFileSync(file, 'utf8'));
	} catch (err) {
		return fallback;
	}
}

function write(file, value) {
	const temp = file + '.' + process.pid + '.tmp';
	try {
		fs.mkdirSync(path.dirname(file), { recursive: true });
		fs.writeFileSync(temp, JSON.stringify(value));
		fs.renameSync(temp, file);
		return true;
	} catch (err) {
		remove(temp);
		return false;
	}
}

function remove(file) {
	try {
		fs.rmSync(file, { force: true });
	} catch (err) {
		// Already gone.
	}
}

function createStore(file, defaults = {}) {
	let state = Object.assign({}, defaults, read(file, {}) || {});
	return {
		get: () => Object.assign({}, state),
		set(patch) {
			state = Object.assign({}, state, patch);
			write(file, state);
			return Object.assign({}, state);
		},
		reset() {
			state = Object.assign({}, defaults);
			remove(file);
		}
	};
}

module.exports = { read, write, remove, createStore };
