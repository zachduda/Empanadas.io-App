# Security

Empanadas should be fun for everyone, and secure! If you believe you've found a security vulnerability, please follow the steps below to report it.

## Reporting a vulnerability
Please do not open a public issue for a critical security problem. Minor issues or "best practices" are accepted publicly.

Instead, please report it privately at
<https://github.com/zachduda/Empanadas.io-App/security/advisories/new>, or use the PGP encrypted contact form
at <https://zachduda.com/contact>. Include what you found, how to reproduce
it, and which platform and version it affects. Expect a first reply within a few
days. Please give 12 days to ship a fix before disclosing publicly.

## Official downloads
Only install the app from <https://empanadas.io/download>, this repository's
Releases page, or the App Store listing linked from empanadas.io. Builds from
anywhere else are not ours, and official updates will be digitally verified and signed.

## Digital Signing and Protocols
Verification is fail-closed, anything that doesn't clear will not go through and follows this schema:

| Check | Source | Config |
| --- | --- | --- |
| SHA-256 | the release asset's `digest` field from the GitHub API | `requireHash` |
| SHA-512 | the platform's `latest*.yml`, matched to this asset by name | `requireHash` |
| OpenPGP | `<asset>.sig` next to the asset, against a key pinned in `release-keys.json` | presence of `release-keys.json` |
| Authenticode (Windows) | `Get-AuthenticodeSignature` on the installer | `requireWindowsSignature`, `pinnedThumbprints`, `expectedPublisher` |
| codesign + Gatekeeper (macOS) | `codesign --verify --deep --strict`, then `spctl --assess` | `requireSignature`, `macTeamId`, `macBundleId`, `macRequireNotarized` |

Two of these are not on yet. Windows builds are unsigned, so `requireWindowsSignature` is
off: a missing or bad Authenticode signature is only logged, and the hashes and the OpenPGP
signature decide. On macOS no `macTeamId` is pinned, so the app doesn't update itself there
and points to the download page.

The app's screens can also be updated from empanadas.io between releases. They are used only
when the same OpenPGP release key signed the list of their hashes (`lib/resources.js`), so the
site alone can't change them.
