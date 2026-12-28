// Everything the site sends is put on the page as text (textContent), never markup; announcements are the exception, through sanitize.js.

export function h(tag, attrs, ...children) {
	const el = document.createElement(tag);
	if (attrs) {
		for (const [key, value] of Object.entries(attrs)) {
			if (value === undefined || value === null || value === false) continue;
			if (key === 'class') el.className = value;
			else if (key === 'style' && typeof value === 'object') Object.assign(el.style, value);
			else if (key.startsWith('on') && typeof value === 'function') el.addEventListener(key.slice(2).toLowerCase(), value);
			else if (key === 'dataset') Object.assign(el.dataset, value);
			else if (value === true) el.setAttribute(key, '');
			else el.setAttribute(key, String(value));
		}
	}
	append(el, children);
	return el;
}

function nodesOf(children, out = []) {
	for (const child of children) {
		if (child === undefined || child === null || child === false) continue;
		if (Array.isArray(child)) nodesOf(child, out);
		else out.push(child instanceof Node ? child : document.createTextNode(String(child)));
	}
	return out;
}

function append(el, children) {
	for (const node of nodesOf(children)) el.appendChild(node);
}

export function clear(el) {
	while (el.firstChild) el.removeChild(el.firstChild);
	return el;
}

export function replace(el, ...children) {
	clear(el);
	append(el, children);
	return el;
}

const nameOf = (el) => el.dataset.key || el.getAttribute('aria-label') || el.title || el.textContent;

// Runs draw(), then puts the focus back on the control it was on, if that was drawn again.
export function keepFocus(parent, draw) {
	const held = document.activeElement;
	const name = held && held !== parent && parent.contains(held) ? nameOf(held) : null;
	draw();
	if (name === null || document.activeElement === held) return;
	const again = held.isConnected ? held : [...parent.querySelectorAll(held.localName)].find((el) => nameOf(el) === name);
	if (again) again.focus({ preventScroll: true });
}

const alike = (a, b) => a.isEqualNode(b) || !!(a.dataset && a.dataset.same && b.dataset && a.dataset.same === b.dataset.same);

// As replace(), but what hasn't changed stays in place, so hover, clicks and animations on it carry on. For parts that show all they are: data-key tells apart two that look alike, and two with one data-same count as equal.
export function patch(parent, ...children) {
	const nodes = nodesOf(children);
	const kept = new Set(nodes);
	keepFocus(parent, () => {
		let at = parent.firstChild;
		const dropUntil = (stop) => {
			while (at !== stop) {
				const next = at.nextSibling;
				at.remove();
				at = next;
			}
		};
		for (const node of nodes) {
			const here = node.parentNode === parent;
			let old = at;
			while (old && old !== node && (here || kept.has(old) || !alike(old, node))) old = old.nextSibling;
			if (!old) {
				parent.insertBefore(node, at);
				continue;
			}
			dropUntil(old);
			at = old.nextSibling;
		}
		dropUntil(null);
	});
	return parent;
}

// Long ones stay long enough to read, and any while the pointer is on it; one said again replaces the first. list: the page's .toasts, a live region.
export function addToast(list, message, kind = 'info', timeout = Math.max(4500, String(message).length * 75)) {
	const t = h('div', { class: 'toast ' + kind, role: kind === 'error' ? 'alert' : null },
		icon(kind === 'error' ? 'alert' : kind === 'success' ? 'check' : 'info'), h('div', null, message));
	for (const before of [...list.children]) if (before.textContent === t.textContent) before.remove();
	let timer = 0;
	const leave = () => { timer = setTimeout(() => t.remove(), timeout); };
	t.addEventListener('click', () => t.remove());
	t.addEventListener('pointerenter', () => clearTimeout(timer));
	t.addEventListener('pointerleave', () => { clearTimeout(timer); leave(); });
	list.appendChild(t);
	leave();
}

const SVG_NS = 'http://www.w3.org/2000/svg';

