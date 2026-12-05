// The daily reward on Home, as the site's card and the iOS app's show it:
// the streak, this week of it with a flame for every day claimed (each a
// little bigger and livelier toward day 7), and Claim for today's peppers
// (10 a day, 50 from day 7 of a streak on). Its status comes with
// /v2/app/dashboard.php ("daily", dailyStatus() in the site's v2/_daily.php);
// the claim goes through the main process (claimDaily, /v2/app/daily.php).

import { h, replace, button, icon } from './dom.js';
import { num } from './format.js';

const calm = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;

// 0 to 1: how far a day is toward the week's big reward.
const heatOf = (day, d) => Math.min(Math.max(day, 1), d.streak_days) / d.streak_days;

function flame(lit, heat) {
	const node = h('span', { class: 'daily-flame' + (lit ? '' : ' is-out'), 'aria-hidden': 'true' });
	node.style.setProperty('--heat', heat.toFixed(3));
	return node;
}

// "5h 12m", "12m", "less than a minute".
function until(seconds) {
	const s = Math.max(0, Math.floor(seconds));
	const hours = Math.floor(s / 3600);
	const minutes = Math.floor((s % 3600) / 60);
	if (hours > 0) return hours + 'h ' + minutes + 'm';
	if (minutes > 0) return minutes + 'm';
	return 'less than a minute';
}

function subtitle(d, state) {
	if (state === 'lapsed') return 'Your streak went out. Light it back up today!';
	if (state === 'due') return "A new day! Claim today's " + num(d.tomorrow) + ' peppers to keep your streak going.';
	if (d.claimed) return "Today's " + num(d.reward) + ' peppers are yours. Tomorrow pays ' + num(d.tomorrow) + '.';
	if (d.streak > 0) return "Claim today's " + num(d.reward) + ' peppers to keep your ' + num(d.streak) + '-day streak alive.';
	if (d.total > 0) return 'Your streak went out. Light it back up today!';
	return "Today's reward is " + num(d.reward) + ' peppers. Come back every day to build your streak.';
}

function hint(d, asOf) {
	const left = d.streak_days - d.day;
	let out = d.day >= d.streak_days ? "You're on fire! Keep the streak going for " + num(d.streak_reward) + ' peppers every day.'
		: left === 1 ? 'Tomorrow is day ' + d.streak_days + ': ' + num(d.streak_reward) + ' peppers, and every day after it!'
		: 'Reach day ' + d.streak_days + ' for ' + num(d.streak_reward) + ' peppers every day. ' + left + ' days to go.';
	// Where everyone can read it, not only in a tooltip.
	if (d.best > d.streak) out += ' Your best streak: ' + num(d.best) + ' days.';
	return out + resetText(d, asOf);
}

// " A new day starts at 9:00 PM your time.", when that isn't midnight here (it is midnight in New York).
function resetText(d, asOf) {
	if (typeof d.resets_in !== 'number') return '';
	const at = new Date(Math.round((asOf + d.resets_in * 1000) / 60000) * 60000);
	if (at.getHours() === 0 && at.getMinutes() === 0) return '';
	return ' A new day starts at ' + at.toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' }) + ' your time.';
}

