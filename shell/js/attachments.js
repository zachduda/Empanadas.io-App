// The photos picked for each conversation's next messages, made ready while the caption is typed: compressed here (dm_photo.js, the website's own), sealed and held by the main process (lib/api.js holdPhoto()). Kept while the app runs.

import { h, replace, icon } from './dom.js';
import { act } from './data.js';
import { pictureAt } from './photos.js';
import './dm_photo.js';

const PHOTO = window.dmPhoto;
const CODECS = '/photo/';
const AT_ONCE = 10;
// lib/dme2ee.js PHOTO_PAD: what a photo is padded to before it is sealed.
const PAD = 16384;

export const PICTURES = PHOTO.ACCEPT;
export const picturesIn = (files) => Array.from(files || []).filter(PHOTO.isPicture);

const picked = new Map();
export const attachedTo = (id) => picked.get(id) || [];
// Told the conversation whose photos changed.
let changed = () => {};
export function onAttached(fn) { changed = fn || (() => {}); }

// How far a photo has got, as a ring around the number.
function progressRing() {
	const svg = (name, attrs, ...kids) => {
		const node = document.createElementNS('http://www.w3.org/2000/svg', name);
		for (const [k, v] of Object.entries(attrs)) node.setAttribute(k, v);
		node.append(...kids);
		return node;
	};
	const ring = (cls) => svg('circle', { class: cls, cx: 22, cy: 22, r: 19, pathLength: 100 });
	const words = h('span', { 'aria-hidden': 'true' });
	const node = h('div', { class: 'dm-attached-wait', role: 'progressbar', 'aria-label': 'Compressing the photo', 'aria-valuemin': '0', 'aria-valuemax': '100' },
		svg('svg', { viewBox: '0 0 44 44', 'aria-hidden': 'true' }, ring('track'), ring('done')), words);
	const show = (share) => {
		const percent = Math.round(share * 100);
		node.setAttribute('aria-valuenow', percent);
		node.style.setProperty('--done', percent);
		words.textContent = percent + '%';
	};
	show(0);
	return { node, show };
}

// rules: the site's `photos` ({ max_bytes, webp }). nonce(): a new message's. say(text, kind): a toast.
export async function attach(id, files, rules, { nonce, say }) {
	const pictures = picturesIn(files);
	if (!pictures.length) {
		if (files.length) say('Only pictures can be sent.', 'info');
		return;
	}
	const room = AT_ONCE - attachedTo(id).length;
	if (pictures.length > room) say('Up to ' + AT_ONCE + ' photos at a time.', 'info');
	const taken = pictures.slice(0, Math.max(0, room)).map((file) => ({ file, photo: { nonce: nonce(), busy: true, off: new AbortController(), ring: progressRing() } }));
	picked.set(id, attachedTo(id).concat(taken.map((t) => t.photo)));
	changed(id);
	const maxBytes = Math.floor(Number(rules.max_bytes) / PAD) * PAD;
	// One after another, so a few large ones never take the memory of all at once.
	for (const { file, photo } of taken) {
		if (!attachedTo(id).includes(photo)) continue;
		let trouble = null;
		try {
			const { bytes } = await PHOTO.prepare(file, { maxBytes, webp: !!rules.webp, onProgress: photo.ring.show, base: CODECS, signal: photo.off.signal });
			const held = await act('holdPhoto', { nonce: photo.nonce, bytes });
			if (held.ok) Object.assign(photo, held.data, { busy: false });
			else trouble = held.error.message;
		} catch (err) {
			if (err.message === 'called_off') continue;
			trouble = err.message === 'too_large' ? 'That photo is too large to send.' : "That picture couldn't be opened. Try a JPEG, PNG, HEIC, WebP or GIF.";
		}
		if (trouble) {
			detach(id, photo);
			say(trouble, 'error');
		} else if (!attachedTo(id).includes(photo)) {
			act('dropPhoto', { nonce: photo.nonce });
		}
		changed(id);
	}
}

export function detach(id, photo) {
	if (photo.busy) photo.off.abort();
	else act('dropPhoto', { nonce: photo.nonce });
	const left = attachedTo(id).filter((p) => p !== photo);
	if (left.length) picked.set(id, left);
	else picked.delete(id);
}

// For their messages: they are the sender's now.
export function takeAttached(id) {
	const list = attachedTo(id);
	picked.delete(id);
	return list;
}

// At sign-out.
export function forgetAttached() {
	picked.clear();
}

export function drawAttached(bar, id, removed) {
	const list = attachedTo(id);
	replace(bar, list.map((p, i) => {
		const off = h('button', { type: 'button', title: 'Take it off', 'aria-label': list.length === 1 ? "Don't send this photo" : "Don't send photo " + (i + 1) }, icon('close'));
		off.addEventListener('click', () => { detach(id, p); removed(); });
		return h('div', { class: 'dm-attached-one' }, p.busy ? p.ring.node : h('img', { src: pictureAt(p.src), alt: 'Photo ' + (i + 1) + ' to send', draggable: 'false' }), off);
	}));
	bar.hidden = !list.length;
}