const ICONS = {
	home: 'M3 10.5 12 3l9 7.5M5 9v11h5v-6h4v6h5V9',
	games: 'M6 9h4M8 7v4M15 10h.01M18 12h.01M7.5 5h9A4.5 4.5 0 0 1 21 9.5v3.2a3.3 3.3 0 0 1-5.8 2.1L14 13.5h-4l-1.2 1.3A3.3 3.3 0 0 1 3 12.7V9.5A4.5 4.5 0 0 1 7.5 5z',
	trophy: 'M8 21h8M12 17v4M7 4h10v5a5 5 0 0 1-10 0V4zM7 6H4v1a3 3 0 0 0 3 3M17 6h3v1a3 3 0 0 1-3 3',
	users: 'M16 20v-1.5a3.5 3.5 0 0 0-3.5-3.5h-5A3.5 3.5 0 0 0 4 18.5V20M10 11a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7zM20 20v-1.5a3.5 3.5 0 0 0-2.6-3.4M15.5 4.2a3.5 3.5 0 0 1 0 6.6',
	user: 'M19 20v-1.5a4 4 0 0 0-4-4H9a4 4 0 0 0-4 4V20M12 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8z',
	settings: 'M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6zM19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z',
	bell: 'M18 8a6 6 0 1 0-12 0c0 7-3 9-3 9h18s-3-2-3-9M13.7 21a2 2 0 0 1-3.4 0',
	bellOff: 'M13.7 21a2 2 0 0 1-3.4 0M18.6 13A17.9 17.9 0 0 1 18 8M6.3 6.3A6 6 0 0 0 6 8c0 7-3 9-3 9h14M18 8a6 6 0 0 0-9.3-5M2 2l20 20',
	refresh: 'M21 12a9 9 0 0 1-15.4 6.4L3 16M3 12a9 9 0 0 1 15.4-6.4L21 8M21 3v5h-5M3 21v-5h5',
	back: 'M15 18l-6-6 6-6',
	forward: 'M9 18l6-6-6-6',
	search: 'M11 19a8 8 0 1 0 0-16 8 8 0 0 0 0 16zM21 21l-4.3-4.3',
	play: 'M7 4.5v15a1 1 0 0 0 1.5.9l12-7.5a1 1 0 0 0 0-1.8l-12-7.5A1 1 0 0 0 7 4.5z',
	close: 'M18 6 6 18M6 6l12 12',
	check: 'M20 6 9 17l-5-5',
	plus: 'M12 5v14M5 12h14',
	userPlus: 'M15 20v-1.5a4 4 0 0 0-4-4H7a4 4 0 0 0-4 4V20M9 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM19 8v6M16 11h6',
	userMinus: 'M15 20v-1.5a4 4 0 0 0-4-4H7a4 4 0 0 0-4 4V20M9 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM16 11h6',
	external: 'M14 4h6v6M20 4l-9 9M18 14v5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V7a1 1 0 0 1 1-1h5',
	download: 'M12 4v12M7 11l5 5 5-5M5 20h14',
	offline: 'M2 2l20 20M8.5 16.4a5 5 0 0 1 7 0M5 12.9a10 10 0 0 1 4.2-2.5M19 12.9a10 10 0 0 0-2.3-1.6M1.5 9a15 15 0 0 1 4.4-2.9M22.5 9A15 15 0 0 0 12 4.9c-.9 0-1.8.1-2.6.2M12 20h.01',
	cloud: 'M17.5 19a4.5 4.5 0 1 0-1.4-8.8A6 6 0 1 0 6.5 19h11zM9 14l2 2 4-4',
	trash: 'M3 6h18M8 6V4h8v2M19 6l-1 14H6L5 6',
	logout: 'M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4M16 17l5-5-5-5M21 12H9',
	shield: 'M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z',
	mail: 'M4 5h16a1 1 0 0 1 1 1v12a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1zM3 7l9 6 9-6',
	sun: 'M12 17a5 5 0 1 0 0-10 5 5 0 0 0 0 10zM12 1v2M12 21v2M4.2 4.2l1.4 1.4M18.4 18.4l1.4 1.4M1 12h2M21 12h2M4.2 19.8l1.4-1.4M18.4 5.6l1.4-1.4',
	star: 'M12 2.5l2.9 6 6.6.9-4.8 4.6 1.2 6.5L12 17.4l-5.9 3.1 1.2-6.5-4.8-4.6 6.6-.9z',
	flame: 'M12 22c4 0 7-2.8 7-7 0-3.7-2.5-6.2-4-8-.5 2.4-1.7 3.6-3 4 .3-3.4-1.5-6.4-4-9 0 4.2-3 6.4-3 11 0 5.2 3 9 7 9z',
	chevron: 'M9 18l6-6-6-6',
	more: 'M5 12h.01M12 12h.01M19 12h.01',
	sliders: 'M4 21v-7M4 10V3M12 21v-9M12 8V3M20 21v-5M20 12V3M1 14h6M9 8h6M17 16h6',
	info: 'M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20zM12 16v-4M12 8h.01',
	alert: 'M10.3 3.9 1.8 18a2 2 0 0 0 1.7 3h17a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0zM12 9v4M12 17h.01',
	message: 'M21 12a8 8 0 0 1-11.8 7L3 21l2-6.2A8 8 0 1 1 21 12z',
	send: 'M22 2 11 13M22 2l-7 20-4-9-9-4 20-7z',
	fullscreen: 'M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5',
	exitFullscreen: 'M9 4v5H4M15 4v5h5M9 20v-5H4M15 20v-5h5',
	lock: 'M6 11h12v10H6zM8 11V7a4 4 0 0 1 8 0v4',
	key: 'M7.5 21a5.5 5.5 0 1 1 5.2-7.3L21 5.5M17 9.5l3 3M14.5 12l2 2M7.5 15.5h.01',
	hand: 'M18 11V6a2 2 0 0 0-4 0v5M14 10V4a2 2 0 0 0-4 0v6M10 10.5V6a2 2 0 0 0-4 0v8M18 8a2 2 0 1 1 4 0v6a8 8 0 0 1-8 8h-2c-2.8 0-4.5-.9-6-2.4l-3.6-3.6a2 2 0 0 1 2.8-2.8L7 15',
	unlock: 'M6 11h12v10H6zM8 11V7a4 4 0 0 1 7.75-1.4',
	reply: 'M9 14 4 9l5-5M4 9h10a6 6 0 0 1 6 6v5',
	image: 'M5 4h14a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2zM8.5 10.5a1.5 1.5 0 1 0 0-3 1.5 1.5 0 0 0 0 3zM21 15l-5-5L5 20',
	'eye-off': 'M3 3l18 18M10.6 6.1A9.8 9.8 0 0 1 12 6c6 0 9.5 6 9.5 6a16 16 0 0 1-2.9 3.5M6.5 7.6A16 16 0 0 0 2.5 12S6 18 12 18a9.4 9.4 0 0 0 4-.9M9.9 9.9a3 3 0 0 0 4.2 4.2',
	flag: 'M5 21V4M5 4h13l-2.5 4.5L18 13H5',
	copy: 'M10 8h9a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2h-9a2 2 0 0 1-2-2v-9a2 2 0 0 1 2-2zM16 8V5a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h3',
	smile: 'M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20zM8 14s1.5 2 4 2 4-2 4-2M9 9h.01M15 9h.01',
	pencil: 'M4 20h4L19 9l-4-4L4 16v4zM14 6l4 4',
	clock: 'M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20zM12 6v6l4 2',
	history: 'M3 12a9 9 0 1 0 3-6.7L3 8M3 3v5h5M12 7v5l3 2',
	spark: 'M12 3l1.8 5.2L19 10l-5.2 1.8L12 17l-1.8-5.2L5 10l5.2-1.8z',
	chart: 'M4 4v14a2 2 0 0 0 2 2h14M8 14.5l3.5-4.5 3 2.5L20 6.5M15.5 6.5H20V11',
	bolt: 'M13 2 4 14h7l-1 8 9-12h-7z',
	gift: 'M3 8h18v4H3zM5 12v9h14v-9M12 8v13M12 8C11 5 9.5 3.5 8 3.5a2.25 2.25 0 0 0 0 4.5M12 8c1-3 2.5-4.5 4-4.5a2.25 2.25 0 0 1 0 4.5',
	link: 'M10 13a5 5 0 0 0 7.5.5l3-3a5 5 0 0 0-7-7l-1.7 1.7M14 11a5 5 0 0 0-7.5-.5l-3 3a5 5 0 0 0 7 7l1.7-1.7'
};