// The card. Returns { el, update(daily, asOf, lit), destroy() }: Home keeps
// one and updates it, so the countdown and a claim under way carry over a
// refresh. claim() resolves to the claim's result ({ ok, data, error });
// stale() asks Home for a new dashboard once the day the card shows is over.
export function dailyCard({ claim, toast, stale }) {
	const el = h('section', { class: 'card daily-card', 'aria-label': 'Daily reward' });
	let daily = null;
	let asOf = Date.now();
	let claiming = false;
	let ticker = null;
	let countdown = null;
	let drawn = '';

	const secs = (v) => (typeof v === 'number' ? v : null);
	const past = (s) => s !== null && Date.now() >= asOf + s * 1000;
	// Where the day the card shows has got to, from an answer that may be a day or more old (a
	// copy kept on disk): 'wait' (claimed, today), 'due' (claimed, and the next day has come),
	// 'lapsed' (a whole day has gone by unclaimed: the streak is out and a claim pays the base
	// reward, not `tomorrow`), or 'open' (today, not claimed yet).
	function state() {
		if (!daily) return '';
		if (daily.claimed) {
			const next = secs(daily.next_in);
			if (!past(next)) return 'wait';
			return past(next + 86400) ? 'lapsed' : 'due';
		}
		return past(secs(daily.resets_in)) && daily.streak > 0 ? 'lapsed' : 'open';
	}

	function footer(now) {
		countdown = null;
		if (now === 'wait') {
			const next = secs(daily.next_in);
			countdown = h('span', null, next === null ? 'Claimed today' : 'Next reward in ' + until((asOf + next * 1000 - Date.now()) / 1000));
			return h('div', { class: 'daily-wait', role: 'status', tabindex: '-1' }, icon('clock'), countdown);
		}
		const amount = now === 'due' ? daily.tomorrow : now === 'lapsed' ? daily.base_reward : daily.reward;
		const b = button(claiming ? 'Claiming...' : 'Claim ' + num(amount) + ' Peppers', onClaim,
			{ kind: 'primary pill large daily-claim' + (claiming ? '' : ' is-ready'), disabled: claiming || !navigator.onLine });
		if (!navigator.onLine) b.title = 'Needs a connection';
		return b;
	}

	function draw(lit) {
		if (!daily) return;
		const d = daily;
		const now = state();
		drawn = now + (navigator.onLine ? '' : ':offline');
		const refocus = el.contains(document.activeElement);
		const week = Array.isArray(d.week) ? d.week : [];
		el.classList.toggle('is-hot', d.streak >= d.streak_days);
		el.style.setProperty('--heat', (d.streak > 0 ? heatOf(d.streak, d) : 0).toFixed(3));
		replace(el,
			h('div', { class: 'daily-head' },
				h('span', { class: 'daily-badge', 'aria-hidden': 'true' }, icon('gift')),
				h('div', { class: 'daily-heading' },
					h('div', { class: 'daily-title' }, 'Daily Reward'),
					h('div', { class: 'daily-sub' }, subtitle(d, now))),
				h('span', { class: 'daily-streak' + (d.streak > 0 && now !== 'lapsed' ? '' : ' is-out') },
					icon('bolt'), d.streak > 0 && now !== 'lapsed' ? num(d.streak) + '-day streak' : 'No streak yet')),
			h('ol', { class: 'daily-week', 'aria-label': 'This week of your streak' }, week.map((day) => {
				const big = day.reward >= d.streak_reward;
				return h('li', {
					class: 'daily-day' + (day.done ? ' is-done' : '') + (day.today ? ' is-today' : '') + (big ? ' is-big' : '') +
						(lit && day.today ? ' is-lit-now' : ''),
					'aria-label': 'Day ' + day.day + ', ' + num(day.reward) + ' peppers' + (day.done ? ', claimed' : day.today ? ', today' : '')
				},
				h('span', { class: 'daily-day-label' }, 'Day ' + day.day),
				flame(day.done, heatOf(day.day, d)),
				h('span', { class: 'daily-day-reward' }, icon('pepper'), num(day.reward)));
			})),
			h('div', { class: 'daily-foot' }, h('div', { class: 'daily-hint' }, hint(d, asOf)), footer(now)));
		// What had the focus (Claim, now the countdown) keeps it.
		if (refocus) {
			const back = el.querySelector('.daily-claim, .daily-wait');
			if (back) back.focus({ preventScroll: true });
		}
		if (lit) embers();
	}

	// Every 30 seconds: the countdown's words, and the whole card only when where the day has got
	// to changes (it rebuilt every flame, so their flicker jumped, and took the focus off Claim).
	function tick() {
		if (!daily || claiming) return;
		const now = state();
		if (now + (navigator.onLine ? '' : ':offline') !== drawn) {
			draw(false);
			if ((now === 'due' || now === 'lapsed') && stale) stale();
			return;
		}
		if (countdown && now === 'wait') {
			const next = secs(daily.next_in);
			if (next !== null) countdown.textContent = 'Next reward in ' + until((asOf + next * 1000 - Date.now()) / 1000);
		}
	}

	function embers() {
		if (calm()) return;
		const width = el.clientWidth || 600;
		for (let i = 0; i < 18; i += 1) {
			const ember = h('span', { class: 'daily-ember', 'aria-hidden': 'true' });
			ember.style.left = Math.round(Math.random() * width) + 'px';
			ember.style.setProperty('--dx', Math.round((Math.random() - 0.5) * 80) + 'px');
			ember.style.animationDelay = Math.round(Math.random() * 500) + 'ms';
			el.appendChild(ember);
			setTimeout(() => ember.remove(), 2400);
		}
	}

	// Claimed from the keyboard, the focus goes to what took Claim's place (the countdown).
	function focusBack() {
		const back = el.querySelector('.daily-claim:not([disabled]), .daily-wait');
		if (back) back.focus({ preventScroll: true });
	}

	async function onClaim() {
		if (claiming || !daily) return;
		const keep = el.contains(document.activeElement);
		claiming = true;
		draw(false);
		const result = await claim();
		claiming = false;
		if (keep) setTimeout(focusBack, 0);
		if (result && result.ok && result.data && result.data.daily) {
			daily = result.data.daily;
			asOf = Date.now();
			draw(result.data.granted > 0);
			if (result.data.granted > 0) {
				toast('+' + num(result.data.granted) + ' peppers! ' +
					(daily.streak > 1 ? "That's a " + num(daily.streak) + '-day streak. Keep it burning!' : 'See you tomorrow!'), 'success');
			} else {
				toast("Today's reward is already yours. Come back tomorrow!", 'info');
			}
			return;
		}
		draw(false);
		const error = (result && result.error) || {};
		// A copy of the app from before the daily reward, showing the site's newer screens.
		if (error.code === 'invalid') toast('Update Empanadas.io to claim from here, or claim it on the website.', 'info');
		else toast(error.message || "Couldn't claim it. Try again in a moment.", 'error');
	}

	ticker = setInterval(tick, 30000);
	// Claim needs a connection: it says so as soon as the connection goes or comes back.
	window.addEventListener('online', tick);
	window.addEventListener('offline', tick);

	return {
		el,
		update(next, savedAt) {
			if (!next || typeof next !== 'object') return;
			daily = next;
			asOf = Number(savedAt) || Date.now();
			if (!claiming) draw(false);
		},
		destroy() {
			clearInterval(ticker);
			window.removeEventListener('online', tick);
			window.removeEventListener('offline', tick);
		}
	};
}
