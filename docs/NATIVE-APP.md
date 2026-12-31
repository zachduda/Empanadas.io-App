# The native desktop app (2.0)

Up to 1.12 the desktop app was empanadas.io in a window: a splash page, then
the website, with window buttons drawn into its pages. From 2.0 the app's
screens are its own, the way the iOS app's are, and the games are kept on the
computer. The games themselves are still the site's.

## What's native and what's web

Goop's Galaxy is in early access: the apps show it only while the site's dashboard reply has a `goop` entry.

| | |
|---|---|
| **Window** | A sidebar (Home, Games, Leaderboards, Friends, Messages, My Profile, and your account at the bottom for Settings) and a title bar of the app's own: Back, the screen's title, Refresh and the Updates bell (Return to a game kept in the background too). Each place is there once: your account is the sidebar's, not also a menu in the title bar. Narrow or zoomed in, the sidebar is symbols only. Decorative animations pause while the window isn't focused. Toasts come up at the bottom middle, above the message box in a conversation, and notifications while the app is in front as banners at the top (`shell/js/banners.js`). On a Mac the system's traffic lights sit inset in it and the sidebar is the translucent sidebar material (`vibrancy: 'sidebar'`); on Windows the system's own minimize, maximize and close (with Snap Layouts) are drawn over it (`titleBarOverlay`), and from Windows 11 22H2 the sidebar is Mica (`backgroundMaterial`; the screens go by `material` in `app:info`); on Linux the window has its normal frame. System fonts and system-sized controls; Poppins only for the brand and the big numbers. Light and dark follow the system or the account's theme (`nativeTheme`). |
| **Sign-in** | Native welcome screen: "Got an account?", **Yup! Sign In** or **Nope. Create One**. Either opens the whole sign-in in the player's own browser, where their password manager, passkeys and Google/GitHub/Discord sessions already are. The same arrangement as the iOS app; the login page never shows inside the app. |
| **Home** | The dashboard: stat tiles, the daily reward under them, a card per game (its symbol on its colour, as in the iOS app) with its meter and a Play button, the Spin Progress chart (total or per day, 1W to All, hover to read a day), pumpkins only in September and October (by the clock in New York, as the site decides: `pumpkinSeason()` in `shell/js/format.js`, which your profile's stats use too, asks the clock rather than the answer on screen, so one saved in October has none in November), experience and rank with what earned it (the dashboard's `xp.breakdown`, as a profile has it, so Home asks for nothing more), friends and who's online, and the friend requests waiting. Refreshed every few minutes while the app is open (`startDashboardPoll()`), and after a game closes. |
| **Games** | Jump Back In for the game played last, then a card per game: when it was last played on this computer, your place on its leaderboard, three of your numbers, and whether it's downloaded for offline. Right-click for its leaderboard or Report a Problem. |
| **Leaderboards** | Spin, Flappy, Tower and Goop's Galaxy, picked on the banner by tiles that show your place on each (as iOS), each for Everyone or just you and your Friends (`friends=1`), Tower with All Time or Today (the Daily Tower, `tower_daily`), Goop's Galaxy with All Time or This Week (`goop_weekly`); a new Daily Tower or weekly challenge starts at 3 AM Eastern. Medals for the top three, your row marked, or your place under the board when it doesn't reach you (the site's `places`); a row opens that player's profile, and Back returns to the same board. Refreshes at the pace the site's cache rebuilds, while the window is showing. |
| **Friends** | Find Friends with Add, Accept, Cancel and Unfriend on each result; then requests to answer, your friends (online first, each with a Challenge and a Message button, and View Profile, Message, Challenge and Unfriend on a right-click) and the requests you sent. Who's online is kept current while the screen shows. Friends see you online while the window is showing and you're at the computer (`lib/presence.js`). |
| **Tower Versus** | **Challenge** on a friend's profile, and a bolt on each friend's row, open Tower with the challenge (only in builds whose preload says `games.versus`). While signed in, the main process keeps a socket to the Versus hub (`lib/versushub.js`, a ticket from `/v2/app/versus.php`), so friends see the app as online, and a challenge becomes a notification with **Accept** and **Decline** (a click opens Tower on it), taken away when it's called off or runs out. In the app and over a game it is a banner with the same buttons, for 30 seconds. None while Tower is in front, which shows its own. `/tower?vs=<match>`, `?challenge=<player>` and `?versus` links, and `empanadas-io://play/tower?vs=<match>`, open Tower to them (`gameQuery` in `lib/routes.js`). A Tower page on older rules than the opponent's calls `electronWindow.refreshGame('vs=<match>')` (`empanadasApp.refreshGame` on iOS): the app brings its copy of Tower up to date and reopens the match. |
| **Messages** | Direct messages between friends: a panel over whatever screen is showing (the sidebar and title bar stay usable; Escape, the close button, clicking outside it or another section closes it), the inbox beside the conversation open in it. Rows, bubbles and search results animate in: sent messages rise from the box, received ones pop in from the side, a conversation with something new flashes in the inbox, matches are marked in search, and a New Message pill shows when one arrives while you've scrolled up. Each conversation's last message, when, and how many are unread; the conversation itself, newest at the bottom, with Load Earlier Messages, the time between messages far apart, and Seen under your last one once they've read it. Return sends, Shift+Return is a new line; a message shows at once and goes greyed until the site has it, and one that didn't go says why with Try Again (or Copy, Try Again and Delete from its menu). An open conversation asks for what's new every 4 seconds while the window is showing, the inbox every 20 (redrawn only when it changed, keeping the focus where it was), with Show Older Conversations past the first 50; a conversation is marked read while the window has the focus. What's new is said to a screen reader in a status line rather than by reading the pane out again; the reaction menu takes arrow keys. All the messages are one stop for Tab: Up, Down, Home and End move between them, Left and Right reach a message's buttons, and Enter opens its menu. New Message searches your friends first, then players with a public profile who aren't friends yet, which open their profile. Search Messages, above the inbox, finds messages holding every word (any case or accent), newest first with the words marked, More Results for the next page; a result opens its conversation at the message (`around=`) and flashes it, as a quoted message's does, with Show Latest Messages below it until the newest are back (a poll fills in what is between without moving the reader, and sending goes back to the newest first). Results from it carry a lock, and the list says while it is still looking, how many messages from before this computer had a key can't be searched here, and, offline, that only those are shown. Screens on an app without it say to update. A conversation is end-to-end encrypted by default once both players have a key and both have Encrypt New Conversations on (Message Settings), with a note saying so and a lock by the name in its header; Turn On/Off Encryption… in its … menu changes it for both of you. Message Settings has Encrypted Messages…, which shows only what most people need: Message Backup (Off with Turn On, which uses a synced passkey when the account has one and offers Use a PIN Instead; On with what restores it; can't be opened, with Turn On Again) and This Computer's Restore Messages (iCloud Keychain, then a passkey, then the Backup PIN, else a code and its QR code for another device of yours, with Use Message Backup Instead and, from a conversation, No other device? Ask <friend> for their copy; once that device starts sending, newest first, it shows how far it has got and Start Reading). Advanced holds the rest: Encrypt New Conversations, the Backup PIN (Turn On, Change, Turn Off once a passkey restores), passkeys (Add, Remove), iCloud Keychain, Turn Off Message Backup, your devices with when each was last used and Remove (`messageDevices`, `forgetDevice`), Approve a Device with its code (type it, or Scan QR Code with the camera, `shell/js/qr.js`, offered only when there is a camera the app may use; checked against that device's key, then confirmed by its label). When another device of yours asks (the inbox's `pairing_waiting`, `pairAsks`), this one asks you for its code to approve it, with Not Me to remove it and Later. Without a backup, the first encrypted conversation opened offers to set up Message Backup, and so does approving another device; Not Now is asked again after 14 days, three times in all. The main process seals each message's key again for the other device, newest first, telling a device that asked how far it has got, and once this computer has its history, what it kept sealed is dropped and fetched again (`dmCache.forgetAccount`). A message opened through a grant from a key never listed as yours says it can't be traced. A friend's copy: the restore screen's No other device? Ask <name> link asks the other player to send what their device can read here (`restoreAsk`), shown with this computer's code (`deviceCode` in `lib/dme2ee.js`) and Cancel, then how far it has got, opening the conversation again as it arrives. When a friend asks you, the conversation says so first (Review, Later) and the inbox shows "Asked for your copy of your messages"; Review warns that anyone signed in to their account can ask and shows their device's code, then Send My Copy (`restoreStart`, then `historyStep` over that conversation only, each message checked to be one of theirs) or Decline (`restoreDecline`). A grant from a key listed for the other player is traced to them. A new device of the other player's (or their backup turned on) is said in the conversation, as one notice with Details (`message-devices.json`; the restore notice comes first when there is one), and a message sealed on a device never listed for its sender (which the site could have made) says it can't be traced to one of theirs (the main process's `sealer` and `known_devices`). Turning encryption on or off leaves a note in the conversation. Once it's on, what was sent before as plain text is sealed too, so the whole conversation is encrypted: whichever device of either player opens it next seals the earlier messages a batch at a time (`sealHistory` in `lib/api.js`, "Encrypting earlier messages (N left)…" in the encryption note), and the site takes each only if it commits to exactly the words it had. Turning it off leaves everything already sealed, earlier messages included, as it is. A message that didn't go waits on this computer, under the account (the site's `me`), with Try Again and Delete, and is sent again when the conversation next opens, even after the app was closed (in order, one after another; one older than ten minutes waits for Send). The ones after it wait their turn, and after "sending too quickly", the site failing or a lost connection they go by themselves, with Messages closed too (`shell/js/outbox.js`). Verify <name>… in the … menu shows a code made of both players' devices, the same on both screens, to compare or scan; the lock becomes a shield, and a device or backup added since is asked about before anything is sealed for it. A message that came as plain text in an encrypted conversation says "Not encrypted", and one whose own device says another time or order than the site does says so (`shell/js/messagechecks.js`); a notification comes off once its conversation is read, here or on another device, or its message is deleted (`lib/messagenotes.js`). Your own can be edited for a minute (Edit in its menu, or Up in an empty box; Escape cancels) and deleted any time, for both of you. Right-click a message (or its … button) to copy it or report it (spam, harassment, inappropriate, something else, with an optional note; one they deleted too, as the site keeps it a while for reports), then offered Block; a double-click selects a word, as anywhere else. Right-click a conversation in the inbox (or press the menu key) for Open, Mark as Read or Mark as Unread (a dot until you open it, which closes it if it's open), Mute and Delete Conversation…; Delete asks first and Backspace does nothing, and in that question the main button is Remove from My Messages, with Delete My Messages Too (which also takes them out of what this computer keeps and searches) in red beside it. Message Settings (the sliders by New Message) ends with About Messages, a full-screen explainer of how messages, encryption, recovery and the defaults work (`shell/js/aboutmessages.js`, as iOS's `AboutMessagesView.swift`), also shown once after the first sign-in on a new install with only Got It to close it; it turns read receipts and the typing indicator off or on as checkmarks, both ways (off, you don't see theirs either); the conversation's … menu has View Profile, Mute, encryption (only while you can message each other), Delete and Block/Unblock, and players you blocked are listed under the inbox to unblock. Hover a message for React (👍 ❤️ 😂 😮 😢 🔥, or take yours off) and Reply (also in its menu): a reply quotes what it answers above its bubble (a click goes to it), reactions sit under the bubble (yours takes it off, theirs adds the same), three dots show while they type (sent at most every 3 seconds, `typingMessage`, and that you stopped as you leave the conversation), and Seen says when (under your newest message that isn't deleted, as the site counts it). The inbox writes when as the website and the iOS app do (Now, the time today, Yesterday, the weekday, the date with the year when it isn't this one), kept current every 30 seconds without a redraw. Each conversation's newest 500 messages are kept on this computer by account (`lib/dmcache.js`, under `Messages/`), as the site sent them, so an encrypted one stays sealed on disk and is opened again when shown: a conversation opens at once and reads offline (saying so while the site can't be reached), and Load Earlier Messages comes from there before the site, and what was read that way stays once the site answers again. The inbox is kept too, with encrypted previews locked. The kept conversations, the kept inbox, and what wasn't sent yet and drafts are locked by the OS keychain (safeStorage, `lib/sealedfile.js`; plain JSON only where it isn't available), and a file from before still reads. Photos show in their bubble with any caption under it, and a click opens one full size with Save, Copy and the message's menu (`shell/js/photos.js`). The picture button by the box sends up to ten, as do pasting and dropping them on the conversation (`shell/js/attachments.js`): each is made a WebP on this computer first, 1080p at most and at quality 78 (`shell/js/dm_photo.js`, the website's own file; a JPEG while the site takes no WebP), with a ring showing how far it has got, and a caption goes with the first. JPEG, PNG, WebP, AVIF, BMP, SVG and HEIC work (libheif in `Content/Photo/`, in a worker, as Chromium opens no HEIC); a GIF that moves goes as a WebP that does, still in the conversation under Reduce Motion until it is opened; TIFF doesn't open. The main process seals and uploads it (`sendPhoto` in `lib/api.js`), and one that didn't go waits sealed in `Messages/unsent-photos/` with its message. The main process fetches and opens each one (`photo` in `lib/api.js`), keeps the last 200 MB of them sealed beside the conversations, and hands the screen only an address to show it at (`/__photo`), and a report of the message carries what the site needs to check its photo. One to three emoji by themselves show large, without a bubble. What you typed and didn't send stays by account and conversation (`dm-drafts`, in `Messages/kept.json` with the messages not sent yet, cleared at sign-out; moved there from the screens' `localStorage` once); the count left counts as the site does (code points, once tidied), and shows in the inbox as Draft. Friends only, as the site decides: an old friend's conversation stays, without the box to type in, and says why. A friend's profile has Message too. The sidebar shows the unread count, the Dock badge adds it to the friend requests, and a new message is a notification (the sender and the message's start, or "Sent you a message." in an encrypted conversation or with Message Previews off; checked every 20 seconds, `MESSAGES_POLL`), which opens the conversation; on a Mac and Windows, Reply on it answers in place and marks the conversation read, and Mark as Read does only that. Links in a message open in the browser, http and https alike, never one with a name before an @. A photo the other player sent is checked for nudity on this computer (`Content/Safety`, the website's own files, in a worker) and blurred until clicked if it might be; the answer goes nowhere. |
| **Profiles** | Yours and anyone's, under the site's privacy rules: picture, badges, presence, status line (edit your own in place), experience and what earned it, stats, star sign, friends. |
| **Settings** | One screen, from your account at the bottom of the sidebar (Settings… in the app menu, ⌘, / Ctrl+,). First the account: theme, privacy and email settings saved as they change, and Save Points. Last, Send Feedback and the site's pages, Sign Out (or Sign Out and Forget, which also has the site forget this computer's message key and deletes it, so encrypted messages sent after can't be read here), and Delete Account (type DELETE). App Settings used to be a screen of its own; `empanadas-io://appsettings`, and the App Settings… menu item of apps from before, open Settings at the app's part. |
| **Save Points** | Native: each save point against your account now, and Restore (undoable, as on the site). An open game closes first, so its save can't land on top. |
| **Alerts** | Banners set in the site's admin (`/v2/admin/alerts`) and sent with the dashboard as `alerts`, at the top of Home, Games or Settings as each one asks (`shell/js/alerts.js`). Info, good news, warning or critical; a button link (the site's own screens open in the app); those that can be dismissed stay dismissed on this computer until the admin shows one again. One with an end time comes down on time, offline too. As iOS. |
| **Updates** | The site's announcements, with New on the ones since you last looked and a dot on the bell. |
| **Send Feedback** | Native form. Spin's Report a Problem opens it with the subject picked. |
| **Games** (playing) | The site's own pages, in a view over the window below the title bar, which keeps **Home** (closes the game; ⌘W / Ctrl+W too) and a full-screen button. A game's own close button closes it. A game's link to one of the app's screens (a profile, Report a Problem) shows that screen with **Return to Spin** in the title bar; any other page of the site opens in a site window, anything else in the browser. |
| **Offline** | Home, Leaderboards, your profile and Settings open with their last answer and say when it was saved. The games start from the computer without a connection, from their own saves, and sync when it's back (the games already do this). |
| **Notifications** | As iOS's, while the app is open: messages, friend requests (Accept and Decline on them) and answers to yours, Tower Versus challenges, a friend beating your best (once a day a game), the daily reward from 8 PM while it's unclaimed (it stops after three days without a claim), announcements, and a device (by its name) or friend asking for your messages. Each kind has a switch in Settings, under one for all of them (`prefs.json`). `lib/notices.js` works out what's new from the answers the app already gets, and what was known is in `notices.json`, dropped when someone else signs in. The first answer after a sign-in only sets where it starts from. `tell` in `main.js` picks how: a toast over a game, a banner in the app's own screens, the system's notification otherwise. On Windows one left in the notification centre still opens what it is about, or takes its answer, after the app has quit: `lib/toasts.js` writes its XML and keeps what each was about in `notes.json` for four days. |
| **System** | Native menus with shortcuts (⌘1–6 / Ctrl+1–6 for the sections in the sidebar's order, Messages on 5 and My Profile on 6, ⌘F Find Friends, or Search Messages while Messages is open, ⌥⌘1–4 / Ctrl+Shift+1–4 to play), Play Spin / Flappy / Tower / Goop's Galaxy in the Dock menu and the Windows jump list (last played first), the Dock badge (on Windows, a count over the taskbar button, `lib/badge.js`) for friend requests and unread messages, and native context menus. `empanadas-io://` links open screens: `://home`, `://games`, `://leaderboard`, `://friends`, `://messages[/<id>]`, `://profile[/<id>]`, `://settings`, `://appsettings` (Settings, at the app's part), `://feedback[?reason=]`, `://updates[/<id>]`, `://play/<game>` (Tower takes `?vs=<match>`). |
| **Loading screen** | At launch, the 1.x splash is back (`Content/Loading/`, on `app://loading`): the logo, steam and a progress bar while the app checks the site for a newer copy of its screens and fetches what changed. Always the app's own copy. |
| **Keep Spinning When Closed** | As before: closing the window during Spin with it on hands the game to the tray or menu bar (`lib/background.js`). |

## How it fits together

```
main.js ─┬─ default session ──── app://shell (shell/: the screens)
         │                   ├── lib/api.js ──────────── the site's API
         │                   └── site windows ────────── the site's account pages
         │
         └─ persist:play ─────── the game view ───────── https://empanadas.io/spin …
                             └── lib/gameprotocol.js ─┬─ lib/gamebundle.js (files on disk)
                                                      └─ the network (saves, clock, anything not kept)
```

**The API.** `lib/api.js` is the main process's client for the site's native
API, the same one the iOS app draws its screens from. The screens ask for
data by name over IPC (`Content/JS/shell-preload.js`), and every IPC call
checks it comes from the app's own page in the app's own window. The last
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
game's address, and its saves and clock still go to the site. With the network known
to be down, the network gets four seconds, so a game opened offline starts
from its own save at once rather than waiting on a dead connection. This
replaces the site's service worker, which the 1.x app registered for offline
play.

**The screens over the air.** The screens (`shell/`) ship in the app, and
that copy always works. A newer copy can be fetched at launch, behind the
loading screen, by `lib/resources.js`, with a six second budget: only files
that changed are fetched, each is checked against the hash it was listed
with, and the new set goes live in one rename once all of it is on disk. It is
kept in `<userData>/Resources`, by hash, like the games.

A fetched copy is used only when it is for this app's `SHELL_API` (in
`main.js`), was published from this app's version or a later one, is signed by
a key pinned in `release-keys.json`, and starts (the screens call
`native.ready()` once drawn). Otherwise the app keeps its own.

What never comes over the air: `main.js`, the preloads (the only code that can
reach the main process, and every IPC call is still checked there), the
loading screen, and the content security policy, which `main.js` sets on every
page whatever the page says. Settings → About This App → App Components shows
which copy is showing.

**Two sessions.** The games play in a session of their own so that
interception never touches the API, the app's screens or the site's account
pages. The account's empanadas.io cookies are kept the same in both
(`lib/cookiebridge.js`): copied across before a game starts, and any change
on either side copied to the other, so the games save to the account that is
signed in, and a sign-out reaches both.

**From 1.x.** On the first launch of 2.0, before either session opens, the
games' localStorage (their saves on this computer) is copied from the default
session into `persist:play`, the old offline service workers are removed, and
a player who was signed in stays signed in (the app finds out if the
session has ended).

## Testing

- `npm test`: syntax of everything Electron loads, the hardening settings,
  the packaging config, and the unit tests: `test/api.test.js` (the API
  and serving the games, the cookie bridge), `test/routes.test.js`,
  `test/dme2ee.test.js` (the encryption), `test/outbox.test.js` (unsent messages),
  `test/resources.test.js` (the screens over the air), `test/format.test.js` (the screens' numbers and dates, the spin chart and pumpkin season), `test/files.test.js` (pictures and small files on disk), `test/notices.test.js` (what is worth a notification), and the updater, signature, URL policy, window and background suites.
- `npm run e2e` (`test/e2e/run.js`): the real app, driven by Playwright,
  against a stand-in for empanadas.io (`test/e2e/fakesite.js`) with a
  made-up account. It takes the screens over the air (signed with a throwaway
  key), signs in through the browser hand-off, visits every screen, plays Spin
  from the copy on disk and Flappy with the site unreachable, signs out, and
  launches again to check the fallbacks. Screenshots of each step go to
  `test/e2e/out/`. Needs the site's files (`EMPANADAS_SITE_DIR`), a display
  (`xvfb-run` on Linux, with a window manager such as `openbox` for the full
  screen steps), `xdotool`, ImageMagick, `gpg` and
  `npm install --no-save playwright`.
- `npm run e2e:platform` (`test/e2e/platform.js`): what differs by system. The
  title bar's buttons, the sidebar's material, the Dock or taskbar badge and
  menu, links from another process, full screen and closing. CI runs it on
  Windows and macOS (*Test on* in `node.js.yml`) and keeps pictures of the
  desktop. Needs `openssl` and Playwright, not the site's files.
- `npm run e2e:looks` (`test/e2e/looks.js`): every screen in light and dark,
  wide and narrow. Text contrast is measured from the pixels (WCAG AA), and
  controls without a name, small ones and sideways scrolling are reported.
  `AXE=<path to axe.min.js>` runs axe too, and `LOOKS=home,settings` only those.

## Not done yet

- **Notifications while the app is closed.** They come from the app itself, so
  there are none until it opens.
- **Real hardware.** A real browser handing `empanadas-io://signin` back to an
  installed app is untested on Windows and macOS, and so is Windows starting
  the app again from an old notification.
- **Game Center's desktop equivalent.** Nothing yet: Steam or Xbox
  achievements would be a project of their own.
- **The coffee interstitial.** The website's dashboard shows the "buy a
  coffee" page now and then; the native Home doesn't, as the iOS
  app's doesn't. If it should, it would be a card on Home or Settings.
