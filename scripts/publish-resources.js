'use strict';

// Copies the app's screens (shell/) into a site checkout (default ../Empanadas-io) at html/Content/Desktop/v<SHELL_API>/, replacing what was there, with _release.json naming the app version they came from. Apps on this version or older with the same SHELL_API fetch them over the air (lib/resources.js) at next launch.
// Usage: node scripts/publish-resources.js [path/to/Empanadas-io]
// The site lists files by hash (v2/app/resources.php), so later edits there are fetched too. Run again after every app release, or the released app keeps its own newer screens. A set from other screens under the same version is used only by the build it came from ("from").
// --with-content also copies Content/Images and Content/Fonts as images/ and fonts/.
// The app uses only a set signed by a release key (release-keys.json): this writes _statement.txt, and --sign[=<key id>] signs it with gpg into _signature.sig (run where the release key is). Without --sign it prints the gpg command. Any later edit on the site needs signing again.

const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..');
const args = process.argv.slice(2);
const withContent = args.includes('--with-content');
const signArg = args.find((a) => a === '--sign' || a.startsWith('--sign='));
const siteRoot = path.resolve(args.find((a) => !a.startsWith('--')) || path.join(root, '..', 'Empanadas-io'));

const mainSrc = fs.readFileSync(path.join(root, 'main.js'), 'utf8');
const api = Number((/const SHELL_API = (\d+);/.exec(mainSrc) || [])[1]);
if (!api) throw new Error('could not find SHELL_API in main.js');
const version = require(path.join(root, 'package.json')).version;

if (!fs.existsSync(path.join(siteRoot, 'html', 'Content'))) {
	console.error('No site checkout at ' + siteRoot + ' (expected html/Content/ in it).');
	process.exit(1);
}

const target = path.join(siteRoot, 'html', 'Content', 'Desktop', 'v' + api);
const { execFileSync } = require('child_process');
const { isSafePath, revisionOfDir, statementOf } = require('../lib/resources');

function copyTree(from, to, prefix, copied) {
	for (const entry of fs.readdirSync(from, { withFileTypes: true })) {
		const rel = prefix ? prefix + '/' + entry.name : entry.name;
		const src = path.join(from, entry.name);
		if (entry.isDirectory()) {
			copyTree(src, path.join(to, entry.name), rel, copied);
		} else if (entry.isFile()) {
			if (!isSafePath(rel)) {
				console.log('  skip  ' + rel + ' (not a file the app keeps)');
				continue;
			}
			fs.mkdirSync(to, { recursive: true });
			fs.copyFileSync(src, path.join(to, entry.name));
			copied.push(rel);
		}
	}
}

require('./check-eol').assertLf(path.join(root, 'shell'));
const from = revisionOfDir(path.join(root, 'shell'));
fs.rmSync(target, { recursive: true, force: true });
fs.mkdirSync(target, { recursive: true });
const copied = [];
copyTree(path.join(root, 'shell'), target, '', copied);
if (withContent) {
	copyTree(path.join(root, 'Content', 'Images'), path.join(target, 'images'), 'images', copied);
	copyTree(path.join(root, 'Content', 'Fonts'), path.join(target, 'fonts'), 'fonts', copied);
}
fs.writeFileSync(path.join(target, '_release.json'), JSON.stringify({
	app: version, shell: api, from, publishedAt: new Date().toISOString()
}, null, '\t') + '\n');

const statementFile = path.join(target, '_statement.txt');
const signatureFile = path.join(target, '_signature.sig');
fs.writeFileSync(statementFile, statementOf({ api, app: version.slice(0, 32), from, revision: revisionOfDir(target) }));
const gpgArgs = ['--batch', '--yes', '--detach-sign', '--digest-algo', 'SHA256'];
if (signArg && signArg.includes('=')) gpgArgs.push('--local-user', signArg.split('=')[1]);
gpgArgs.push('-o', signatureFile, statementFile);
if (signArg) {
	execFileSync('gpg', gpgArgs, { stdio: 'inherit' });
	console.log('Signed: ' + path.relative(process.cwd(), signatureFile));
} else {
	console.log('Not signed, so the app keeps its own screens. Sign with the release key:\n  gpg ' + gpgArgs.join(' '));
}

console.log('Published ' + copied.length + ' files of the ' + version + ' screens to ' + path.relative(process.cwd(), target));
