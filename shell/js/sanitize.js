
import { h, picture } from './dom.js';

const KEEP = new Set(['P', 'BR', 'B', 'STRONG', 'I', 'EM', 'U', 'S', 'DEL', 'SMALL', 'SUB', 'SUP', 'UL', 'OL', 'LI',
	'BLOCKQUOTE', 'PRE', 'CODE', 'HR', 'SPAN', 'DIV', 'MARK']);
const HEADINGS = { H1: 'h3', H2: 'h3', H3: 'h4', H4: 'h4', H5: 'h4', H6: 'h4' };
const DROP = new Set(['SCRIPT', 'STYLE', 'TEMPLATE', 'NOSCRIPT', 'OBJECT', 'EMBED', 'FORM', 'INPUT', 'BUTTON', 'TEXTAREA', 'SELECT', 'SVG', 'MATH', 'LINK', 'META']);

function safeUrl(value, protocols = ['https:']) {
	try {
		const url = new URL(String(value || ''), 'https://empanadas.io/');
		return protocols.includes(url.protocol) ? url.href : null;
	} catch (err) {
		return null;
	}
}

function isSiteUrl(url) {
	try {
		const host = new URL(url).hostname;
		return host === 'empanadas.io' || host.endsWith('.empanadas.io');
	} catch (err) {
		return false;
	}
}

function convert(node) {
	if (node.nodeType === Node.TEXT_NODE) return document.createTextNode(node.nodeValue);
	if (node.nodeType !== Node.ELEMENT_NODE) return null;
	// An SVG's is in lower case.
	const tag = node.tagName.toUpperCase();
	if (DROP.has(tag)) return null;
	const kids = () => Array.from(node.childNodes).map(convert).filter(Boolean);

	if (tag === 'A') {
		// The browser opens http links too, as on the website.
		const href = safeUrl(node.getAttribute('href'), ['https:', 'http:']);
		if (!href) return h('span', null, kids());
		return h('a', { href, target: '_blank', rel: 'noopener noreferrer' }, kids());
	}
	if (tag === 'IMG') {
		const src = safeUrl(node.getAttribute('src'));
		const alt = node.getAttribute('alt') || '';
		if (src && isSiteUrl(src)) return h('img', { src: picture(src), alt, loading: 'lazy' });
		return src ? h('a', { href: src, target: '_blank', rel: 'noopener noreferrer' }, alt || 'View picture') : null;
	}
	if (tag === 'IFRAME' || tag === 'VIDEO') {
		const src = safeUrl(node.getAttribute('src'));
		return src ? h('p', null, h('a', { href: src, target: '_blank', rel: 'noopener noreferrer' }, '▶ Watch the video')) : null;
	}
	if (HEADINGS[tag]) return h(HEADINGS[tag], null, kids());
	if (KEEP.has(tag)) return h(tag.toLowerCase(), null, kids());
	const frag = document.createDocumentFragment();
	for (const kid of kids()) frag.appendChild(kid);
	return frag;
}

export function sanitize(html) {
	const doc = new DOMParser().parseFromString('<body>' + String(html || '') + '</body>', 'text/html');
	const out = h('div', { class: 'post-body selectable' });
	for (const node of Array.from(doc.body.childNodes)) {
		const converted = convert(node);
		if (converted) out.appendChild(converted);
	}
	return out;
}
