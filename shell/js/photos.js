// Photos in a conversation: in the bubble, and full size over the window. The main process fetches and opens them (lib/api.js photo()); this page only gets an address to show one at.

import { h, replace, icon, button, iconButton } from './dom.js';
import { act } from './data.js';

const WIDEST = 320;
const TALLEST = 380;

const NOTES = {
	failed: ['refresh', "Couldn't load. Try again"],
	broken: ['alert', "This photo can't be shown"],
	gone: ['image', "This photo isn't here any more"]
};

// One that moves is still under Reduce Motion, until it is opened.
export function pictureAt(src) {
	return window.matchMedia('(prefers-reduced-motion: reduce)').matches ? src + '&still=1' : src;
}

// Room for a caption's words, whatever the photo's shape.
export function photoWidth({ width = WIDEST, height = 240, caption = '' }) {
	return Math.max(caption ? 220 : 140, Math.round(width * Math.min(1, WIDEST / width, TALLEST / height)));
}

export function photoName(m, them) {
	return (m.from_me ? 'Photo you sent' : 'Photo from ' + (them || 'them')) + (m.photo.caption ? ': ' + m.photo.caption : '');
}

// One conversation's. them(): the other player's name. onOpen(m, src): a photo was clicked. One not sent yet goes by its message's nonce.
export function createPhotos({ scroller, them, onOpen }) {
	// A view outlives redraws, so a picture never flashes.
	const views = new Map();
	const near = new IntersectionObserver((seen) => {
		for (const s of seen) {
			if (!s.isIntersecting) continue;
			near.unobserve(s.target);
			for (const v of views.values()) if (v.node === s.target) load(v);
		}
	}, { root: scroller, rootMargin: '600px 0px' });

	function paint(v) {
		const name = photoName(v.m, them());
		const painted = v.state + '|' + v.src + '|' + name;
		if (v.painted === painted) return;
		v.painted = painted;
		const note = NOTES[v.state];
		v.node.setAttribute('aria-label', v.src ? name + '. Open' : note ? name + '. ' + note[1] : name);
		// Not disabled: it would take the right click with it.
		v.node.setAttribute('aria-disabled', String(!v.src && v.state !== 'failed'));
		if (v.src) {
			const img = h('img', { src: pictureAt(v.src), alt: '', draggable: 'false' });
			img.addEventListener('error', () => { v.src = ''; v.state = 'failed'; paint(v); });
			replace(v.node, img);
		} else {
			replace(v.node, h('span', { class: 'dm-photo-note' + (note ? '' : ' loading') }, icon(note ? note[0] : 'image'), note ? note[1] : null));
		}
	}

	const keyOf = (m) => (m.id ? m.id : 'n' + m.nonce);

	async function load(v) {
		if (v.src || v.state === 'loading' || v.state === 'broken' || v.state === 'gone') return;
		v.state = 'loading';
		paint(v);
		const result = await (v.m.id ? act('openPhoto', { message: v.m.id }) : act('unsentPhoto', { nonce: v.m.nonce }));
		if (result.ok && result.data && result.data.src) {
			v.src = v.full = result.data.src;
			v.state = '';
		} else {
			const code = result.error && result.error.code;
			v.state = code === 'not_found' || code === 'photo_lost' ? 'gone' : code === 'bad_photo' ? 'broken' : 'failed';
		}
		paint(v);
	}

	return {
		view(m) {
			let v = views.get(keyOf(m));
			if (!v) {
				const src = m.photo.src || '';
				v = { node: h('button', { type: 'button', class: 'dm-photo' }), state: m.photo.broken ? 'broken' : '', src, full: src, painted: null };
				v.node.addEventListener('click', () => {
					if (v.src) onOpen(v.m, v.full);
					else if (v.state === 'failed') load(v);
				});
				views.set(keyOf(m), v);
				if (!v.state && !v.src) near.observe(v.node);
			}
			v.m = m;
			v.node.dataset.fk = 'photo-' + keyOf(m);
			const { width = 4, height = 3 } = m.photo;
			v.node.style.aspectRatio = Math.max(140, width) + ' / ' + Math.max(80, height);
			v.node.classList.toggle('small', width < 140 && height < TALLEST);
			paint(v);
			return v.node;
		},
		// The same picture, now the site's: src, where it is from now on.
		sent(pending, m, src) {
			const v = views.get(keyOf(pending));
			views.delete(keyOf(pending));
			if (!v || !m.photo || m.photo.broken) return;
			if (src) v.full = src;
			views.set(keyOf(m), v);
		},
		// Whether Save and Copy can do anything with it.
		usable(m) {
			const v = views.get(keyOf(m));
			return !m.photo.broken && !(v && (v.state === 'broken' || v.state === 'gone'));
		},
		close() { near.disconnect(); }
	};
}

// The picture as a PNG, for the clipboard.
export async function pngOf(src) {
	const picture = await createImageBitmap(await (await fetch(src)).blob());
	const canvas = h('canvas', { width: picture.width, height: picture.height });
	canvas.getContext('2d').drawImage(picture, 0, 0);
	picture.close();
	const blob = await new Promise((resolve) => canvas.toBlob(resolve, 'image/png'));
	return new Uint8Array(await blob.arrayBuffer());
}

// caption: nodes. onSave, onCopy, onMenu: left out for one not sent yet. onMenu(close): more to do with it; close() first for what needs the conversation.
export function viewPhoto({ src, name, caption, onSave, onCopy, onMenu, onClose }) {
	const root = document.getElementById('modal-root');
	if (root.firstChild) return;
	const close = () => {
		document.removeEventListener('keydown', onKey, true);
		if (!viewer.isConnected) return;
		viewer.remove();
		document.getElementById('app').inert = false;
		onClose();
	};
	const onKey = (e) => {
		if (!viewer.isConnected) { close(); return; }
		if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); close(); }
	};
	const done = iconButton('close', 'Close', close, { class: 'dm-viewer-close' });
	const stage = h('div', { class: 'dm-viewer-stage' }, h('img', { src, alt: name, draggable: 'false' }));
	const viewer = h('div', { class: 'dm-viewer', role: 'dialog', 'aria-modal': 'true', 'aria-label': 'Photo' },
		h('div', { class: 'dm-viewer-drag' }),
		h('div', { class: 'dm-viewer-bar' },
			onSave ? button('Save…', onSave, { icon: 'download' }) : null,
			onCopy ? button('Copy', onCopy, { icon: 'copy' }) : null,
			onMenu ? iconButton('more', 'More', () => onMenu(close)) : null,
			done),
		stage,
		caption ? h('p', { class: 'dm-viewer-caption selectable' }, caption) : null);
	stage.addEventListener('click', (e) => { if (e.target === stage) close(); });
	viewer.addEventListener('contextmenu', (e) => { e.preventDefault(); if (onMenu) onMenu(close); });
	document.addEventListener('keydown', onKey, true);
	replace(root, viewer);
	done.focus();
}
