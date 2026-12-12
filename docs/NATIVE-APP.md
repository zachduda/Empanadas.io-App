# The native desktop app (2.0)

Up to 1.12 the desktop app was empanadas.io in a window: a splash page, then
the website, with window buttons drawn into its pages. From 2.0 the app's
screens are its own, the way the iOS app's are, and the games are kept on the
computer. The games themselves are still the site's.

## What's native and what's web

| | |
|---|---|
| **Window** | A sidebar (Home, Games, Leaderboards, Friends, Messages, My Profile, and your account at the bottom for Settings) and a title bar of the app's own: Back, the screen's title, Refresh and the Updates bell (Return to a game kept in the background too). Each place is there once: your account is the sidebar's, not also a menu in the title bar. On a Mac the system's traffic lights sit inset in it and the sidebar is the translucent sidebar material (`vibrancy: 'sidebar'`); on Windows the system's own minimize, maximize and close (with Snap Layouts) are drawn over it (`titleBarOverlay`); on Linux the window has its normal frame. System fonts and system-sized controls; Poppins only for the brand and the big numbers. Light and dark follow the system or the account's theme (`nativeTheme`). |
| **Sign-in** | Native welcome screen: "Got an account?", **Yup! Sign In** or **Nope. Create One**. Either opens the whole sign-in in the player's own browser, at the site's `/v2/auth/app.php`, where their password manager, passkeys and Google/GitHub/Discord sessions already are. The site hands it back with `empanadas-io://signin?code=`, and the app redeems the code at `/v2/app/signin.php` with the PKCE verifier only it holds (`lib/signin.js`). The same arrangement as the iOS app; the login page never shows inside the app. |
| **Home** | The dashboard, from `/v2/app/dashboard.php`: stat tiles, the daily reward under them (`shell/js/daily.js`: the streak, this week of it with a flame for each day claimed, bigger and livelier toward day 7, on a card of its own warmed as the streak grows, and Claim for today's peppers, 10 a day and 50 from day 7 of a streak on; its status is the dashboard's `daily`, the claim goes to `/v2/app/daily.php` through `claimDaily` in main.js), a card per game (its symbol on its colour, as in the iOS app) with its meter and a Play button, the Spin Progress chart (total or per day, 1W to All, hover to read a day), pumpkins only in September and October (by the clock in New York, as the site decides: `pumpkinSeason()` in `shell/js/format.js`, which your profile's stats use too, asks the clock rather than the answer on screen, so one saved in October has none in November), experience and rank with what earned it (the dashboard's `xp.breakdown`, as a profile has it, so Home asks for nothing more), friends and who's online, and the friend requests waiting. Refreshed every few minutes while the app is open (`startDashboardPoll()`), and after a game closes. |
| **Games** | Jump Back In for the game played last, then a card per game: when it was last played on this computer, your place on its leaderboard, three of your numbers, and whether it's downloaded for offline. Right-click for its leaderboard or Report a Problem. |
| **Leaderboards** | Spin, Flappy and Tower from `/v2/app/leaderboard.php`, medals for the top three, your row marked; a row opens that player's profile. Refreshes at the pace the site's cache rebuilds. |
| **Friends** | Find Friends (search as you type, `/v2/app/search.php`) with Add, Accept, Cancel and Unfriend on each result; then requests to answer, your friends (online first, each with a Message button) and the requests you sent. |
| **Messages** | Direct messages between friends, from `/v2/app/messages.php` (the site's `docs/MESSAGES.md`; `shell/js/screens/messages.js`): a panel over whatever screen is showing (the sidebar and title bar stay usable; Escape, the close button, clicking outside it or another section closes it), the inbox beside the conversation open in it. Rows, bubbles and search results animate in: sent messages rise from the box, received ones pop in from the side, a conversation with something new flashes in the inbox, matches are marked in search, and a New Message pill shows when one arrives while you've scrolled up. Each conversation's last message, when, and how many are unread; the conversation itself, newest at the bottom, with Load Earlier Messages, the time between messages far apart, and Seen under your last one once they've read it. Return sends, Shift+Return is a new line; a message shows at once and goes greyed until the site has it, and one that didn't go says why with Try Again (or Copy, Try Again and Delete from its menu) (the site stores a retry once, by the message's nonce). An open conversation asks for what's new every 4 seconds while the window is showing, the inbox every 20 (redrawn only when it changed, keeping the focus where it was), with Show Older Conversations past the first 50; a conversation is marked read while the window has the focus. What's new is said to a screen reader in a status line rather than by reading the pane out again; the reaction menu takes arrow keys. New Message searches your friends first, then players with a public profile who aren't friends yet, which open their profile. Search Messages, above the inbox, finds messages holding every word (any case or accent), newest first with the words marked, More Results for the next page; a result opens its conversation at the message (`around=`) and flashes it, as a quoted message's does, with Show Latest Messages below it until the newest are back (a poll fills in what is between without moving the reader, and sending goes back to the newest first). The site searches what it can read (`?search=`, the site's `docs/MESSAGES.md`); encrypted conversations are searched on this computer (`lib/dmsearch.js`, locked by the OS keychain under `Messages/`, gone at sign-out), filled as their messages are opened and, once a search names them, by walking each back a page every 1.5 seconds and then keeping up with newer ones (`peek=1`, so a conversation removed from the inbox stays out of it), while the screen asks again for what turned up without asking the site again (`refresh`). Results from it carry a lock, and the list says while it is still looking, how many messages from before this computer had a key can't be searched here, and, offline, that only those are shown. Screens on an app without it say to update. A conversation is end-to-end encrypted by default once both players have a key and both have Encrypt New Conversations on (Message Settings), with a note saying so; Encrypt in its header (or its … menu) turns it on or off for both of you. While it's on the main process seals and opens them (`lib/dme2ee.js`, the site's `dm_e2ee.js`), with this computer's key in `message-keys.json`, locked by the OS keychain (safeStorage), handed to the site once a launch and named on every request so it stays fresh; each message sealed as v3 (padded to 256 bytes, and committed to, so a report hands the site the words and the franking key and it can check them); a key the keychain won't open now is kept (retired) and still tried, never written over; what was sent before this computer had a key says it can't be read here, with Restore. Message Settings has Encrypted Messages…: this computer (Restore Messages, which shows a code and its QR code for another device of yours, with Use Backup PIN Instead when there is a backup; once that device starts sending, newest first, it shows how far it has got and Start Reading, after which what can be read is fetched again as more arrives), Message Backup (locked with a Backup PIN of 6 or more digits, older ones of 4 or 5 still open; deleted after 10 wrong tries, or with a passkey or iCloud Keychain copy only the PIN locked; Change PIN, which asks the current PIN or a passkey first and keeps the backup, its passkeys and its iCloud Keychain copy (I Forgot It makes a new backup), Turn Off; the iCloud Keychain copy with Remove; Add a Passkey (one of the account's) and Remove, so Restore Messages offers Use a Passkey, which takes no PIN try: the Mac's own passkey sheet in a build signed for it (`lib/macpasskeys.js`, `native/macpasskey`), else the player's browser at the site's `messages_passkey` page, which answers with `empanadas-io://passkey`; and Restore From iCloud Keychain when that build finds the iOS app's copy), your devices with when each was last used and Remove (`messageDevices`, `forgetDevice`), and Approve a device with its code (type it, or Scan QR Code with the camera, `shell/js/qr.js`, offered only when there is a camera the app may use; checked against that device's key, then confirmed by its label). When another device of yours asks (the inbox's `pairing_waiting`, `pairAsks`), this one asks you for its code to approve it, with Not Me to remove it and Later. Without a backup, the first encrypted conversation opened offers to set up Message Backup, and so does approving another device; Not Now is asked again after 14 days, three times in all. The main process seals each message's key again for the other device, newest first, telling a device that asked how far it has got (grants: `historyStep` in `lib/api.js`, the site's `docs/MESSAGES.md`), and once this computer has its history, what it kept sealed is dropped and fetched again (`dmCache.forgetAccount`). A message opened through a grant from a key never listed as yours says it can't be traced. A friend's copy (the site's `docs/MESSAGES.md`): without a backup or another device, the restore notice has Ask <name>, which asks the other player to send what their device can read here (`restoreAsk`), shown with this computer's code (`deviceCode` in `lib/dme2ee.js`) and Cancel, then how far it has got, opening the conversation again as it arrives. When a friend asks you, the conversation says so first (Review, Later) and the inbox shows "Asked for your copy of your messages"; Review warns that anyone signed in to their account can ask and shows their device's code, then Send My Copy (`restoreStart`, then `historyStep` over that conversation only) or Decline (`restoreDecline`). A grant from a key listed for the other player is traced to them. A device that appears in an encrypted conversation is said in it, as one notice with Details (`message-devices.json`; the restore notice comes first when there is one), and a message sealed on a device never listed for its sender (which the site could have made) says it can't be traced to one of theirs (the main process's `sealer` and `known_devices`). Turning encryption on or off leaves a note in the conversation. Once it's on, what was sent before as plain text is sealed too, so the whole conversation is encrypted: whichever device of either player opens it next seals the earlier messages a batch at a time (`sealHistory` in `lib/api.js`, "Encrypting earlier messages (N left)…" in the encryption note), and the site takes each only if it commits to exactly the words it had. Turning it off leaves everything already sealed, earlier messages included, as it is. A message that didn't go waits on this computer, under the account (the site's `me`), with Try Again and Delete, and is sent again when the conversation next opens, even after the app was closed (in order, one after another; one older than ten minutes waits for Send); a notification comes off once its conversation is read, here or on another device, or its message is deleted (`lib/messagenotes.js`). Your own can be edited for a minute (Edit in its menu, or Up in an empty box; Escape cancels) and deleted any time, for both of you. Right-click a message (or its … button) to copy it or report it (spam, harassment, inappropriate, something else, with an optional note; one they deleted too, as the site keeps it a while for reports), then offered Block; a double-click selects a word, as anywhere else. Right-click a conversation in the inbox (or press the menu key) for Open, Mark as Read, Mute and Delete Conversation…; Delete asks first and Backspace does nothing, and in that question the main button is Remove from My Messages, with Delete My Messages Too (which also takes them out of what this computer keeps and searches) in red beside it. Message Settings (the sliders by New Message) starts with About Messages, a full-screen explainer of how messages, encryption, recovery and the defaults work (`shell/js/aboutmessages.js`, as iOS's `AboutMessagesView.swift`), also shown once after the first sign-in on a new install with only Got It to close it; it turns read receipts and the typing indicator off or on, both ways (off, you don't see theirs either), and Encrypt New Conversations; the conversation's … menu has View Profile and Block/Unblock (and encryption only while you can message each other), and players you blocked are listed under the inbox to unblock. Hover a message for React (👍 ❤️ 😂 😮 😢 🔥, or take yours off) and Reply (also in its menu): a reply quotes what it answers above its bubble (a click goes to it), reactions sit under the bubble (yours takes it off, theirs adds the same), three dots show while they type (sent at most every 3 seconds, `typingMessage`, and that you stopped as you leave the conversation), and Seen says when (under your newest message that isn't deleted, as the site counts it). The inbox writes when as the website and the iOS app do (Now, the time today, Yesterday, the weekday, the date with the year when it isn't this one), kept current every 30 seconds without a redraw. Each conversation's newest 500 messages are kept on this computer by account (`lib/dmcache.js`, under `Messages/`), as the site sent them, so an encrypted one stays sealed on disk and is opened again when shown: a conversation opens at once and reads offline (saying so while the site can't be reached), and Load Earlier Messages comes from there before the site, and what was read that way stays once the site answers again. The inbox is kept too, with encrypted previews locked. The kept conversations, the kept inbox, and what wasn't sent yet and drafts are locked by the OS keychain (safeStorage, `lib/sealedfile.js`; plain JSON only where it isn't available), and a file from before still reads. One to three emoji by themselves show large, without a bubble. What you typed and didn't send stays by account and conversation (`dm-drafts`, in `Messages/kept.json` with the messages not sent yet, cleared at sign-out; moved there from the screens' `localStorage` once); the count left counts as the site does (code points, once tidied), and shows in the inbox as Draft. Friends only, as the site decides: an old friend's conversation stays, without the box to type in, and says why. A friend's profile has Message too. The sidebar shows the unread count, the Dock badge adds it to the friend requests, and a new message while the window isn't in front is a notification (the sender and the message's start, or "Sent you a message." in an encrypted conversation or with Message Previews off; checked every 20 seconds, `MESSAGES_POLL`), which opens the conversation; on a Mac, Reply on it answers in place and marks the conversation read. Links in a message open in the browser, http and https alike, never one with a name before an @. |
| **Profiles** | Yours and anyone's, from `/v2/app/profile.php`, under the site's privacy rules: picture, badges, presence, status line (edit your own in place), experience and what earned it, stats, star sign, friends. |
| **Settings** | One screen, from your account at the bottom of the sidebar (Settings… in the app menu, ⌘, / Ctrl+,). First the account, from `/v2/app/account.php`: theme, privacy and email settings saved as they change (`account_edit.php`, as the account page saves them), and Save Points. Email and username, connections, passkeys, two-factor and the profile picture open the site's own pages, in a window of their own, signed in as the app is. Then the app's own (`shell/js/screens/appsettings.js`), which needs no account and no connection, so it shows offline and when the site can't load the account: Check for Updates (with download progress); Keep Spinning When Closed; notifications (friend requests and messages) and Message Previews; the cache (its size, Clear Cache); the games on this computer (check now, download again); and the versions: the app, Electron, Chromium, Node.js, V8, the system, which copy of the screens is showing (App Components), and the user agent, with Copy for a bug report. Then Server Status: the site's status light (Statuspage's indicator, as the site's Updates page and the iOS app show it), pulsing while it is live and checked every minute, and the full status page behind it in a sheet over the window: the app's own title bar (Back, Open in Browser, Done) over Statuspage's page, kept in a session of its own in memory, with Subscribe and Powered by left out, and links off it opened in the browser. Last, Send Feedback and the site's pages, Sign Out (or Sign Out and Forget, which also has the site forget this computer's message key and deletes it, so encrypted messages sent after can't be read here), and Delete Account (type DELETE). App Settings used to be a screen of its own; `empanadas-io://appsettings`, and the App Settings… menu item of apps from before, open Settings at the app's part. |
| **Save Points** | Native, from the site's `/v2/gamehistory.php`: each save point against your account now, and Restore (undoable, as on the site). |
| **Updates** | The site's announcements (`api.empanadas.io/v1/updates.php`), with New on the ones since you last looked and a dot on the bell. Posts are HTML from the admin panel; `shell/js/sanitize.js` rebuilds the parts they use and drops everything else. |
| **Send Feedback** | Native form from `/v2/app/feedback.php`, sent through `account_edit.php`. Spin's Report a Problem opens it with the subject picked. |
| **Games** (playing) | The site's own pages, in a view over the window below the title bar, which keeps **Home** (closes the game; ⌘W / Ctrl+W too) and a full-screen button. A game's own close button closes it. A game's link to one of the app's screens (a profile, Report a Problem) shows that screen with **Return to Spin** in the title bar; any other page of the site opens in a site window, anything else in the browser. |
| **Offline** | Home, Leaderboards, your profile and Settings open with their last answer and say when it was saved. The games start from the computer without a connection, from their own saves, and sync when it's back (the games already do this). |
| **System** | Native menus with shortcuts (⌘1–6 / Ctrl+1–6 for the sections in the sidebar's order, Messages on 5 and My Profile on 6, ⌘F Find Friends, ⇧⌘1–3 to play), Play Spin / Flappy / Tower in the Dock menu and the Windows jump list (last played first), the Dock badge for friend requests and unread messages, a notification for a new one of either while the app is in the background, and native context menus. `empanadas-io://` links open screens: `://home`, `://games`, `://leaderboard`, `://friends`, `://messages[/<id>]`, `://profile[/<id>]`, `://settings`, `://appsettings` (Settings, at the app's part), `://feedback[?reason=]`, `://updates[/<id>]`, `://play/<game>`. |
| **Loading screen** | At launch, the 1.x splash is back (`Content/Loading/`, on `app://loading`): the logo, steam and a progress bar while the app checks the site for a newer copy of its screens and fetches what changed. Always the app's own copy. |
| **Keep Spinning When Closed** | As before: closing the window during Spin with it on hands the game to the tray or menu bar (`lib/background.js`). |

## How it fits together

```
main.js ─┬─ default session ──── app://shell (shell/: the screens)
         │                   ├── lib/api.js ──────────── empanadas.io /v2/app/*, account_edit.php, gamehistory.php
         │                   └── site windows ────────── the site's account pages
         │
         └─ persist:play ─────── the game view ───────── https://empanadas.io/spin …
                             └── lib/gameprotocol.js ─┬─ lib/gamebundle.js (files on disk)
                                                      └─ the network (saves, clock, anything not kept)
```

**The API.** `lib/api.js` is the main process's client for the site's native
API, `/v2/app/*`, the same endpoints the iOS app draws its screens from. Each
answers JSON to any app that brings a signed-in session, checking only the
session cookie and the user agent it signed in with. They were at `/v2/ios/`
until the desktop app used them too; the site still answers there (each file
is an alias), and the app falls back to that address, for an hour at a time,
when the site answers a plain 404 for `/v2/app/`, so it works whichever of the
app and the site is updated first. The desktop app
sends the same user agent as its pages, so a session signed in by either is
good for both. Changes go through `/v2/account_edit.php` with the session's
csrf token, which never leaves the main process (`forShell()`); the screens
ask for data by name over IPC (`Content/JS/shell-preload.js`), and every IPC
call checks it comes from the app's own page in the app's own window. The last
good answer of each screen is kept on disk for offline (`lib/answers.js`).

**The games on disk.** `lib/gamebundle.js` keeps every file the games need in
`<userData>/Games`, found from the games themselves as the iOS app finds them
(each game's page, the stylesheets, scripts and pictures it names, the fonts
and pictures those name, plus the sounds Spin builds the path of in script),
and anything a game fetches that none of that found is kept the first time.
It is brought up to date with conditional requests (usually a page of 304s)
at launch, every six hours, after a sleep, and before a game starts if the
copy is more than 30 minutes old. Files are stored by the hash of their
contents and the index is replaced in one rename, so a sync cut short leaves a
working copy.

`lib/gameprotocol.js` answers every https request of the games' session
(`protocol.handle('https')` on `persist:play`, and only there): a kept file
from disk, with its original security headers and byte ranges for audio;
anything else straight through to the network (`session.fetch` with
`bypassCustomProtocolHandlers`). So `https://empanadas.io/spin` is still the
site's origin, with its localStorage and cookies, and the saves
(`getdata.php`, `updatedata.php`) still go to the site. With the network known
to be down, the network gets four seconds, so a game opened offline starts
from its own save at once rather than waiting on a dead connection. This
replaces the site's service worker, which the 1.x app registered for offline
play.

**The screens over the air.** The screens (`shell/`) ship in the app, and
that copy always works, but the site can have a newer one:
`html/Content/Desktop/v<SHELL_API>/` in the site's repo, the same files at
the same paths (and `images/` or `fonts/` to replace the app's own). At
launch, behind the loading screen, `lib/resources.js` asks
`/v2/app/resources.php?shell=<SHELL_API>` for the SHA-256 of each file there,
fetches only the ones whose hash it doesn't already have (from
`/Content/Desktop/v1/<path>?v=<hash>`, so no cache hands back an old one),
keeps a file only if it hashes to what the list said, and switches to the
new set in one rename once all of it is on disk. They are kept in
`<userData>/Resources`, by hash, like the games. The check gets six seconds;
after that the app starts with what it has and the check finishes for the
next launch. Offline, it starts with what it has at once.

The site's copy is used only when:

- it is for this app's `SHELL_API` (in `main.js`): the contract between the
  screens and the native half. Bump it whenever the screens need a new IPC
  channel or preload function; the new screens then go in a new folder, so
  older apps never get screens they can't run.
- it was published from this app's version or a later one (`_release.json`,
  written by `scripts/publish-resources.js`). After an app update, the
  bundled screens are at least as new as an older set, so they win.
- it is signed: `resources.php` sends `_signature.sig`, a detached OpenPGP
  signature by a key pinned in `release-keys.json` over `statementOf()` (the
  `SHELL_API`, app version, `from` and revision, which covers every file's
  hash). Unsigned, signed by another key, or edited after signing, and the app
  keeps what it has (`unsigned`), so whoever controls the site can't change
  the screens. Sets kept before this check are dropped once.
- it starts: the screens call `native.ready()` once drawn. A set from the
  site that doesn't within 15 seconds (a bad deploy, a file missing), or
  whose page crashes first, is replaced by the app's own at once and never
  tried again; the next revision on the site is.

What never comes from the site: `main.js`, the preloads (the only code that
can reach the main process, and every IPC call is still checked there), the
loading screen, and the content security policy, which `main.js` sets on
every page whatever the page says. The files only ever come from
`https://empanadas.io`. Settings → About This App → App Components shows which copy is showing.

To publish: `node scripts/publish-resources.js ../Empanadas-io --sign` copies
`shell/` into the site's folder (`--with-content` adds the pictures and
fonts), writes `_statement.txt` and signs it with gpg into `_signature.sig`
(`--sign=<key id>` picks the key; without `--sign` it prints the command), then
commit and deploy the site. Any edit to the files on the site needs signing
again, or the apps keep their own screens.
Run it again after every app release. `npm test` fails when the site's copy
for this `SHELL_API`, published for this same version, isn't `shell/`
(`scripts/check-site-screens.js`: against a site checkout beside this one, or
the live site when there is none), so a change to the screens can't miss the
apps already on that version. Running from source the site's copy
is off unless `EMPANADAS_RESOURCES=on`; `EMPANADAS_RESOURCES=off` turns it off
in an installed app.

**Two sessions.** The games play in a session of their own so that
interception never touches the API, the app's screens or the site's account
pages. The account's empanadas.io cookies are kept the same in both
(`lib/cookiebridge.js`): copied across before a game starts, and any change
on either side copied to the other, so the games save to the account that is
signed in, and a sign-out reaches both.

**From 1.x.** On the first launch of 2.0, before either session opens, the
games' localStorage (their saves on this computer) is copied from the default
session into `persist:play`, the old offline service workers are removed, and
a player who was signed in stays signed in (the site says otherwise if the
session has ended).

## Testing

- `npm test`: syntax of everything Electron loads, the hardening settings,
  the packaging config, and the unit tests: `test/api.test.js` (the API
  client, PKCE, the offline answers), `test/games.test.js` (finding, syncing
  and serving the games, the cookie bridge), `test/routes.test.js`,
  `test/resources.test.js` (the screens over the air), `test/format.test.js` (the screens' numbers and dates, and pumpkin season), and the existing updater, signature, URL policy, window and background suites.
- `npm run e2e` (`test/e2e/run.js`): the real app, driven by Playwright,
  against a stand-in for empanadas.io (`test/e2e/fakesite.js`) that serves the
  site's real game files from a checkout of the Empanadas-io repo
  (`EMPANADAS_SITE_DIR`, default `../Empanadas-io/html`) and answers the API
  for a made-up account. It signs in through the browser hand-off (and checks
  a code minted for someone else's challenge is refused), checks the loading screen
  fetches a change deployed to the site's copy of the screens and shows it,
  visits every screen,
  plays Spin from the copy on disk (checking the page and its scripts were not
  fetched and the saves reached the site with the account's session), plays
  Flappy with the site unreachable, and signs out, then launches again with
  a broken deploy of the screens and checks the app falls back to its own. Screenshots of each step go
  to `test/e2e/out/`. Needs a display (`xvfb-run` on Linux) and
  `npm install --no-save playwright`.

## Not done yet

- **Real hardware.** The end-to-end run is on Linux. The Mac and Windows
  title bars, vibrancy, the Dock menu and jump list, and a real browser
  handing `empanadas-io://signin` back are untested on those systems.
- **Windows 11 Mica.** `backgroundMaterial: 'mica'` would give the sidebar
  Windows' own material, as vibrancy does on a Mac; it needs the title bar
  overlay's colours reworked to sit on it.
- **Game Center's desktop equivalent.** Nothing yet: Steam or Xbox
  achievements would be a project of their own.
- **The coffee interstitial.** The website's dashboard shows the "buy a
  coffee" page now and then (`seenAd()`); the native Home doesn't, as the iOS
  app's doesn't. If it should, it would be a card on Home or Settings.
