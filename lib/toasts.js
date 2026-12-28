'use strict';

// Windows notifications that still work after the app has quit: what they are drawn from, and what each was about.
// Electron's own don't say which one was clicked once the app that showed it is gone, so the app writes the XML: "launch" does.

const HELD = 50;
// Windows drops one after three days.
const KEEP = 4 * 24 * 60 * 60 * 1000;

const ENTITIES = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&apos;' };
const esc = (value) => String(value === undefined || value === null ? '' : value).toWellFormed()
	.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\ufffe\uffff]/g, '').replace(/[&<>"']/g, (c) => ENTITIES[c]);

// actions: button texts. picture: a file's path. The arguments are those Electron reads (type, action, tag).
function toastXml({ id, title, body, picture = null, actions = [], reply = false }) {
	const args = (type) => esc('type=' + type + '&tag=' + id);
	const button = (text, i) => '<action activationType="foreground" arguments="' + args('action&action=' + i) + '" content="' + esc(text) + '"/>';
	return '<toast launch="' + args('click') + '"><visual><binding template="ToastGeneric">' +
		'<text>' + esc(title) + '</text>' + (body ? '<text>' + esc(body) + '</text>' : '') +
		(picture ? '<image placement="appLogoOverride" hint-crop="circle" src="' + esc(picture) + '"/>' : '') +
		'</binding></visual>' +
		(reply || actions.length ? '<actions>' +
			(reply ? '<input id="reply" type="text" placeHolderContent="Message"/>' +
				'<action activationType="foreground" arguments="' + args('reply') + '" content="Reply" hint-inputId="reply"/>' : '') +
			actions.map(button).join('') + '</actions>' : '') + '</toast>';
}

function tagOf(args) {
	return new URLSearchParams(String(args || '')).get('tag') || null;
}

// store: { get, set, reset }. What each one opens (route) and can be answered with (about), by id.
function createKept({ store, now = () => Date.now() }) {
	const list = () => (Array.isArray(store.get().notes) ? store.get().notes : []).filter((n) => n && n.id && now() - n.at < KEEP);
	const drop = (id) => {
		const notes = list();
		const rest = notes.filter((n) => n.id !== id);
		if (rest.length !== notes.length) store.set({ notes: rest });
	};
	return {
		keep(id, { route = null, about = null }) {
			store.set({ notes: [...list().filter((n) => n.id !== id), { id, at: now(), route, about }].slice(-HELD) });
		},
		take(id) {
			const kept = list().find((n) => n.id === id) || null;
			if (kept) drop(id);
			return kept;
		},
		drop,
		clear: () => store.reset()
	};
}

module.exports = { toastXml, tagOf, createKept, HELD, KEEP };
