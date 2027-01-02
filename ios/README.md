# Empanadas.io for iOS

A native SwiftUI app around empanadas.io, playing the same role the Electron
app plays on the desktop. The games are still the site's. The app adds native
navigation, a native dashboard, leaderboard and Settings screen, browser
sign-in, a full-screen game player, offline support and the iOS integrations
App Review expects.

## What's native and what's web

| | |
|---|---|
| **Tabs**: Home, Games, Messages, Leaderboards | Native. These replace the site's navbar. Each place is in one of them once: the account menu on Home and Games has only what no tab does (My Profile, Find Friends, Settings), and Messages carries the unread count as its tab's badge. Moving between them slides the tabs side by side, the new one in from its side of the tab bar: a tap on the tab bar, the app's own changes of tab (a deep link, Home's Play a Game), and a sideways swipe anywhere on a tab's first screen, which follows the finger and goes on to the tab beside it past the middle or with a flick (`App/TabSlides.swift`). The tab bar is still the system's: the slide is the tab bar controller's own custom transition, supplied through its delegate, with SwiftUI's delegate behind it for everything else. A screen pushed on a tab keeps the swipe from the edge for going back; switches, segmented controls and the Spin chart's drag to read a day keep their own sideways drags. Reduce Motion makes it a fade, and on a Mac only the tab bar's taps slide. The navigation bars are the system's own (Liquid Glass on iOS 26, a translucent material before it), in light or dark to match the theme. Over a site page that is dark while the app is light, or the other way round (the navy sign-in and email pages, or the site in another theme), the bars take the page's colour and its light or dark, so their titles, buttons and the status bar stay readable (`pageBars` in `Features/Shared/WebViews.swift`). |
| **Launch** | Over the system's launch screen (plain navy), the desktop app's splash, natively (`Features/Launch/LaunchAnimation.swift`): the empanadas rise and grow into place with a small bounce and a burst of sparks, a warm glow comes up behind them, "Empanadas.io" rises in underneath, and it all fades away into the app, which has been loading underneath meanwhile. About a second and a quarter. A tap skips it, Reduce Motion makes it a fade, and it plays once per launch (a second window on an iPad or a Mac opens without it). The window stays dark while it plays, so the status bar is white on the navy. |
| **Look** | The site's: Poppins, its face (`Shared/Fonts`, SemiBold to ExtraBold, under the OFL beside them, in the app and the widget alike; `Shared/Poppins.swift`), for the navigation bars' titles, the names on the banners, card titles and the big numbers, growing with the text size; body text, lists and controls stay in the system font, as in the desktop app. Poppins's digits are proportional, so a column of numbers to line up keeps the system font. The navigation titles are set once at launch through UIKit's appearance (`NavigationTitles`), font only, so a bar over a dark site page still turns its title white. The site's blue wave banner (`.wave-jumbo`: an indigo-to-blue gradient under `banner-bg.svg`), drawn natively and laid out as the site's CSS lays it out, so the waves fall in the same places (`WaveBanner` in `Features/Shared/Brand.swift`), is behind the heroes of Home, the profiles, Leaderboards and Manage Game Data, the newest post on Updates, and Home's footer ("Made with ❤ by Zach", as the site's dashboard ends). With Increase Contrast it is a shade darker. |
| **Home** | The dashboard, native: the daily reward, tiles for the player's peppers and each game's best score (a tap plays it; held, the same menu as on the Games tab, which has the rest of its numbers), the Spin Progress chart (Swift Charts: total or per day, 1W to All, drag to read a day) with Manage Game Data under it, friends and who is online, experience and rank, and pumpkins in September and October (by the clock in New York, as the site decides; `PumpkinSeason`, which asks the clock rather than the answer on screen, so one saved in October and shown offline later has none). The hero carries the site's "Almost there!" box (verify the address, then add a picture), and the site's footer closes the screen. My Profile and Find Friends (the menu under the picture at the top), and friends' profiles, are native screens pushed on top; the profile picture and email verification open the site's pages. Refreshes once a minute while showing, less often the longer nothing changes (up to five minutes; a change or pulling down puts it back to one), and after a game closes. |
| **Profiles** | Native (`Features/Profile/`). My Profile: picture (opens the site's picture page), name and badges, member since, the status line (edited natively), friend requests to accept or decline, requests sent to take back, friends with who is online and Unfriend, experience and what earned it, game stats and star sign. Kept on the device for offline, like the other tabs. Someone else's is kept in memory for the session, so opening it again shows it at once and asks only if it is over a minute old; they all go when a friend is added or let go, and at sign-out. Someone else's: the same as the site shows you, under its rules (a friends-only profile shows a stranger only the name and picture), with Add Friend or Accept/Decline on the banner under the name, where they stand with you in the site's words, and Request Sent and Friends as menus offering Cancel Request and Unfriend. On the banner too: a phone's hero is centred, as the site's is on one (the picture beside the name on a wide window), with their friends, XP and peppers earned at a glance. Opened from Home, a leaderboard row, Settings' View Profile, a friend, a search result, any link in a site page, or a deep link. Changes go as on the web. |
| **Manage Game Data** | Picking one shows what each number becomes and asks before overwriting. The site keeps the progress it replaces as a new save point first, so a restore can be undone from the same list. Older "Spin Only" save points put back the Spin Game alone; one from before an anti-cheat reset can't be restored, and the site allows one restore every 30 seconds. |
| **Messages** | Native (`Features/Messages/`), direct messages between friends, and groups of up to 20 (`GroupViews.swift`, `Core/MessageGroups.swift`; New Group is in New Message, the name on top opens Group Info; the rules are in the site's `docs/MESSAGES.md`). A tab of its own (`MessagesTab`), whose badge is the unread count (the dashboard's, then the screens' own as they read); Message on a friend's profile banner pushes the conversation where the profile is. A notification, a link or `empanadas-io://messages[/<id>]` opens the tab, on the conversation if there is one, with the inbox under it. The inbox: each conversation's last message, when, and how many are unread, newest first, asked for again every 20 seconds while it shows, with Show Older Conversations past the first 50; New Message searches your friends first, then players with a public profile who aren't friends yet, which open their profile; players you blocked are listed under it to unblock. Search Messages (the inbox's search field) finds messages holding every word, any case or accent, newest first with the words marked, More Results for the next page; a result opens its conversation at the message (`around=`), as a tapped quote does, with Show Latest Messages below it until the newest are back; walking a conversation back to search it doesn't put it back in the inbox (`peek=1`). A conversation: bubbles, yours on the right in the accent colour, the time between messages far apart, Seen under your last once they've read it, older messages as you scroll up (Try Again when they couldn't load), and what's new every 4 seconds while it shows (marked read once it's on screen): scrolled to at the end, or shown by a New Message pill while you read further up. A message shows at once, greyed until the site has it; one that didn't go says why, with Try Again or Delete, and Copy in its menu. Sent offline, it waits ("Reconnecting…") and goes by itself once the connection is back, its conversation open or not; one that didn't go is marked in the inbox. A conversation or inbox showing what's kept says so while the site can't be reached. What they send is marked read only while the conversation is on screen, not under their profile pushed over it, and leaving it tells them you stopped typing. A conversation is end-to-end encrypted by default once both players have a key and neither turned off Encrypt New Conversations (Message Settings; a note says so, `DirectMessage.auto`); a lock shows by their name; Turn On or Off Encryption in the menu under their picture changes it for both of you (`Core/MessageCrypto.swift`, CryptoKit; this device's key in the Keychain, this device only, made only when the Keychain says there is none and never written over; handed to the site once a launch and named on every request), sealed as v3 (padded, and committed to, so a report hands the site the words and franking key to check) and opened in `AccountAPI`; what was sent before this device had a key says it can't be read here yet, with Restore, and once per device key, when the backup can be restored from iCloud Keychain here, asks to. Encrypted Messages… (in Message Settings, `Features/Messages/MessageHistoryView.swift`) shows Message Backup (Turn On: a synced passkey on iOS 18 when the account has one, no PIN, or Use a PIN Instead; a passkey that doesn't sync gets a PIN instead) and This iPhone's Restore Messages, with an Advanced page for Encrypt New Conversations, the Backup PIN (Turn On, Change, Turn Off once a passkey restores; a synced passkey added turns it off), passkeys, iCloud Keychain, Turn Off Message Backup and Your Devices. Restore Messages (from iCloud Keychain when the backup is saved there and this device has its secret, else the Backup PIN when there is a backup, otherwise a code for another device of yours to approve, with Use Message Backup Instead and, from a conversation, No Other Device? Ask <name> for Their Copy), Message Backup (set up, change the Backup PIN or turn off; Change PIN asks the current PIN, or a passkey, first, so the backup, its passkeys and its iCloud Keychain copy stay, and I Forgot It makes a new backup; with a passkey or iCloud Keychain copy, too many wrong PINs only lock the PIN; a new PIN is 6 or more digits, one set before still unlocks, deleted after 10 wrong tries; Also Save to iCloud Keychain, on to start, seals the recovery key again under a random secret in a synced Keychain item, `MessageCloudKeychain`, so the player's Apple devices on the same Apple ID restore without the PIN; Save to or Remove From iCloud Keychain later, the first with the PIN; signing out keeps the secret, turning the backup off or deleting the account forgets it; on iOS 18, Add a Passkey seals it for one of the account's passkeys through its PRF output, `Auth/PasskeyPRF.swift`, after the PIN, listed with Remove, and Use a Passkey restores with one of them), Your Devices (from `?devices=1`, with Remove for the others, `forget_key`) and Approve a Device With Its Code (checked against that device's key, then confirmed by its label). The first encrypted conversation opened without a backup offers to set one up, once per device. When another device of yours asks for your messages (the inbox's `pairing_waiting`), the inbox asks: Approve with the code it shows (empty to scan or type it in the panel), Not Me (removes it, `forget_key`) or Later; each is asked once a launch. A conversation shows one notice at a time: a friend's ask for your copy, else your own ask, else some messages can't be read here yet, with Restore, else whose devices changed, with Details. `AccountAPI.historyStep` seals each message's key again for the other device; once this device has its history, its kept conversations are dropped and fetched again (`MessageCache.forgetAccount`). A message opened through a grant from a key never listed as yours says it can't be traced. A friend's copy: the restore screen's Ask <name> for Their Copy asks the other player to send what their device can read here (`AccountAPI.restoreAsk`), shown with this device's code (`MessageCrypto.deviceCode`) and Cancel, then how far it has got, the conversation opened again as it arrives. A friend's ask comes first in the conversation (Review, Later), shows in the inbox as "Asked for your copy of your messages" and is a notification (`RestoreNotification`); Review warns that anyone signed in to their account can ask and shows their device's code, then Send My Copy (`restoreStart`, then `historyStep` over that conversation only, each message checked to be one of theirs) or Decline. When a friend starts sending to one of your devices, your other iPhones are told ("Messages Restored From…"). A grant from a key listed for the other player is traced to them. A new device of the other player's, or their backup turned on, is said in the conversation (`MessageDeviceBook`), and a message sealed on a device never listed for its sender (which the site could have made) says it can't be traced to one of theirs (`DirectMessage.untraced`). Turning encryption on or off leaves a note in the conversation. Once it's on, what was sent before as plain text is sealed too (`AccountAPI.sealHistory`, by whichever device of either player opens it next, a batch at a time, "Encrypting earlier messages…" in the encryption note), and the site takes each only if it commits to exactly the words it had; turning it off leaves everything already sealed as it is. A message that didn't go waits on the device under the account (`UnsentMessages`, `MessageStore`) and is sent again when the conversation next opens, even after the app was closed, in order (one older than ten minutes waits for Send); the ones after it wait their turn, and after "sending too quickly" or the site failing they go by themselves. Verify <name>… in the menu under their picture (`VerifyFriendView`, `AccountAPI+Verify.swift`) shows a code made of both players' devices, the same on both screens, to compare or scan; the lock becomes a shield, and a device or backup added since is asked about before anything is sealed for it. A message that came as plain text in an encrypted conversation says "Not encrypted", and one whose own device says another time or order than the site does says so (`Core/MessageNotes.swift`). Touch and hold one of your own to edit it (for a minute) or delete it for both of you; touch and hold a message to copy it, or report one you received (spam, harassment, inappropriate, something else, with an optional note; one they deleted too, as the site keeps it a while for reports), after which Block is offered; the menu under their picture has View Profile and Block/Unblock. VoiceOver offers the same as actions on the bubble. Touch and hold a message to Reply (it quotes what it answers above its bubble, and a tap on the quote goes to it) or React (👍 ❤️ 😂 😮 😢 🔥); reactions sit under the bubble, and a tap on yours takes it off, on theirs adds the same. Three dots show while they type (the site is told at most every 3 seconds), and Seen says when. What you typed and didn't send stays by account and conversation (`MessageDrafts`, with the messages not sent yet in `MessageKeptFile`: a file of their own out of backups and preferences, cleared at sign-out) and shows in the inbox as Draft. Message Settings (the sliders in the inbox's bar) turns read receipts and the typing indicator off or on, both ways (off, you don't see theirs either), then Encrypted Messages… and About Messages. Delete My Messages Too also takes them out of what this device searches. Links are the ones written with http://, https:// or www., never one with a name before an @. Photos (picked, taken, pasted or dropped in, up to 10 at a time) go in a message each, the caption with the first, and are end-to-end encrypted whatever the conversation's setting (the site's `docs/MESSAGES.md`): made 1080p at most and a WebP on the device, with a ring showing how far it has got, without where and when they were taken (`Core/PhotoEncoder.swift`, the encoder in `WebP/`; a JPEG where the site's `photos.webp` isn't true); a GIF that moves stays one that does (`Core/PhotoEncoder+GIF.swift`, played by `FilmPlayer`, 300 frames at most: a photo with more isn't opened), is shared as a GIF, and keeps still in the conversation under Reduce Motion, in Low Power Mode or with Auto-Play Animated Images off, sealed (`Core/MessagePhoto.swift`) and sent up once, kept sealed until their message goes (`UnsentPhotos`). A tap opens one full screen (`PhotoViewer`), with Share; the device keeps up to 150 MB of them, still sealed (`Core/MessagePhotos.swift`), and in Low Data Mode loads one only when asked. A report of one lets the site open that photo alone. Require Face ID (Message Settings, `Core/MessagesLock.swift`) locks Messages each time the app goes to the background, and takes the words out of notifications; turning it off asks for Face ID too. Friends only, as the site decides: an old friend's conversation stays, without the box to type in, and says why. Everything a player wrote is shown as text (`Text(verbatim:)`). Report and Block are what App Review's guideline 1.2 asks of an app with content between players. Conversations can be pinned (`PinnedConversations`, on this device only) and the inbox narrowed to unread. Mark as Unread (a swipe or a long press) leaves a dot on one until it is opened, on every device. Where the site says `any_reaction`, a message takes any emoji (`ReactionPicker`). A photo the other player sent is checked for nudity on the device (`Core/PhotoCheck.swift`, the website's model as Core ML, made by `scripts/make-photo-check-model.py`) and blurred until tapped if it might be; the answer goes nowhere. |
| **Notifications** | Push notifications from the site through APNs: a new message, a friend request, a request of the player's accepted, and the daily reward reminder at 8PM in the device's time zone when today's isn't claimed yet, which opens Home and is taken off once claimed (the site stops after three go unanswered until the next claim). An encrypted message comes sealed, and the notification extension (`EmpanadasNotifications/`, `Core/MessagePreview.swift`) opens it on the device with a copy of its message key in the App Group's Keychain (`Shared/MessagePreviewStore.swift`, kept by `Core/MessagePreviews.swift`, gone at sign-out); "Sent you a message." (or a photo) stays when it can't, when it was sealed on a device of theirs not seen here before, when only a grant opens it here, or with Show Messages in Notifications off (Message Settings). Broadcasts are the site's channel to every device at once (`BroadcastNotification`, `"broadcast": {"post": <id>}` beside `aps`, thread `broadcast`): news and events, a tap opening the announcement named, or Updates; one that arrives with the app open puts the dot on Home's bell. A message's shows the sender, their picture and the start of the message, grouped by conversation; a message edited before it was read has its notification replaced quietly, and one deleted before it was read is replaced by "Message deleted." and taken off when the app is woken (`MessageRetraction`, the `remote-notification` background mode; one deleted after it was read, by a silent push alone, and many at once by one, `MessagesGone`; what the phone kept of them goes once it is unlocked, `Core/DeletedMessages.swift`), with **Reply** and **Mark as Read** on it, done without opening the app: a reply goes as the conversation's box sends it, after any text still waiting to go to them, and marks what they sent read; one that doesn't go comes back as a notification of the app's own, which opens the conversation with the reply in its box. A friend request's has **Accept** and **Decline**. Replying, accepting and declining need the phone unlocked. A tap opens the conversation, or the profile; one for the conversation on screen isn't shown, and opening a conversation clears its notifications, as reading it on another device does (`MessageReadSync`, a silent push from the site that takes them off up to what was read and sets the badge). The badge is what waits on the player, messages unread and friend requests, and the app keeps it to that as it reads. The app asks first, in context: a card in the Messages inbox until the player has answered the system's question, and Settings' Notifications section (Turn On, or Notification Settings once answered). At sign-out it hands the token back, clears the badge and the delivered notifications, so the next account on the phone doesn't get the last one's. A build run from Xcode registers with APNs' sandbox (`#if DEBUG`), TestFlight and the App Store with production. A friend beating the player's best in Flappy, Tower or Goop's Galaxy is one too (`ScoreNotification`). Settings has a switch for each kind on this device (`PushKind`, sent with the registration): Messages, Friend Requests, Tower Versus Challenges, Friends Beating Your Best, Daily Reward Reminder and Announcements. With Messages off the badge still counts, and a new device asking for the messages still shows. |
| **Find Friends** | Native search as you type, the player's friends first and then everyone else, with exact matches first and more as you scroll. Each result says where you stand (friends, request sent, wants to be your friend, private, not taking requests) and has Add, or Accept and Decline, on it. Until a search, friend requests to answer (the first three; the rest are on My Profile) and your own friends (`FriendsListModel`): the dashboard's ten at once, then a page at a time from `/v2/app/friends.php`, each asked for ten rows before the end with its pictures, and sorted online first or by name as on a profile, or only those online. With everyone loaded, that is done on the device. Who is online is read again as the app comes back, when pulled down, and every one to five minutes, by how many pages are listed. |
| **Tower Versus** | **Challenge** on a friend's profile banner, held on Home and in a conversation's menus (`.game(.tower, .challenge(id))`), and **Tower Versus** on the Games tab and **Versus** in Tower's held-card menu (`.friends`), open Tower at `?challenge=` or `?versus=1`; the match itself is the site's. A challenge sent while the app wasn't connected is a notification (`VersusNotification`, category `tower_challenge`): **Accept** answers and opens the match, **Decline** answers without opening the app, a tap opens Tower on it to decide there. Answered elsewhere or called off, a silent push takes it away (`VersusRetraction`), and one that ran out goes when the app comes to the front. The screen already stays on while a game is up (`RootView`). |
| **Send Feedback** | Native form (`Features/Feedback/`): the site's feedback subjects (an animated profile picture request too, for supporters, which asks for a link to the .gif), the message with the site's length limits, and "I'd like a reply" with the address it goes to. Sent as the web form sends it. Opened from Settings, and in a sheet from any link in a site page (over the game for Spin's Report a Problem, with its subject picked) or a deep link. What was typed and not sent is there the next time it opens, until the app is closed or signed out. Against a site without the endpoint yet it falls back to the web form's subjects. |
| **Alerts** | Banners set in the site's admin (`/v2/admin/alerts`) and sent with the dashboard as `alerts` (`Core/AppAlerts.swift`, `Features/Shared/AlertBanner.swift`), at the top of Home, Games or Settings as each one asks. Info, good news, warning or critical; a button that opens the site's own screens in the app and anything else in Safari; those that can be dismissed stay dismissed on the device until the admin shows one again. Kept offline with the dashboard, and one with an end time comes down on time. As the desktop app. |
| **Updates** | Native (`Features/Updates/`): the site's announcements, from the bell at the top of Home. It reads the same public API the site's Updates page reads, one post a request. Newest first, a card per post (title, who posted it and when, the post), the newest with its title and byline on the wave banner as the site's Updates page shows a post, and a post opened on its own the same, the next one read as the end comes into view, and the ones posted since the player last looked marked New. The bell has a red dot while there is one: Home asks as it shows, at most every ten minutes (the time the site caches the answer for), and opening Updates clears it, as does opening the newest post by itself when it is the only new one. Each post has a Share button for its link. What the player has seen is the newest post's id, kept on the device; the first time, the newest counts as seen, as the site has a new account start with everything read. A link in a post opens the app's own screen where there is one, another site page in a sheet, and anything else in Safari. Links to `/updates` and `/updates?post=<id>` from any site page open it too. |
| **Games** | Native (`Features/Games/GamesView.swift`): **Jump Back In** for the game played last, then a card per game with when it was last played here ("Played 2 hours ago"), the player's place on its leaderboard, and three of their numbers in it from the dashboard (Spin's spins, prestige and ascensions; Flappy's and Tower's best, last and rounds; Goop's Galaxy's best, furthest level and runs). When each game was last played is kept on the device (`Core/PlayHistory.swift`), since the site keeps no such time, and goes at sign-out; a game played only on the website shows no time. Holding a card offers its leaderboard (the Leaderboards tab, on that board), Share My Best (a picture card, `ScoreCard.swift`), Game Center and Report a Problem. At the bottom, Send Feedback, the same screen Settings opens. Each game opens in a full-screen web player. Flappy and Tower use their own close button, which closes the player. Spin draws one only in the app (`data-app-close` in `spin.html`, reported through `bridge.js`); until a game says it has one, or if it fails to load, the player shows a native one. Leaving a game for the homepage or the dashboard closes the player, and a game's links to other site pages (Spin's account button, Report a Problem) open in a sheet over it. The games draw edge to edge (`viewport-fit=cover`) and keep their controls out of the camera housing and the home indicator. |
| **Leaderboards** | Native: Spin, Flappy, Tower and Goop's Galaxy, under the site's banner, which says how fresh the boards are and the player's place on each of the four, and picks the board; under Tower, All Time or Today (today's Daily Tower, the site's `tower_daily`, from 3 AM Eastern), with medals for the top three and the player's own row marked. Everyone or Friends picks who is ranked (`?friends=1`, its own saved copy). Refreshes while showing, at the pace the site's cache rebuilds, and not before the next rebuild when the tab comes back on screen. Rows open the player's native profile. The **Game Center** button opens the same board in Game Center (not on Today, which Game Center doesn't have). |
| **Game Center** | Four Game Center leaderboards, ranked as the site's are: lifetime spins, best Flappy round, tallest Tower, best Goop's Galaxy run (`Core/GameCenter.swift`). The scores are the site's, not the games': every fresh dashboard posts whichever changed since the last post, so a best set on the website or the desktop app gets there too. Signs in to Game Center once the player has signed in to the app; a player not signed in to Game Center is offered GameKit's sign-in from Settings or the Leaderboards tab, never unasked. The Spin Game's 29 achievements are Game Center achievements too: the dashboard lists the ones the site has saved (so one earned on the website or the desktop app unlocks here as well), and the game tells the app the moment one is earned in it (`window.empanadasApp.achievement`), so Game Center's banner comes up mid-game. Settings shows the Game Center name and has **Post Scores to Game Center** to stop posting scores and achievements. |
| **Settings** | The account (picture, name, address) and native controls for theme, privacy and email preferences. The theme is the account's, so it is also read as the app comes to the front (at most every five minutes, and the answer is the Settings screen's too), and applied to the whole window. Also has Manage Game Data (as under Home's Spin Progress chart, and in the desktop app's Settings), notifications, sign out, delete account (a native modal: type DELETE), haptics, clear cache, the version and Send Feedback. |
| **Sign-in** | Native welcome screen (`Features/SignIn/WelcomeView.swift`), on the launch screen's navy: the login page's "Got an account?", with **Yup! Sign In** and **Nope. Create One**. A browser already signed in to Empanadas.io asks "Continue as …?" instead. Sign Out loads out of sight, and again later if it could not reach the site. Sign Out and Forget This iPhone first has the site forget this device's message key and deletes it from the Keychain (`AccountAPI.forgetMessageKey`), so encrypted messages sent after can't be read here; signing in again makes a new one. |
| **Popups** | Connect Apple/Google/GitHub/Discord on the account page goes through the system browser too, using the site's provider hand-off. |
| **Quick actions** | Play Flappy / Spin / Tower / Goop's Galaxy from the Home Screen icon, the game played last first and marked "Jump back in". The app sets them from the play history (`QuickActions.show` in `App/EmpanadasApp.swift`) rather than listing them in Info.plist, so they appear once the app has been opened signed in, and go at sign-out. |
| **Widget** | A Home Screen widget (`EmpanadasWidget/`): small, the game played last to jump back into, with its first number and when; medium, the three played last side by side. Game names and numbers in Poppins, which the widget bundles and registers itself. A tap opens the game (`empanadas-io://play/<game>`). It has none of the app's code or data: the app writes what it shows (`Shared/GamesSnapshot.swift`) to the App Group `group.io.empanadas.app` the two share, whenever the dashboard's numbers or the play history change, and only then asks it to redraw (`Core/HomeScreenWidget.swift`). Signed out, it asks the player to sign in. A second widget, Daily Streak (Home and Lock Screens), shows the streak and whether today's reward is claimed (`Shared/StreakSnapshot.swift`), and comes due by itself. The streak widget claims the daily reward from its button (`ClaimRewardIntent`, run in the app, which has the session). On iOS 18 a Control Center button (`PlayControl`) opens the game played last. **Leaderboard** and **Friends** (medium and large, `SocialViews.swift`) show the player's place on a board with who's around them, and which friends are online. Editing the Leaderboard widget picks the board and whether it ranks everyone or their friends. The app leaves them what it last read (`Shared/SocialSnapshots.swift`), and between its visits they ask the site themselves, about every twenty minutes or at a tap on the time (`Shared/WidgetSite.swift`, the site's `app/widget.php`), with a key the site gives each signed-in device for that alone. It is kept in the Keychain and ends with the sign-in. Half an hour after the last answer, "Online" becomes how long ago that was. |
| **Shortcuts** | "Play Tower on Empanadas", "Open Empanadas messages", "Claim my Empanadas reward" and "Jump back in to Empanadas" for Siri, Spotlight, Shortcuts and the Action button (`Core/Shortcuts.swift`). The games come from the widget's snapshot, so one in early access is there only for players let in. |
| **Spotlight** | Friends and conversations by name (`Core/Spotlight.swift`), never a message's words. Conversations are left out while Messages is locked, and all of it goes at sign-out. |
| **Haptics** | The games' own `navigator.vibrate()` calls (a manual spin, a Flappy crash, a Tower slip or topple) play native haptics: WebKit on iOS has no Vibration API, so `Resources/bridge.js` fills it in, and the Haptics switch in Settings turns it off. Pages can also call `window.empanadasApp.haptic(style)` directly. Tested by `test/iosbridge.test.js` (`npm test`). |
| **Offline** | Home, Leaderboards and Settings keep their last good answer on the device (`Core/OfflineStore.swift`) and open with it at launch and without a connection, saying when it was saved. Settings can't be changed offline. Profile pictures are cached on disk, and one checked with the site in the last day is drawn from there without asking (`PictureFreshness` in `Core/LocalCache.swift`); the player's own is asked for again after a visit to the picture page. How old each screen's answer may be before it asks again by itself is in one place (`CacheAge`), and in Low Data Mode the screens only refresh when pulled down. Every game is saved for offline play as soon as the app is open, signed in, with a connection (`Web/OfflineGames.swift`): a web view nobody sees, on a blank page of the site's, fetches each game's page and every stylesheet, script, picture, sound and font it loads into WebKit's cache, and a game opened offline starts from there. The files are found from the games themselves (`Core/OfflineAssets.swift`: the pages, then what they name, then what their stylesheets and scripts name), plus the sounds and pictures Spin builds the path of in script. It is brought up to date at most every six hours, as the app comes to the front, signs in or gets a connection, asking the site only whether each file changed; not in Low Data Mode. Settings shows whether it is done (**Offline Games**), and Clear Cache saves them again. The games keep their saves on the device and sync them when back online. Everything refreshes when the connection returns. |
| **iPad and Mac** | One app for iPhone and iPad, which also runs on Apple silicon Macs as an iPad app, in a window that can be as wide as the display. On a wide window the native screens stop growing and centre: the dashboard and profiles at 1100 points, in two columns of cards that each go to the shorter column, and the games there too, three across; lists, forms and search at 720 (`ReadableWidth` in `Features/Shared/Components.swift`). From iOS 18, Home, Games and Leaderboards head that column with their large title (`ColumnTitle`), which the system would leave at the window's edge. The stat tiles and game cards fill their rows evenly rather than leaving holes (`BalancedGrid`). The share sheet is a popover there, and Settings' questions point at the button that asked. Messages has the inbox and the conversation side by side. With a keyboard: ⌘1 to ⌘4 for the tabs, ⌘N New Message, ⌘F Search Messages, ⌘, Settings (`App/AppCommands.swift`). Narrower than that, as in Split View, they are the phone's screens. |
| **Deep links** | `empanadas-io://home`, `://games`, `://leaderboard` (`/<board>` for one of them, with `?friends=1` among friends), `://settings`, `://play/<game>`, `://profile`, `://profile/<id>`, `://friends`, `://messages` (`/<id>` for the conversation with that player), `://feedback` (`?reason=<subject>`) and `://updates` (`/<id>` for one post) open native screens (`://play/tower` takes `?vs=<match>`, `?challenge=<player>` or `?versus`). `://signin?code=` finishes a sign-in the app started, and `://auth?...` connecting a provider, each only while one is under way. Anything else is ignored. Universal links to the games, leaderboard, updates, messages and profiles on empanadas.io open the same screens (the paths are in the site's `apple-app-site-association`), and a new device's QR code (`/v2/messages#pair=<code>`) opens Approve a Device with its code filled in. A link opened while signed out waits up to ten minutes for the sign-in, and one opened over a sheet closes it, unless the sheet is mid-work. |

The navigation rules (`Core/SiteURLs.swift`) port `lib/urls.js` one-for-one,
and the tests port `test/urls.test.js`. If you change a rule on one side,
change it on the other.

## Building

You need a Mac with Xcode 16 or later, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).
The Xcode project is generated from `project.yml` and is not checked in.

```sh
brew install xcodegen
cd ios
xcodegen generate
open Empanadas.xcodeproj
```

The signing team is set in `project.yml` (`DEVELOPMENT_TEAM`).
The code is Swift 6, with complete concurrency checking: a data race is a
compile error, and anything not on the main actor that touches the UI is
caught at build time.
Then run on a simulator or a device. To run the unit and UI tests, use ⌘U, or:

```sh
xcodebuild test -project Empanadas.xcodeproj -scheme Empanadas \
  -destination 'platform=iOS Simulator,name=iPhone 16' CODE_SIGNING_ALLOWED=NO
```

The `iOS` GitHub Actions workflow does the same on every change under `ios/`,
on an iPhone simulator and on the largest iPad one, side by side. Its "Build and
test" job passes once both have, and is meant to be a required check on `main`.

Both runs also draw the native screens with a made-up account
(`EmpanadasTests/ScreenshotTests.swift`): on the iPhone its own screen both ways
round, and one tall enough for all that scrolls at the usual text size, a larger
one in dark mode and the largest there is; on the iPad its screen both ways
round, Split View, a 1600-point Mac window and large text. The sideways, tall and
large ones take in the smaller screens too (a conversation, a friend's profile,
Find Friends, Sessions and more). They are uploaded as the run's
**screenshots-iphone** and **screenshots-ipad** artifacts, for checking a layout change at every size without a
device. To draw them locally, give the test a folder (it signs the simulator's
copy of the app in as the made-up account, so it is skipped otherwise):

```sh
TEST_RUNNER_SCREENSHOTS_DIR=/tmp/screenshots xcodebuild test -project Empanadas.xcodeproj \
  -scheme Empanadas -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M4)' \
  -only-testing:EmpanadasTests/ScreenshotTests CODE_SIGNING_ALLOWED=NO
```

The iPhone run also has Apple's accessibility audit check the main screens
(`EmpanadasUITests/`). It opens the Debug build with `-demoScreen <name>`,
which shows that screen with the made-up account (`App/DemoData.swift`).
Findings checked to be false positives are filtered in the test, each with its
reason (contrast is measured again from the pixels); a failing screen is saved
with the findings outlined under `audit/` in screenshots-iphone.

## Text and translations

The app, its widgets and its notifications are in English and Spanish, by the
device's language. User-facing text is in String Catalogs
(`Localizable.xcstrings` in the app, widget and notification folders,
`InfoPlist.xcstrings`, and `AppShortcuts.xcstrings` for what Siri hears).
SwiftUI literals are picked up by the build; wrap other strings in
`String(localized:)`. Counts pass the number into the string and take their
plural forms from the catalog.

A new string needs its Spanish: `EmpanadasTests/SpanishTests.swift` fails on
one without it, or with other arguments than the English. Names and symbols are
marked "Don't Translate". To see the iPhone's screens in Spanish, start the
`iOS` workflow by hand with `es` as its language.

For friends to proofread or translate, `Translations/` has the catalogs as one
CSV per language (its README is written for them):

```
npm run strings:export               # every language
npm run strings:export -- fr         # one language, new or not
npm run strings:import -- --dry-run  # what would change
npm run strings:import               # or: -- path/to/es.csv
npm run strings:sync                 # both: the CSVs win, then get the new strings
```

On a pull request that changes `ios/`, the `iOS` workflow syncs and commits the
result to its branch, so pull before you push again. The CSVs win: change the
wording there, as an edit to a translation in Xcode is overwritten. New strings
still start in Xcode. Strings with a missing `{placeholder}`, or whose English
has changed since the export, are skipped with a warning. Corrected English goes
in the catalog, not the Swift code.

What the site sends stays in English (posts, the games, sign-in and other web
pages, account activity), apart from how long ago something was ("3 days ago"),
ranks, the parts of a player's XP and star signs, which the app words itself
(`PresenceWords`, `SiteNames`), and notifications: the app registers its
language with the site, whose `html/v2/_push.php` has the words. Words that
start a line take `capitalizedFirst` ("Hace 3 días").

## Before submitting to the App Store

- Set up Game Center (below).
- Set up push notifications: the app has the `aps-environment` entitlement,
  so automatic signing turns Push Notifications on for the App ID. In
  Certificates, Identifiers & Profiles > Keys, make a key with Apple Push
  Notifications service (APNs) enabled and keep its `.p8` somewhere safe (it
  can be downloaded once). Until the server has it, devices register but
  nothing is sent.
- Register the App Group `group.io.empanadas.app` for the team, with the
  app (`io.empanadas.app`), the widget (`io.empanadas.app.widget`) and the
  notification extension (`io.empanadas.app.notifications`) in it.
  Xcode's automatic signing usually does this the first time it signs them
  with the group in their entitlements; Xcode Cloud needs the widget's App ID
  to exist too, and the extension's. Without the group the widget only ever
  asks to sign in and encrypted messages keep "Sent you a message.".
- Turn on Communication Notifications for the app's App ID (its entitlement
  asks for it), which puts the sender's picture on a message's notification.
- Set up Sign in with Apple. It is the site's (Empanadas-io's
  `docs/APPLE-SIGN-IN.md`): the app signs in through the site's login page, so
  Continue with Apple shows there once the server has its key, with nothing to
  change in the app.
