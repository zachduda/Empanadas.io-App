'use strict';

// What run.js and platform.js share.

const { execFileSync } = require('child_process');
const path = require('path');

const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function until(what, fn, timeout = 20000) {
	const end = Date.now() + timeout;
	let last;
	while (Date.now() < end) {
		try {
			last = await fn();
			if (last) return last;
		} catch (err) {
			last = err;
		}
		await wait(200);
	}
	throw new Error('timed out waiting for ' + what + (last instanceof Error ? ': ' + last.message : ''));
}

function certificate(dir) {
	execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', path.join(dir, 'key.pem'),
		'-out', path.join(dir, 'cert.pem'), '-days', '2', '-subj', '/CN=empanadas.io',
		'-addext', 'subjectAltName=DNS:empanadas.io,DNS:api.empanadas.io'], { stdio: 'ignore' });
}

// One failing step doesn't stop the rest, nor, given a limit, does one that never ends.
function createSteps({ limit = 0, onFail = () => {} } = {}) {
	const results = [];
	return {
		results,
		step: async (name, fn) => {
			const started = Date.now();
			try {
				const work = fn();
				await (limit ? Promise.race([work, wait(limit).then(() => { throw new Error('still going after ' + limit / 1000 + 's'); })]) : work);
				results.push(['ok', name]);
				console.log('  ok    ' + name + ' (' + (Date.now() - started) + 'ms)');
			} catch (err) {
				results.push(['FAIL', name, err]);
				console.log('  FAIL  ' + name + ' - ' + (err && err.stack || err));
				try { onFail(results.length); } catch { /* no picture then */ }
			}
		}
	};
}

module.exports = { wait, until, certificate, createSteps };
