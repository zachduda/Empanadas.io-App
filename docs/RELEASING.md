# Releasing

Why the checks exist and what they protect is in [SECURITY.md](../SECURITY.md).
This is the procedure.

## Cutting a release

The updater reads the GitHub API directly, so it only needs the assets attached
to a **published** (not draft) release whose tag matches the version in
`package.json`.

1. Bump `version` in `package.json`.
2. `npm run build` — produces `dist/empanadas.io-Setup-<version>.exe`.
3. Sign the installer. The updater refuses anything without a valid Authenticode
   signature naming `Empanadas.io`, or matching a pinned thumbprint if one is
   set.
4. `gpg --detach-sign dist/empanadas.io-Setup-<version>.exe`
5. Publish a release tagged `v<version>` with **both** the `.exe` and the
   `.exe.sig` attached. Once `release-keys.json` exists, a release without the
   `.sig` will not install.

Upload with **no spaces in the filename**. GitHub rewrites spaces in asset names
to dots, which breaks anything expecting an exact filename. The `artifactName`
setting in `package.json` produces dash-separated names so this cannot happen;
`npm test` checks it.

## Release signing

`updater.js` verifies a detached OpenPGP signature over the downloaded asset
against keys pinned in `release-keys.json`. That file ships inside the app, so
nobody can turn the check off remotely — removing it would break the app's own
code signature.

**The check is skipped until `release-keys.json` exists.** Without it the
updater logs a warning and carries on, and `npm test` prints a reminder. To
enable it:

```sh
gpg --export --armor <your release key id> > key.asc
node scripts/import-release-key.js key.asc     # writes release-keys.json
rm key.asc
```

Check the printed fingerprint against `gpg --fingerprint` and commit
`release-keys.json`. Only the public half is ever read or written.

Supported: RSA keys with SHA-256/384/512, binary `.sig` or armored `.asc`.
SHA-1 signatures are rejected.

> The 1.10.8 release was already signed this way — `dist/*.exe.sig` is a real
> detached signature from key
> `3BFF B247 6A7A 02BE 2600 948B 1388 2805 6A80 F9DE`. The updater had no way to
> check it until now. If that is still the release key, importing it is the only
> step left.

## Pinning the signing certificate

By default the Windows check accepts any Authenticode certificate whose subject
contains `Empanadas.io`, which is weaker than it looks: a certificate issued to
someone else with that string in its subject would pass. Pinning fixes that.

```sh
node scripts/thumbprint.js dist/empanadas.io-Setup-<version>.exe   # Windows
node scripts/thumbprint.js "dist/mac-arm64/Empanadas.io.app"       # macOS
```

It prints the values to paste into `CONFIG` (`pinnedThumbprints` on Windows,
`macTeamId` on macOS). Run it against an artifact **you** just signed — reading
the value off a download would pin whatever signed the download, which is the
thing the pin exists to catch.

During a certificate rollover keep both the old and the new thumbprint in the
list, so clients still on the previous release accept either.

## macOS

The app runs on macOS: it has an application menu (so Cmd+Q/W/C/V work), the
window hides its traffic lights (`titleBarStyle: 'hidden'` plus
`setWindowButtonVisibility(false)`) in favour of the app's own controls, clicking the
dock icon reopens a closed window, and `empanadas-io://` links arrive through
`open-url`.

Updates have a macOS path: the updater picks the
`empanadas.io-<version>-mac-<arch>.zip` asset matching `process.arch`, unpacks
it with `ditto`, verifies it with `codesign --verify --deep --strict` plus a
pinned Team ID and a Gatekeeper assessment, then hands off to a script that
waits for the app to exit, swaps the bundle and reopens it. The swap moves the
old bundle aside rather than deleting it, so a failure part-way through leaves a
working app rather than an empty `/Applications` entry.

Still missing before a macOS release:

- **Signing and notarization.** `build.mac` is configured for the hardened
  runtime with `build/entitlements.mac.plist`, but a distributable build needs a
  Developer ID Application certificate, an Apple Developer Program membership,
  and a macOS runner. `npm run build:mac` on any other platform silently skips
  signing, and an unsigned build is Gatekeeper-blocked on other people's Macs.
  On Apple Silicon it is worse than blocked: a downloaded arm64 app with no
  real signature is "damaged" and can only be thrown away. See [CI](#ci).
- **A pinned Team ID.** Until `CONFIG.macTeamId` is set, the macOS updater
  declines up front and points at the download page, because it cannot tell
  whose signature it would be looking at.
- **One run on a real Mac.** See *Untested paths* in [SECURITY.md](../SECURITY.md).

### Passkeys and iCloud Keychain (optional)

`npm run build:mac:passkeys` builds `native/macpasskey` (a universal N-API
addon) and signs with `build/entitlements.mac.passkeys.plist`, which adds
`webcredentials:empanadas.io` and the `MWBT4TC7JN.io.empanadas.app` keychain
group shared with the iOS app. Message Backup then opens with the Mac's own
passkey sheet (macOS 15 or later) and from the iOS app's iCloud Keychain copy.
Those entitlements need a Developer ID provisioning profile for
`io.empanadas.app` with Associated Domains enabled, saved as
`build/embedded.provisionprofile` (not committed); without it macOS refuses to
launch the app, so the script stops first. Any other build has no entitlements
for it, and the app uses the browser for passkeys instead.

`icon.png` is 570×570, so the generated `.icns` is upscaled at 512 and 1024.
Replacing it with a 1024×1024 source would sharpen the dock icon.

## Tests

`npm test` runs syntax checks on the main-process files, assertions that the
hardening settings in `main.js` and `updater.js` are still in place, packaging
config checks, and the `lib/pgp.js` and `updater.js` suites. It also prints a
note for each trust step not yet completed (no release key, no thumbprint, no
Team ID).

The browser tests in `test/splash.test.js` need a Chromium and skip themselves
without one. To run them locally:

```sh
npm install --no-save playwright-core
npx playwright install chromium
npm test
```

CI installs that browser, so those assertions run on every push and PR.

## CI

`.github/workflows/node.js.yml` validates every push and PR, then builds an
unsigned Windows installer and ad-hoc signed macOS apps and attaches them to the
run (the macOS disk images only). Download them from the run's **Artifacts**
section; they are kept for 2 days, since each run's are a few hundred MB and
the account's Actions artifact storage is limited. A change only to the iOS
app (`ios/`, apart from `bridge.js`, which `npm test` checks) does not run it.

CI deliberately does not publish. It passes `--publish never`, because
electron-builder otherwise detects CI and implicitly tries to upload to the
GitHub release — which fails the build when no token is set and, when a token
*is* set, will attempt to add assets to an existing release. Releases stay a
manual, signed step.

CI artifacts are not release-signed, so the updater will refuse to install them.
They are for checking that a change packages and launches, not for distribution.

The macOS apps are ad-hoc signed (signed, but by no one in particular) because
Apple Silicon will not run a downloaded native app without a signature. It
calls one "damaged" and offers only the Trash. Electron's arm64 binaries come
with just the linker's signature, which is not enough. Intel builds never
showed this because unsigned x86_64 code may still run, under Rosetta. The
macOS job checks both apps with `codesign --verify --deep --strict` and starts
the arm64 one, so an unsigned or unlaunchable build fails CI instead of
reaching a Mac.

To open one: drag it to Applications and open it. macOS says it "could not
verify" the app; click **Done**, then **System Settings › Privacy & Security ›
Open Anyway**. Or clear the quarantine flag yourself:

```sh
xattr -dr com.apple.quarantine /Applications/empanadas.io.app
```

Hardened runtime is switched off for these builds only. With it on, library
validation rejects frameworks that have no Team ID, and ad-hoc signatures never
have one. Release builds signed with a Developer ID keep it on.
