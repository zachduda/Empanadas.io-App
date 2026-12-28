// Signed out: "Got an account?" on the launch screen's navy. Either answer opens the sign-in in the player's browser (lib/signin.js), and the site hands it back to the app.

import { h, replace, button, busy } from '../dom.js';
import { openStatusSheet } from '../statussheet.js';

const LEAD = {
	expired: "You've been signed out. Sign in again to carry on where you left off.",
	deleted: 'Your account was deleted. Thanks for playing!'
};

export function mount(container, { session, signin, onStart }) {
	const panel = h('div', { class: 'panel' });
	// Mounted again when a sign-in starts or stops.
	let held = container.contains(document.activeElement) && document.activeElement !== container;
	const told = h('div', { class: 'sr-only', role: 'status' });
	const root = h('div', { class: 'welcome' }, h('div', { class: 'glow' }), panel, told);
	replace(container, root);

	let error = null;
	let waiting = !!(session && session.signingIn);
	let finishing = false;
	let starting = false;
	let telling = 0;

	// The button that was pressed has gone: its place is taken by the first one now.
	const draw = () => {
		held = held || panel.contains(document.activeElement);
		drawPanel();
		clearTimeout(telling);
		telling = setTimeout(() => { told.textContent = finishing ? 'Signing you in…' : waiting && !error ? "Finish in your browser. You'll come straight back here." : ''; }, 100);
		const next = held && panel.querySelector('button');
		if (next) {
			next.focus({ preventScroll: true });
			held = false;
		}
	};

	const drawPanel = () => {
		const top = [
			h('img', { class: 'logo', src: 'images/logo.png', alt: '' }),
			h('h1', null, 'Empanadas.io')
		];
		if (finishing) {
			replace(panel, top, h('p', { class: 'lead' }, 'Signing you in…'),
				h('div', { class: 'waiting' }, h('div', { class: 'spinner' })));
			return;
		}
		if (waiting) {
			replace(panel, top,
				error ? h('div', { class: 'error', role: 'alert' }, error)
					: h('p', { class: 'lead' }, "Finish in your browser. You'll come straight back here."),
				h('div', { class: 'waiting' },
					error ? null : h('div', { class: 'spinner' }),
					h('div', { class: 'choices', style: { width: '100%' } },
						button('Open the Browser Again', () => start(session.mode || 'login'), { kind: 'ghost large' }),
						window.native.session.copyLink ? button('Copy Link', async (e) => {
							const btn = e.currentTarget;
							const copied = await window.native.session.copyLink().catch(() => false);
							btn.textContent = copied ? 'Copied' : 'That link has expired';
							setTimeout(() => { btn.textContent = 'Copy Link'; }, 2000);
						}, { kind: 'quiet', title: 'To open in another browser on this computer' }) : null,
						button('Cancel', (e) => busy(e.currentTarget, async () => {
							await window.native.session.cancel().catch(() => {});
							waiting = false;
							error = null;
							if (onStart) onStart();
							draw();
						}), { kind: 'quiet' }))));
			return;
		}
		replace(panel, top,
			h('p', { class: 'lead' }, LEAD[session && session.why] || 'Spin, flap and stack. Your progress follows you everywhere.'),
			error ? h('div', { class: 'error', role: 'alert' }, error) : null,
			h('div', { class: 'question' }, 'Got an account?'),
			h('div', { class: 'choices' },
				button('Yup! Sign In', () => start('login'), { kind: 'primary large' }),
				button('Nope. Create One', () => start('create'), { kind: 'ghost large' })),
			h('p', { class: 'note' }, "You'll sign in on empanadas.io in your browser. ",
				h('a', { href: '#', onclick: (e) => { e.preventDefault(); openStatusSheet('privacy'); } }, 'Privacy Policy')));
	};

	async function start(mode) {
		if (starting) return;
		starting = true;
		error = null;
		if (onStart) onStart();
		try {
			session = Object.assign({}, session, await window.native.session.signIn(mode));
			waiting = true;
		} catch (err) {
			waiting = false;
			error = "Your browser couldn't be opened. Try again.";
		}
		starting = false;
		draw();
	}

	if (signin && signin.state === 'finishing') finishing = true;
	if (signin && signin.state === 'failed') error = signin.error && signin.error.message;
	draw();

	return {
		onSignIn(update) {
			if (!update) return;
			if (update.state === 'finishing') {
				finishing = true;
			} else if (update.state === 'failed') {
				finishing = false;
				waiting = false;
				error = (update.error && update.error.message) || "That didn't work. Try again.";
			}
			draw();
		}
	};
}
