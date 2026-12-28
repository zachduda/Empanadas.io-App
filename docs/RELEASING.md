# Releasing

Why the checks exist and what they protect is in [SECURITY.md](../SECURITY.md).
This is the procedure.

## Cutting a release

The updater reads the GitHub API directly, so it only needs the assets attached
to a **published** (not draft) release whose tag matches the version in
`package.json`.

1. `npm version <version> --no-git-tag-version` (sets it in `package.json` and
   `package-lock.json`).
2. `npm run build:win` makes `dist/empanadas.io-Setup-<version>.exe`, and
   `npm run build:mac` on a Mac makes `dist/empanadas.io-<version>-mac-<arch>.dmg`
   and `.zip`.
3. `gpg --detach-sign <file>` for each file you attach.
4. Publish a release tagged `v<version>` with each file **and** its `.sig`. The
   updater won't install one without the `.sig`. `dist/latest.yml` is optional:
   attached, it must be from the same build as the `.exe`, or the update is
   refused.
5. [Publish the screens](#publishing-the-screens), or apps on this version keep
   the ones they came with.

Upload with **no spaces in the filename**. GitHub rewrites spaces in asset names
to dots, which breaks anything expecting an exact filename. The `artifactName`
setting in `package.json` produces dash-separated names so this cannot happen;
`npm test` checks it.

## Release signing

`updater.js` verifies a detached OpenPGP signature over the downloaded asset
against the keys pinned in `release-keys.json` (primary
`3BFF B247 6A7A 02BE 2600 948B 1388 2805 6A80 F9DE` and its subkeys). That file
ships inside the app, so nobody can turn the check off remotely.

Changing the key takes two releases: apps only trust the keys they came with, so
ship the new key in a release signed with the old one first. To write the file:

```sh
gpg --export --armor <your release key id> > key.asc
node scripts/import-release-key.js key.asc     # writes release-keys.json
rm key.asc
```

Check the printed fingerprint against `gpg --fingerprint` and commit
`release-keys.json`. Only the public half is ever read or written.

Supported: RSA keys with SHA-256/384/512, binary `.sig` or armored `.asc`.
SHA-1 signatures are rejected.

## Publishing the screens

The screens (`shell/`) can be updated between releases, from the site (see *The
screens over the air* in [NATIVE-APP.md](NATIVE-APP.md)). With the site checked
out beside this repository:

```sh
node scripts/publish-resources.js --sign       # add =<key id> to pick the key
```

It copies `shell/` into the site's `html/Content/Desktop/v<SHELL_API>/` and signs
the list with the release key. Commit and deploy that folder. Apps ignore an
unsigned or edited copy and keep their own screens.

`npm test` fails while the site's copy is for this version but isn't this
`shell/`: publish it, or bump the version.

## Pinning the signing certificate

Windows builds are unsigned today, so `requireWindowsSignature` in `updater.js`
is off and the OpenPGP signature is what gates an install. Once they are signed,
turn it on and pin the certificate: without a pin, any certificate with
`Empanadas.io` in its subject passes, whoever it was issued to.

```sh
node scripts/thumbprint.js dist/empanadas.io-Setup-<version>.exe   # Windows
node scripts/thumbprint.js "dist/mac-arm64/Empanadas.io.app"       # macOS
```

It prints the values to paste into `CONFIG` (`pinnedThumbprints` on Windows,
`macTeamId` on macOS). Run it against a file **you** just signed: reading the
value off a download would pin whatever signed the download, which is what the
pin exists to catch.

During a certificate rollover keep both the old and the new thumbprint in the
list, so clients still on the previous release accept either.

## macOS

`build.mac` signs with the hardened runtime and `build/entitlements.mac.plist`,
then notarizes, which needs a Mac with the Developer ID Application certificate
and the Apple Developer account's credentials. On any other platform
`npm run build:mac` silently skips signing, and macOS calls a downloaded arm64
app without a signature "damaged". See [CI](#ci).

**The app doesn't update itself on macOS yet.** The Mac builds released so far
(2.0.4) are ad-hoc signed, so people have to allow them in System Settings and
there is no Team ID to check an update against: the app points to the download
page instead. Once a release is signed with the Developer ID certificate, set
`CONFIG.macTeamId` in `updater.js`. From then on a release also needs the `.zip`
of each arch with its `.sig` (a dmg can't replace the app it is opened from).

The updater then picks the `empanadas.io-<version>-mac-<arch>.zip` asset matching
`process.arch`, unpacks it with `ditto`, verifies it with `codesign --verify
--deep --strict` plus a pinned Team ID and a Gatekeeper assessment, then hands
off to a script that waits for the app to exit, swaps the bundle and reopens it.
The swap moves the old bundle aside rather than deleting it, so a failure
part-way through leaves a working app rather than an empty `/Applications` entry.
None of this has run on a real Mac yet.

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

`npm test` runs syntax checks, assertions that the hardening settings are still in
place, packaging config checks and the unit tests. It also prints a note for each
trust step not yet completed (no thumbprint, no Team ID). CI runs it.

`npm run e2e` drives the whole app against a stand-in for the site. CI doesn't run
it (it needs the site's files), so run it before a release. See *Testing* in
[NATIVE-APP.md](NATIVE-APP.md). `npm run e2e:platform`, which CI does run, covers what
only a real Windows PC or Mac can show.

## CI

`.github/workflows/node.js.yml` validates every push and PR, then on a PR (or run by
hand) tests the app on Windows and macOS and builds an
unsigned Windows installer and ad-hoc signed macOS apps and attaches them to the
run (the macOS disk images only). Download them from the run's **Artifacts**
section; they are kept for 2 days, since each run's are a few hundred MB and
the account's Actions artifact storage is limited. A change only to the iOS
app (`ios/`, apart from `bridge.js`, which `npm test` checks) does not run it.

CI deliberately does not publish. It passes `--publish never`, because
electron-builder otherwise detects CI and tries to upload to the GitHub release.
That fails the build without a token and, with one, adds assets to an existing
release. Releases stay a manual, signed step.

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
