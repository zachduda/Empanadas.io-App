import { button, iconButton, replace, clear } from './dom.js';
import { GAMES } from './format.js';

const $ = (id) => document.getElementById(id);
const bar = window.bar;
const root = $('app');
document.documentElement.classList.add('platform-' + bar.platform);
const shortcut = bar.platform === 'darwin' ? '⌘W' : 'Ctrl+W';

function draw(s) {
	const lead = $('titlebar-lead');
	const trail = $('titlebar-trail');
	clear(lead);
	clear(trail);
	if (!s || !s.game) return;
	const g = s.game;
	lead.appendChild(button('Home', () => bar.close(), { kind: 'quiet small', icon: 'back', title: 'Close the game and go back (' + shortcut + ')' }));
	replace($('titlebar-title'), GAMES[g.name] ? GAMES[g.name].full : g.title);
	trail.appendChild(iconButton('exitFullscreen', 'Exit Full Screen', () => bar.toggleFullscreen()));
}

function apply(s) {
	draw(s);
	// Two frames so a view that was hidden paints the bar above the window before it slides in.
	requestAnimationFrame(() => requestAnimationFrame(() => root.classList.toggle('bar-revealed', !!(s && s.revealed))));
}

bar.on(apply);
bar.state().then(apply);