- Check `Resources/PrivacyInfo.xcprivacy` against the privacy policy, and fill
  in the matching App Privacy answers in App Store Connect.
- Replace the app icon if you want a dedicated one. The current one is
  `icon.png` from the desktop app, scaled up.
- Add screenshots, a description, a support URL and a privacy policy URL in
  App Store Connect. The screenshots (iPhone 6.9" and iPad 13") and the
  iOS 27 creative assets (product page header, search results) are in
  [AppStore/](AppStore/README.md).
- Licensing: the repo is GPL-3.0, and App Store terms are widely considered
  incompatible with the GPL for code the publisher doesn't own outright. As
  the copyright holder you can publish your own code. Be careful with outside
  contributions to `ios/` (for example, require a CLA, or license `ios/`
  separately).

## Game Center

The app has the Game Center entitlement (`Resources/Empanadas.entitlements`),
so automatic signing turns the capability on for the App ID. The leaderboards
themselves live in App Store Connect: in the app's Game Center settings, add
four **Classic** leaderboards with these IDs (`gameCenterLeaderboardID` in
`Core/GameCenter.swift`; an ID can never be changed or reused once made):

| Leaderboard ID | Name | Score format | Submission | Sort | Suffix |
|---|---|---|---|---|---|
| `io.empanadas.app.leaderboard.spin` | Most Manual Spins | Integer | Best Score | High to Low | spins |
| `io.empanadas.app.leaderboard.flappy` | Best Flappy Scores | Integer | Best Score | High to Low | points |
| `io.empanadas.app.leaderboard.tower` | Tallest Towers | Integer | Best Score | High to Low | floors |
| `io.empanadas.app.leaderboard.goop` | Goop's Galaxy Aces | Integer | Best Score | High to Low | points |

