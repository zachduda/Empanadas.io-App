// Pairing QR codes, drawn and read on this computer, never by the site: the
// code is what keeps the site from putting a key of its own in.
import qrcode from './vendor/qrcode.js';
import { h } from './dom.js';

const ALPHABET = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
export const PAIR_LINK = 'https://empanadas.io/v2/messages#pair=';

// The code in a scanned QR code (the site's #pair= link or the code by itself), or null.
export function pairCodeFrom(text) {
	const found = /[#?&]pair=([0-9A-Za-z-]+)/.exec(String(text || ''));
	const code = String(found ? found[1] : text || '').toUpperCase().replace(/[\s-]/g, '').replace(/O/g, '0').replace(/[IL]/g, '1');
	return code.length === 10 && [...code].every((ch) => ALPHABET.includes(ch)) ? code : null;
}

export function qrCanvas(text, size) {
	const qr = qrcode(0, 'M');
	qr.addData(text);
	qr.make();
	const quiet = 4, modules = qr.getModuleCount(), total = modules + quiet * 2;
	const scale = Math.max(1, Math.floor(size * (window.devicePixelRatio || 1) / total));
	const canvas = h('canvas', { class: 'qr-code', role: 'img', 'aria-label': 'QR code for the code below', style: { width: size + 'px', height: size + 'px' } });
	canvas.width = canvas.height = total * scale;
	const ctx = canvas.getContext('2d');
	ctx.fillStyle = '#fff';
	ctx.fillRect(0, 0, canvas.width, canvas.height);
	ctx.fillStyle = '#000';
	for (let r = 0; r < modules; r++) {
		for (let c = 0; c < modules; c++) if (qr.isDark(r, c)) ctx.fillRect((c + quiet) * scale, (r + quiet) * scale, scale, scale);
	}
	return canvas;
}

// A camera this app may use: apps from before scanning refuse it.
export async function canScan() {
	if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) return false;
	try {
		if (!(await navigator.mediaDevices.enumerateDevices()).some((d) => d.kind === 'videoinput')) return false;
		return (await navigator.permissions.query({ name: 'camera' })).state !== 'denied';
	} catch (err) {
		return true;
	}
}

// Reads `video` until a QR code `accept`s, then calls `found` with its text.
export async function startScan(video, accept, found) {
	let stopped = false;
	let read;
	try {
		if ('BarcodeDetector' in window && (await BarcodeDetector.getSupportedFormats()).includes('qr_code')) {
			const detector = new BarcodeDetector({ formats: ['qr_code'] });
			read = async () => { const codes = await detector.detect(video); return codes.length ? codes[0].rawValue : null; };
		}
	} catch (err) { /* jsQR instead */ }
	if (!read) {
		const jsQR = (await import('./vendor/jsqr.js')).default;
		const frame = document.createElement('canvas');
		const ctx = frame.getContext('2d', { willReadFrequently: true });
		read = async () => {
			const shrink = Math.min(1, 640 / Math.max(video.videoWidth, video.videoHeight));
			frame.width = Math.round(video.videoWidth * shrink);
			frame.height = Math.round(video.videoHeight * shrink);
			ctx.drawImage(video, 0, 0, frame.width, frame.height);
			const result = jsQR(ctx.getImageData(0, 0, frame.width, frame.height).data, frame.width, frame.height, { inversionAttempts: 'attemptBoth' });
			return result ? result.data : null;
		};
	}
	const look = async () => {
		if (stopped) return;
		if (video.readyState >= 2 && video.videoWidth) {
			try {
				const text = await read();
				if (!stopped && text && accept(text)) { stopped = true; found(text); return; }
			} catch (err) { /* the next frame */ }
		}
		setTimeout(look, 200);
	};
	look();
	return { stop() { stopped = true; } };
}
