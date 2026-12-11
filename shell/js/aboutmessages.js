// About Messages: from Message Settings, and once after the first sign-in on a new install (mandatory: only Got It closes it). As iOS: AboutMessagesView.swift.

import { h, icon, button } from './dom.js';

const SEEN_KEY = 'messages.aboutSeen';

const POINTS = [
	['users', '#7952b3', 'Just You and Your Friends',
		"Message any player you're friends with. Chats stay between the two of you."],
	['lock', '#1f9d55', 'Private by Default',
		'New conversations are end-to-end encrypted when you and your friend both have it on, and it starts on. Messages are locked on your device and only unlocked on yours and theirs. Not even Empanadas.io can read them.'],
	['key', '#f08000', 'Your Keys Stay With You',
		"Each of your devices has its own key, locked by this computer's keychain. To add a new device, approve it from one you already have with a short code or QR code. You'll also see a note when a new device joins a conversation."],
	['history', '#2e82ef', 'Getting Your Messages Back',
		"Turn on Message Backup with a PIN of 6 or more digits to restore your messages on a new device. You can also restore from another device of yours, or ask a friend to send their copy. Without one of these, older encrypted messages can't be opened on a new device."],
	['sliders', '#5856d6', "You're in Control",
		"Read receipts, the typing indicator and encryption for new conversations are all on to start. Change them anytime in Message Settings. Turn encryption on or off for one conversation from its menu, and you'll both see a note."],
	['hand', '#d9534f', 'Keep It Friendly',
		'Mute, block or report anyone. A report shares only that message with Empanadas.io so we can check it, even in an encrypted chat.']
];

function read() {
	try { return localStorage.getItem(SEEN_KEY); } catch (err) { return null; }
}

function write(value) {
	try { localStorage.setItem(SEEN_KEY, value); } catch (err) { /* asked again next launch */ }
}

// Once a launch, before the first sign-in is shown: an app that already kept something from before has been used, so it isn't shown there.
export function markExistingInstall(usedBefore) {
	if (read() === null) write(usedBefore ? '1' : '0');
}

export function needsAboutMessages() {
	return read() === '0';
}

let open = null;

export function openAboutMessages({ mandatory = false } = {}) {
	if (open) return open;
	const returnFocus = document.activeElement;
	open = new Promise((resolve) => {
		const close = () => {
			document.removeEventListener('keydown', onKey, true);
			sheet.remove();
			if (mandatory) write('1');
			open = null;
			if (returnFocus && returnFocus.focus && document.contains(returnFocus)) returnFocus.focus();
			resolve();
		};
		const onKey = (e) => {
			if (e.key === 'Escape') {
				e.preventDefault();
				e.stopPropagation();
				if (!mandatory) close();
			} else if (e.key === 'Tab') {
				e.preventDefault();
				done.focus();
			}
		};
		const done = button('Got It', close, { kind: 'about-done' });
		const sheet = h('div', { class: 'about-messages', role: 'dialog', 'aria-modal': 'true', 'aria-labelledby': 'about-messages-title' },
			h('div', { class: 'about-messages-drag' }),
			h('div', { class: 'about-messages-scroll' },
				h('div', { class: 'about-messages-body' },
					h('div', { class: 'about-messages-hero', 'aria-hidden': 'true' }, icon('message'), h('span', { class: 'about-messages-lock' }, icon('lock'))),
					h('h2', { id: 'about-messages-title' }, 'About Messages'),
					h('p', { class: 'about-messages-sub' }, "Chat with friends, privately. Here's how it works."),
					h('ul', { class: 'about-messages-list' }, POINTS.map(([name, color, title, text]) =>
						h('li', null,
							h('span', { class: 'about-messages-icon', style: { background: color } }, icon(name)),
							h('div', null, h('h3', null, title), h('p', null, text))))))),
			h('div', { class: 'about-messages-foot' }, done));
		document.addEventListener('keydown', onKey, true);
		document.body.appendChild(sheet);
		done.focus();
	});
	return open;
}