Spin's score is the lifetime total, which only grows, so Best Score always
shows the latest. Then, on the version's page, tick **Game Center** and add
the four leaderboards to it: a leaderboard goes live with the first version
that includes it. Until they exist, posting fails quietly (and is tried again
with the next dashboard) and the Game Center button has no board to show;
nothing else in the app depends on them.

To try it before release, run a development build on a device signed in to
Game Center (it posts to Game Center's sandbox, not the live boards), play a
round, and the score shows on the board once the dashboard has refreshed.

### Achievements

The Spin Game's achievements (`SpinAchievement` in `Core/GameCenter.swift`,
from `givea()` in the site's `_spin.js`) need adding the same way, in the
app's Game Center settings under **Achievements**. Each is one achievement,
not achievable more than once, with the ID below; the titles and earned
descriptions are the site's own, without its markup. The points come to
905 of Game Center's 1,000, leaving room for more. Each also needs a
square image (512×512 or 1024×1024); the game's trophy or medals will do.

| Achievement ID | Title | Points | Hidden | Pre-earned description | Earned description |
|---|---|---|---|---|---|
| `io.empanadas.app.achievement.spin.first_spin` | The Start of Spin | 5 | No | Make your very first spin. | Make your very first spin! They grow up so fast. |
| `io.empanadas.app.achievement.spin.first_medal` | A Shiny Beginning | 10 | No | Earn a medal in the Spin Game. | Earn your very first Medal! |
| `io.empanadas.app.achievement.spin.one_thousand` | Ice Cold Spinner | 10 | No | Surpass 1,000 spins. | Surpass 1,000 spins. Way to go superstar! |
| `io.empanadas.app.achievement.spin.ten_thousand` | 10 Karats of Gold | 20 | No | Surpass 10,000 spins. | Surpass 10,000 spins! That's the spirit! |
| `io.empanadas.app.achievement.spin.fifty_thousand` | Half-done Baking | 30 | No | Achieve 50,000 spins. | Achieve 50,000 spins! You're halfway to Prestiging! |
| `io.empanadas.app.achievement.spin.prestige_one` | 1st Time Letting Go? | 30 | No | Prestige for the first time. | Starting over helps bring new beginnings. Your first prestige! |
| `io.empanadas.app.achievement.spin.prestige_two` | I've Been Here Before | 20 | No | Prestige twice. | Prestige for a second time! It's starting to click, huh? |
| `io.empanadas.app.achievement.spin.prestige_five` | High Five Steaks | 30 | No | Reach your fifth Prestige. | Your fifth Prestige! Not all cowboys have their boots. |
| `io.empanadas.app.achievement.spin.prestige_ten` | Hang Ten | 40 | No | Reach your tenth Prestige. | Your tenth Prestige! The sky is your limit, and the clouds await. |
| `io.empanadas.app.achievement.spin.prestige_twentyfive` | The Strive for Twenty-Five | 50 | No | Reach your 25th Prestige. | Have you tried turning it off and back on again 25 times? Well, you have. |
| `io.empanadas.app.achievement.spin.prestige_fifty` | Halfway Finished or Halfway Started? | 60 | No | Reach your 50th Prestige. | The clouds are the closest and farthest yet. I'm sure you'll Ascend in no time. |
| `io.empanadas.app.achievement.spin.prestige_hundred` | A Tough Choice | 80 | No | Reach your 100th Prestige. | You've been here 100 times. The choice is yours. You were made to answer this calling. |
| `io.empanadas.app.achievement.spin.ascend_one` | Answer The Call | 80 | No | Ascend for the first time. | You chose to answer your sacred calling in the sky. Sacrificing everything for the good of humanity. |
| `io.empanadas.app.achievement.spin.ascend_two` | The Phone Rings Twice | 50 | No | Ascend twice. | You've answered your calling to the clouds twice. Many cannot boast such brave acts of selflessness. |
| `io.empanadas.app.achievement.spin.ascend_three` | Loud and Clear | 50 | No | Ascend three times. | No temptation will curb your dedication. After all, the third time is the most charming of them all. |
| `io.empanadas.app.achievement.spin.ascend_four` | Four Score & 400 Prestiges Ago | 50 | No | Ascend four times. | An even number: 4. Will this be enough to sate your appetite for success? What more is there to prove? |
| `io.empanadas.app.achievement.spin.ascend_five` | The Inevitable Fall | 60 | No | Ascend five times. | This was never for Empanadas, was it? You have your own motives. Your actions have dire consequences. |
| `io.empanadas.app.achievement.spin.ascend_hundred` | A Cry for Help | 100 | Yes | Ascend 100 times. | You've ascended 100 times. That's concerning. Very concerning. |
| `io.empanadas.app.achievement.spin.ascend_one_thousand` | Cheater Cheater Empanada Eater | 10 | Yes | Ascend 1,000 times. | You cheated. Right? Please tell me you cheated. |
| `io.empanadas.app.achievement.spin.superstar_spinner` | Superstar Spinner | 20 | No | Spin over 10 times a second for a while. | Way to go Superstar! You spin empanada dough quite fast with your hands. |
| `io.empanadas.app.achievement.spin.first_autospinner` | Wait! We have Technology | 10 | No | Buy your first Auto Spinner. | Use the power of mindless robots to bake your Empanadas for you. |
| `io.empanadas.app.achievement.spin.first_burnt` | Forgot the Oven | 5 | No | Burn an Empanada. | Burn your first Empanada. There there, it happens to the best of us. |
| `io.empanadas.app.achievement.spin.second_burnt` | The Zap Strikes Back | 5 | No | Burn two Empanadas. | Clumsy or careless? Your poor empanada didn't need to be burnt twice. |
| `io.empanadas.app.achievement.spin.ten_burnt` | Be At-Ten-tive | 10 | No | Burn 10 Empanadas. | You've burnt through a lot of dough! 10 burnt to be exact. |
| `io.empanadas.app.achievement.spin.twentyfive_burnt` | House Fire | 15 | No | Burn 25 Empanadas. | Your unattended oven caught the house on fire! Guess that's your karma for burning 25 empanadas. |
| `io.empanadas.app.achievement.spin.onehundred_burnt` | Pyromaniac | 25 | No | Burn 100 Empanadas. | You have burnt 100 empanadas. Guess cooking isn't really your thing, huh? |
| `io.empanadas.app.achievement.spin.gimme_space` | Give Me Some Space | 10 | Yes | Find another way to spin. | Magical! Use the space-bar to earn spins. |
| `io.empanadas.app.achievement.spin.debug_nerd` | Nerding Out | 10 | Yes | Find the debug menu. | You discovered the debug menu, for nerds. 6 figure salary, here you come! |
| `io.empanadas.app.achievement.spin.buy_extinguisher` | Feel the Burn! Or don't! | 10 | No | Buy your first Extinguisher. | Your first extinguisher, just to be safe. |

Then add them to the version's Game Center section with the leaderboards.
An achievement goes out once per Game Center player (the app remembers which
it has reported), with Game Center's banner when it is earned in the app's
Spin player and quietly when it comes from the dashboard or a save loading in
the game (earned earlier, or somewhere else). One the site adds later is skipped until it is in
`SpinAchievement` and App Store Connect both.

## Next steps

- **Offline play from the site's service worker.** The games are saved into
  WebKit's HTTP cache (`OfflineGames`), which serves a file the game asks
  for while its page loads however old it is, but one asked for later (a
  sound the first time it plays) only while the site's caching headers say it
  is fresh. The site keeps the games' sounds, fonts and pictures fresh for a
  week, and the app brings its copy up to date every six hours online, so a game
  opened offline has them for a week after the last connection. The desktop
  app uses the site's service worker instead (`sw.js`, `lib/offline.js`),
  which serves every saved file however long it has been. WKWebView only runs
  service workers for App-Bound Domains (`WKAppBoundDomains`), which also
  blocks script injection in every web view not limited to those domains, so
  that is only worth it if a week turns out not to be enough, and needs
  testing on a device against the sign-in popups before it ships.