// Solid symbols, as the iOS app's .fill ones.
const FILLED = {
	homeFill: 'M11.1 3.3a1.4 1.4 0 0 1 1.8 0l8 6.7a1 1 0 0 1-.7 1.8H19v7.2a2 2 0 0 1-2 2h-2.6v-5a1 1 0 0 0-1-1h-2.8a1 1 0 0 0-1 1v5H7a2 2 0 0 1-2-2v-7.2H3.8a1 1 0 0 1-.7-1.8z',
	gamesFill: 'M7.5 6h9a5 5 0 0 1 4.9 4.2l.9 5.2a3 3 0 0 1-5.3 2.4l-1.8-2.3H8.8L7 17.8a3 3 0 0 1-5.3-2.4l.9-5.2A5 5 0 0 1 7.5 6zM7.5 8.3v1.6H5.9v1.4h1.6v1.6h1.4v-1.6h1.6V9.9H8.9V8.3zM15 10.9a1 1 0 1 0 0 2 1 1 0 0 0 0-2zM17.3 8.4a1 1 0 1 0 0 2 1 1 0 0 0 0-2z',
	trophyFill: 'M7 3h10v1.5h3.2a.8.8 0 0 1 .8.8V7a4 4 0 0 1-4.2 4A5.2 5.2 0 0 1 13 13.9V17h2.5a1 1 0 0 1 1 1v2.5a.5.5 0 0 1-.5.5H8a.5.5 0 0 1-.5-.5V18a1 1 0 0 1 1-1H11v-3.1A5.2 5.2 0 0 1 7.2 11 4 4 0 0 1 3 7V5.3a.8.8 0 0 1 .8-.8H7zM7 6.2H4.8V7A2.2 2.2 0 0 0 7 9.2zM17 6.2v3A2.2 2.2 0 0 0 19.2 7v-.8z',
	usersFill: 'M15.6 11.7a3.7 3.7 0 1 0 0-7.4 3.7 3.7 0 0 0 0 7.4zM8.6 19.2c0-3.6 3.1-6.2 7-6.2s7 2.6 7 6.2c0 .5-.4.8-.9.8H9.5c-.5 0-.9-.3-.9-.8zM7.2 12a3 3 0 1 0 0-6 3 3 0 0 0 0 6zM1.4 18.6c0-3 2.5-5.3 5.8-5.3.9 0 1.7.2 2.4.5-1.7 1.3-2.7 3.2-2.7 5.4H2.1c-.4 0-.7-.2-.7-.6z',
	userFill: 'M12 11.7a4.2 4.2 0 1 0 0-8.4 4.2 4.2 0 0 0 0 8.4zM3.8 19.6c0-3.9 3.7-6.6 8.2-6.6s8.2 2.7 8.2 6.6c0 .8-.5 1.4-1.3 1.4H5.1c-.8 0-1.3-.6-1.3-1.4z',
	messageFill: 'M5 3.5h7.5A3 3 0 0 1 15.4 6H12a4.5 4.5 0 0 0-4.5 4.5v3.4l-2.6 2.3a.6.6 0 0 1-1-.5v-2A3 3 0 0 1 2 10.9V6.5a3 3 0 0 1 3-3zM12 7.5h7a3 3 0 0 1 3 3V15a3 3 0 0 1-2.4 2.9v2.2a.6.6 0 0 1-1 .5L15.7 18H12a3 3 0 0 1-3-3v-4.5a3 3 0 0 1 3-3z',
	giftFill: 'M4 8h7.2v4.2H4a1 1 0 0 1-1-1V9a1 1 0 0 1 1-1zM12.8 8H20a1 1 0 0 1 1 1v2.2a1 1 0 0 1-1 1h-7.2zM4.3 13.7h6.9V21H6.3a2 2 0 0 1-2-2zM12.8 13.7h6.9V19a2 2 0 0 1-2 2h-4.9zM11.6 7.2H8a2.2 2.2 0 1 1 0-4.4c1.7 0 2.9 1.6 3.6 4.4zM9.6 5.8C9.1 4.7 8.6 4.2 8 4.2a.8.8 0 0 0 0 1.6zM12.4 7.2H16a2.2 2.2 0 1 0 0-4.4c-1.7 0-2.9 1.6-3.6 4.4zM14.4 5.8c.5-1.1 1-1.6 1.6-1.6a.8.8 0 0 1 0 1.6z',
	starFill: 'M12 2.5l2.9 6 6.6.9-4.8 4.6 1.2 6.5L12 17.4l-5.9 3.1 1.2-6.5-4.8-4.6 6.6-.9z',
	crownFill: 'M3 7.5l4.5 3.6L12 4.5l4.5 6.6L21 7.5 19.3 17H4.7zM4.9 18.5h14.2V20a1 1 0 0 1-1 1H5.9a1 1 0 0 1-1-1z',
	sparkFill: 'M10 4l2 5.5 5.5 2-5.5 2L10 19l-2-5.5-5.5-2 5.5-2zM18 3l.9 2.3 2.3.9-2.3.9L18 9.4l-.9-2.3-2.3-.9 2.3-.9zM18 15l.8 2 2 .8-2 .8-.8 2-.8-2-2-.8 2-.8z',
	lockFill: 'M7 10V7.5a5 5 0 0 1 10 0V10h.5a1.5 1.5 0 0 1 1.5 1.5v8a1.5 1.5 0 0 1-1.5 1.5h-11A1.5 1.5 0 0 1 5 19.5v-8A1.5 1.5 0 0 1 6.5 10zM9 10h6V7.5a3 3 0 0 0-6 0z',
	keyFill: 'M12 2a5.5 5.5 0 0 1 2.2 10.54V14l-1.7 1.5 1.7 1.5-1.7 1.7 1 1L12 22l-2.2-2v-7.46A5.5 5.5 0 0 1 12 2zM12 4.8a1.5 1.5 0 1 0 0 3 1.5 1.5 0 0 0 0-3z',
	playFill: 'M7 4.5v15a1 1 0 0 0 1.5.9l12-7.5a1 1 0 0 0 0-1.8l-12-7.5A1 1 0 0 0 7 4.5z',
	heartFill: 'M12 20.5S3 15 3 8.9A4.9 4.9 0 0 1 12 6.2a4.9 4.9 0 0 1 9 2.7C21 15 12 20.5 12 20.5z'
};

