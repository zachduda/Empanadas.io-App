// About Messages: from Message Settings, and once after the first sign-in on a new install (mandatory: only Got It closes it). As iOS: AboutMessagesView.swift.

import { h, icon, button } from './dom.js';

const SEEN_KEY = 'messages.aboutSeen';

const POINTS = [
	['usersFill', '#7952b3', 'Just You and Your Friends',
		"Message any player you're friends with, or start a group. Only the people in a chat can see it."],
	['lockFill', '#1f9d55', 'Private by Default',
		'New conversations are end-to-end encrypted when you and your friend both have it on, and it starts on. Messages are locked on your device and only unlocked on yours and theirs. Not even Empanadas.io can read them.'],
	['keyFill', '#f08000', 'Your Keys Stay With You',
		"Each of your devices has its own key, locked by this computer's keychain. To add a new device, approve it from one you already have with a short code or QR code. You'll also see a note when a new device joins a conversation."],
	['history', '#2e82ef', 'Getting Your Messages Back',
		'Turn on Message Backup in Encrypted Messages, with your passkey or a PIN, and a new phone or computer can restore your messages. You can also approve a new device from one you already have.'],
	['sliders', '#5856d6', "You're in Control",
		"Read receipts and the typing indicator are on to start. Change them anytime in Message Settings. Fewer people need the rest, so it's in Encrypted Messages, under Advanced."],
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
				(document.activeElement === done ? text : done).focus();
			}
		};
		const done = button('Got It', close, { kind: 'about-done' });
		const text = h('div', { class: 'about-messages-scroll', role: 'region', tabindex: '0', 'aria-labelledby': 'about-messages-title' },
			h('div', { class: 'about-messages-body' },
				h('div', { class: 'about-messages-hero', 'aria-hidden': 'true' }, icon('messageFill'), h('span', { class: 'about-messages-lock' }, icon('lockFill'))),
				h('h2', { id: 'about-messages-title' }, 'About Messages'),
				h('p', { class: 'about-messages-sub' }, "Chat with friends, privately. Here's how it works."),
				h('ul', { class: 'about-messages-list' }, POINTS.map(([name, color, title, words]) =>
					h('li', null,
						h('span', { class: 'about-messages-icon', style: { backgroundColor: color } }, icon(name)),
						h('div', null, h('h3', null, title), h('p', null, words)))))));
		const sheet = h('div', { class: 'about-messages', role: 'dialog', 'aria-modal': 'true', 'aria-labelledby': 'about-messages-title' },
			h('div', { class: 'about-messages-drag' }),
			text,
			h('div', { class: 'about-messages-foot' }, done));
		document.addEventListener('keydown', onKey, true);
		document.body.appendChild(sheet);
		done.focus();
	});
	return open;
}
