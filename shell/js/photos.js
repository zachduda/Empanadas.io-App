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

// Whether a photo may be nudity, as this computer alone works out (Content/Safety): true, false, or null when it can't. The answer goes nowhere.
const CHECK_WAIT = 10000;
// Its model is a good deal of memory, given back once no photo has needed it for a while.
const CHECK_REST = 2 * 60 * 1000;
let checker = null, asked = 0, resting = 0;
const checks = new Map();
async function sensitive(src) {
	if (checker === false) return null;
	try {
		const picture = await (await fetch(src)).blob();
		const bytes = await picture.arrayBuffer();
		if (!checker) {
			checker = new Worker('/safety/check_worker.js');
			const answer = (id, found) => { const done = checks.get(id); checks.delete(id); if (done) done(found); if (!checks.size) rest(); };
			const rest = () => { clearTimeout(resting); resting = setTimeout(() => { if (checker && !checks.size) { checker.terminate(); checker = null; } }, CHECK_REST); };
			checker.onmessage = (e) => answer(e.data.id, e.data.failed ? null : e.data.found);
			checker.onerror = () => { checker = false; for (const id of [...checks.keys()]) answer(id, null); };
		}
		return await new Promise((done) => {
			const id = ++asked;
			checks.set(id, done);
			checker.postMessage({ id, bytes, type: picture.type }, [bytes]);
		});
	} catch (err) {
		return null;
	}
}

// Room for a caption's words, whatever the photo's shape.
export function photoWidth({ width = WIDEST, height = 240, caption = '' }) {
	return Math.max(caption ? 220 : 140, Math.round(width * Math.min(1, WIDEST / width, TALLEST / height)));
}

export function photoName(m, them, veiled) {
	return (m.from_me ? 'Photo you sent' : 'Photo from ' + (them || 'them')) + (veiled ? ', which might be sensitive' : '') + (m.photo.caption ? ': ' + m.photo.caption : '');
}

// One conversation's. them(m): who sent it, by name. onOpen(m, src): a photo was clicked. onReport(m): Report was, on one that is blurred. One not sent yet goes by its message's nonce.
export function createPhotos({ scroller, them, onOpen, onReport }) {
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
		const name = photoName(v.m, them(v.m));
		const painted = v.state + '|' + v.src + '|' + name + '|' + !!v.veiled;
		if (v.painted === painted) return;
		v.painted = painted;
		const note = NOTES[v.state];
		v.box.classList.toggle('veiled', !!v.veiled);
		v.node.setAttribute('aria-label', v.veiled ? photoName(v.m, them(v.m), true) + '. Show it' : v.src ? name + '. Open' : note ? name + '. ' + note[1] : name);
		// Not disabled: it would take the right click with it.
		v.node.setAttribute('aria-disabled', String(!v.src && v.state !== 'failed'));
		if (v.src) {
			const img = h('img', { src: pictureAt(v.src), alt: '', draggable: 'false' });
			img.addEventListener('error', () => { v.src = ''; v.state = 'failed'; paint(v); });
			replace(v.node, img, v.veiled ? h('span', { class: 'dm-photo-veil' }, icon('eye-off'), h('strong', null, 'This might be sensitive'), h('span', null, 'Click to View')) : null);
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
			const { src } = result.data;
			if (!v.m.from_me) {
				const verdict = sensitive(src);
				v.veiled = await Promise.race([verdict, new Promise((done) => setTimeout(() => done(null), CHECK_WAIT))]) === true;
				// One slower than that is shown meanwhile.
				if (!v.veiled) verdict.then((found) => { if (found) { v.veiled = true; paint(v); } });
			}
			v.src = v.full = src;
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
					if (v.veiled) { v.veiled = false; paint(v); }
					else if (v.src) onOpen(v.m, v.full);
					else if (v.state === 'failed') load(v);
				});
				v.box = h('div', { class: 'dm-photo-box' }, v.node, button('Report', () => onReport(v.m), { icon: 'flag', kind: 'dm-photo-report' }));
				views.set(keyOf(m), v);
				if (!v.state && !v.src) near.observe(v.node);
			}
			v.m = m;
			v.node.dataset.fk = 'photo-' + keyOf(m);
			const { width = 4, height = 3 } = m.photo;
			v.node.style.aspectRatio = Math.max(140, width) + ' / ' + Math.max(80, height);
			v.node.classList.toggle('small', width < 140 && height < TALLEST);
			paint(v);
			return v.box;
		},
		// The same picture, now the site's: src, where it is from now on. Without it, it is fetched as any other.
		sent(pending, m, src) {
			const v = views.get(keyOf(pending));
			views.delete(keyOf(pending));
			if (!v || !src || !m.photo || m.photo.broken) return;
			v.full = src;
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

// caption: nodes. onSave, onCopy, onMenu: left out for one not sent yet. onMenu(close): more to do with it; close() first for what needs the conversation. Returns close(), or null under a dialog.
export function viewPhoto({ src, name, caption, onSave, onCopy, onMenu, onClose }) {
	const root = document.getElementById('modal-root');
	if (root.firstChild) return null;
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
	return close;
}