export function icon(name, extraClass) {
	// The games' pepper, in its own colours.
	if (name === 'pepper') return h('img', { class: 'icon pepper-img' + (extraClass ? ' ' + extraClass : ''), src: 'pepper.png', alt: '', draggable: 'false', 'data-icon': name, 'aria-hidden': 'true' });
	const svg = document.createElementNS(SVG_NS, 'svg');
	svg.setAttribute('viewBox', '0 0 24 24');
	svg.setAttribute('class', 'icon' + (FILLED[name] ? ' fill' : '') + (extraClass ? ' ' + extraClass : ''));
	svg.setAttribute('data-icon', name);
	svg.setAttribute('aria-hidden', 'true');
	const p = document.createElementNS(SVG_NS, 'path');
	p.setAttribute('d', FILLED[name] || ICONS[name] || ICONS.info);
	svg.appendChild(p);
	return svg;
}

export function svg(tag, attrs, ...children) {
	const el = document.createElementNS(SVG_NS, tag);
	for (const [key, value] of Object.entries(attrs || {})) {
		if (value !== undefined && value !== null) el.setAttribute(key, String(value));
	}
	for (const child of children.flat()) {
		if (child instanceof Node) el.appendChild(child);
		else if (child !== undefined && child !== null) el.appendChild(document.createTextNode(String(child)));
	}
	return el;
}

