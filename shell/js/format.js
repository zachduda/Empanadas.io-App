
const integer = new Intl.NumberFormat(undefined, { maximumFractionDigits: 0 });
const compact = new Intl.NumberFormat(undefined, { notation: 'compact', maximumFractionDigits: 1 });

export function num(value) {
	const n = Number(value);
	return Number.isFinite(n) ? integer.format(n) : '0';
}

export function short(value) {
	const n = Number(value);
	if (!Number.isFinite(n)) return '0';
	return Math.abs(n) < 100000 ? integer.format(n) : compact.format(n);
}

const newYorkMonth = new Intl.DateTimeFormat('en-US', { timeZone: 'America/New_York', month: 'numeric' });

export function pumpkinSeason(now = new Date()) {
	const month = Number(newYorkMonth.format(now));
	return month === 9 || month === 10;
}

export function plural(n, one, many) {
	return num(n) + ' ' + (Number(n) === 1 ? one : (many || one + 's'));
}

export function bytes(value) {
	const n = Number(value) || 0;
	if (n < 1024) return n + ' bytes';
	const units = ['KB', 'MB', 'GB'];
	let v = n / 1024;
	let i = 0;
	while (v >= 1024 && i < units.length - 1) {
		v /= 1024;
		i++;
	}
	return v.toFixed(v < 10 ? 1 : 0) + ' ' + units[i];
}

// "1 day ago", not "yesterday" or "last year": those are the calendar's, and this counts hours.
const relative = new Intl.RelativeTimeFormat(undefined, { numeric: 'always' });
const DAY = 86400;
const UNITS = [['minute', 60, 60], ['hour', 3600, 24], ['day', DAY, 30], ['month', DAY * 30, 12], ['year', DAY * 365, Infinity]];

export function ago(timestamp, now = Date.now()) {
	const t = Number(timestamp);
	if (!t) return 'never';
	const seconds = (t - now) / 1000;
	if (Math.abs(seconds) < 45) return 'just now';
	const [unit, size] = UNITS.find(([, each, most]) => Math.abs(Math.round(seconds / each)) < most);
	return relative.format(Math.round(seconds / size), unit);
}

// Local calendar day, not UTC midnight.
export function parseDay(day) {
	const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(String(day || ''));
	return m ? new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3])) : null;
}

export function dayLabel(day, opts = { month: 'short', day: 'numeric' }) {
	const d = day instanceof Date ? day : parseDay(day);
	return d ? d.toLocaleDateString(undefined, opts) : '';
}

export const GAMES = {
	spin: { name: 'Spin', full: 'The Spin Game', blurb: 'Spin the empanada, buy upgrades, prestige and ascend.' },
	flappy: { name: 'Flappy', full: 'Flappy Empanada', blurb: 'Flap through the gaps for as long as you can.' },
	tower: { name: 'Tower', full: 'Empanada Tower', blurb: 'Stack empanadas as high as they will go.' },
	goop: { name: "Goop's Galaxy", full: "Goop's Galaxy", blurb: 'Fly a tiny round spaceship and blast the rat fleet.' }
};

export const GAME_ORDER = ['spin', 'flappy', 'tower', 'goop'];

// In early access: the site's dashboard has it only for players let in.
export const goopOpen = (dashboard) => !!(dashboard && dashboard.goop);
export const openGames = (dashboard) => GAME_ORDER.filter((name) => name !== 'goop' || goopOpen(dashboard));
