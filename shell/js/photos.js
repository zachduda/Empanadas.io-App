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

// Room for a caption's words, whatever the photo's shape.
export function photoWidth({ width = WIDEST, height = 240, caption = '' }) {
	return Math.max(caption ? 220 : 140, Math.round(width * Math.min(1, WIDEST / width, TALLEST / height)));
}

export function photoName(m, them) {
	return (m.from_me ? 'Photo you sent' : 'Photo from ' + (them || 'them')) + (m.photo.caption ? ': ' + m.photo.caption : '');
}

// One conversation's. them(): the other player's name. onOpen(m, src): a photo was clicked.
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
			const img = h('img', { src: v.src, alt: '', draggable: 'false' });
			img.addEventListener('error', () => { v.src = ''; v.state = 'failed'; paint(v); });
			replace(v.node, img);
		} else {
			replace(v.node, h('span', { class: 'dm-photo-note' + (note ? '' : ' loading') }, icon(note ? note[0] : 'image'), note ? note[1] : null));
		}
	}

	async function load(v) {
		if (v.src || v.state === 'loading' || v.state === 'broken' || v.state === 'gone') return;
		v.state = 'loading';
		paint(v);
		const result = await act('openPhoto', { message: v.m.id });
		if (result.ok && result.data && result.data.src) {
			v.src = result.data.src;
			v.state = '';
		} else {
			const code = result.error && result.error.code;
			v.state = code === 'not_found' ? 'gone' : code === 'bad_photo' ? 'broken' : 'failed';
		}
		paint(v);
	}

	return {
		view(m) {
			let v = views.get(m.id);
			if (!v) {
				v = { node: h('button', { type: 'button', class: 'dm-photo', 'data-fk': 'photo-' + m.id }), state: m.photo.broken ? 'broken' : '', src: '', painted: null };
				v.node.addEventListener('click', () => {
					if (v.src) onOpen(v.m, v.src);
					else if (v.state === 'failed') load(v);
				});
				views.set(m.id, v);
				if (!v.state) near.observe(v.node);
			}
			v.m = m;
			const { width = 4, height = 3 } = m.photo;
			v.node.style.aspectRatio = Math.max(140, width) + ' / ' + Math.max(80, height);
			v.node.classList.toggle('small', width < 140 && height < TALLEST);
			paint(v);
			return v.node;
		},
		// Whether Save and Copy can do anything with it.
		usable(m) {
			const v = views.get(m.id);
			return !m.photo.broken && !(v && (v.state === 'broken' || v.state === 'gone'));
		},
		close() { near.disconnect(); }
	};
}

// caption: nodes. onMenu(close): more to do with it; close() first for what needs the conversation.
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
			button('Save…', onSave, { icon: 'download' }),
			button('Copy', onCopy, { icon: 'copy' }),
			iconButton('more', 'More', () => onMenu(close)),
			done),
		stage,
		caption ? h('p', { class: 'dm-viewer-caption selectable' }, caption) : null);
	stage.addEventListener('click', (e) => { if (e.target === stage) close(); });
	viewer.addEventListener('contextmenu', (e) => { e.preventDefault(); onMenu(close); });
	document.addEventListener('keydown', onKey, true);
	replace(root, viewer);
	done.focus();
}
