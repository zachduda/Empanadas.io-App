'use strict';

// Tells the site the player is here, so friends see them online while the app is in use, as sendPing() does on the website.

// The site counts a player as online for ten minutes.
const SEEN_FOR = 550 * 1000;

// isHere: signed in, online, and at the computer with the window showing. markSeen: resolves to when the site last had them online, or null.
function createPresence({ isHere, markSeen, now = () => Date.now() }) {
	let seenAt = null;
	let player = 0;
	let asking = null;

	return {
		async check() {
			const age = seenAt === null ? Infinity : now() - seenAt;
			// Below zero: the clock was set back.
			if (asking === player || (age >= 0 && age < SEEN_FOR) || !isHere()) return;
			const asked = asking = player;
			let seen = null;
			try {
				seen = await markSeen();
			} catch (err) {
				// Asked again at the next check.
			}
			if (asked !== player) return;
			asking = null;
			if (seen !== null) seenAt = seen;
		},
		// Another account from here on.
		forget() {
			player++;
			seenAt = null;
			asking = null;
		}
	};
}

module.exports = { createPresence, SEEN_FOR };
