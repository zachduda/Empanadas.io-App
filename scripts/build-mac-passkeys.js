'use strict';

// The Mac release with the system passkey sheet and iCloud Keychain (lib/macpasskeys.js): builds native/macpasskey, then
// electron-builder with build/entitlements.mac.passkeys.plist and the Developer ID provisioning profile that allows them.
// Without build/embedded.provisionprofile macOS kills an app signed with those entitlements, so this refuses to run.
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..');
const profile = path.join(root, 'build', 'embedded.provisionprofile');

if (process.platform !== 'darwin') {
	console.error('build:mac:passkeys runs on macOS only.');
	process.exit(1);
}
if (!fs.existsSync(profile)) {
	console.error('No build/embedded.provisionprofile: download the Developer ID profile for io.empanadas.app (docs/RELEASING.md).');
	process.exit(1);
}

const bin = (name) => path.join(root, 'node_modules', '.bin', name);
execFileSync(bin('node-gyp'), ['rebuild', '--directory', path.join(root, 'native', 'macpasskey')], { stdio: 'inherit' });
execFileSync(bin('electron-builder'), ['--mac',
	'--config.mac.entitlements=build/entitlements.mac.passkeys.plist',
	'--config.mac.provisioningProfile=build/embedded.provisionprofile',
	...process.argv.slice(2)], { stdio: 'inherit', cwd: root });