export function picture(url) {
	if (!url || typeof url !== 'string') return 'images/logo.png';
	return '__img?u=' + encodeURIComponent(url);
}

export function avatar(url, size, presence) {
	const img = h('img', { class: 'avatar' + (size ? ' ' + size : ''), src: picture(url), alt: '', loading: 'lazy', draggable: 'false' });
	img.addEventListener('error', () => { img.src = 'images/logo.png'; }, { once: true });
	if (!presence) return img;
	return h('span', { class: 'avatar-wrap' }, img, h('span', { class: 'presence ' + presence, title: presence }));
}

export function button(label, onClick, opts = {}) {
	const b = h('button', {
		type: 'button',
		class: 'btn' + (opts.kind ? ' ' + opts.kind : ''),
		title: opts.title,
		disabled: opts.disabled,
		'aria-label': opts.ariaLabel
	}, opts.icon ? icon(opts.icon) : null, label);
	if (onClick) b.addEventListener('click', onClick);
	return b;
}

export function iconButton(name, label, onClick, opts = {}) {
	const b = h('button', { type: 'button', class: 'icon-btn' + (opts.class ? ' ' + opts.class : ''), title: opts.title || label, 'aria-label': label, disabled: opts.disabled }, icon(name));
	if (onClick) b.addEventListener('click', onClick);
	return b;
}

// Disabling a button takes the focus off it, so it is given back.
export async function busy(btn, fn) {
	const held = document.activeElement === btn;
	btn.disabled = true;
	try {
		return await fn();
	} finally {
		btn.disabled = false;
		if (held && btn.isConnected && document.activeElement === document.body) btn.focus({ preventScroll: true });
	}
}

// Resolves whether it was copied. By selection in apps up to 2.0.4, which refuse the clipboard.
export async function copyText(text) {
	try {
		await navigator.clipboard.writeText(text);
		return true;
	} catch (err) {
		const held = document.activeElement;
		const area = h('textarea', { 'aria-hidden': 'true', style: { position: 'fixed', top: '-1000px', opacity: '0' } });
		area.value = text;
		document.body.appendChild(area);
		area.select();
		const ok = document.execCommand('copy');
		area.remove();
		if (held) held.focus({ preventScroll: true });
		return ok;
	}
}
