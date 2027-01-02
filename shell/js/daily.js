
import { h, patch, button, icon } from './dom.js';
import { num } from './format.js';

const calm = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;

const heatOf = (day, d) => Math.min(Math.max(day, 1), d.streak_days) / d.streak_days;

function flame(lit, heat) {
	const node = h('span', { class: 'daily-flame' + (lit ? '' : ' is-out'), 'aria-hidden': 'true' });
	node.style.setProperty('--heat', heat.toFixed(3));
	return node;
}

function until(seconds) {
	const s = Math.max(0, Math.floor(seconds));
	const hours = Math.floor(s / 3600);
	const minutes = Math.floor((s % 3600) / 60);
	if (hours > 0) return hours + 'h ' + minutes + 'm';
	if (minutes > 0) return minutes + 'm';
	return 'less than a minute';
}

function subtitle(d, state) {
	if (state === 'lapsed') return "You missed a day, so your streak slipped back. Claim today's peppers to build it up again.";
	if (state === 'due') return "A new day! Claim today's " + num(d.tomorrow) + ' peppers to keep your streak going.';
	if (d.claimed) return "Today's " + num(d.reward) + ' peppers are yours. Tomorrow pays ' + num(d.tomorrow) + '.';
	if (d.streak > 0 && d.missed > 0) {
		return 'You missed ' + (d.missed === 1 ? 'a day' : num(d.missed) + ' days') + ", so your streak slipped back. Claim today's " + num(d.reward) + ' peppers to build it up again.';
	}
	if (d.streak > 0) return "Claim today's " + num(d.reward) + ' peppers to keep your ' + num(d.streak) + '-day streak alive.';
	if (d.total > 0) return 'Your streak went out. Light it back up today!';
	return "Today's reward is " + num(d.reward) + ' peppers. Come back every day to build your streak.';
}

function hint(d, asOf) {
	const left = d.streak_days - d.day;
	let out = d.day >= d.streak_days ? "You're on fire! Keep the streak going for " + num(d.streak_reward) + ' peppers every day.'
		: left === 1 ? 'Tomorrow is day ' + d.streak_days + ': ' + num(d.streak_reward) + ' peppers, and every day after it!'
		: 'Reach day ' + d.streak_days + ' for ' + num(d.streak_reward) + ' peppers every day. ' + left + ' days to go.';
	if (d.best > d.streak) out += ' Your best streak: ' + num(d.best) + ' days.';
	return out + resetText(d, asOf);
}

// Shown when the reset isn't midnight here (it is midnight in New York).
function resetText(d, asOf) {
	if (typeof d.resets_in !== 'number') return '';
	const at = new Date(Math.round((asOf + d.resets_in * 1000) / 60000) * 60000);
	if (at.getHours() === 0 && at.getMinutes() === 0) return '';
	return ' A new day starts at ' + at.toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' }) + ' your time.';
}

// Returns { el, update(daily, asOf, lit), destroy() }. Home keeps one so the countdown and a claim under way survive refreshes. stale() asks Home for a new dashboard once the shown day is over.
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
	// An answer may be a day or more old (kept on disk): 'wait' (claimed today), 'due' (claimed, next day has come), 'lapsed' (a day passed unclaimed: the streak slipped, and only the site knows what a claim pays), 'open' (today, unclaimed).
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
		if (now === 'wait') {
			const next = secs(daily.next_in);
			return h('div', { class: 'daily-wait', role: 'status', tabindex: '-1' }, icon('clock'),
				h('span', null, next === null ? 'Claimed Today' : 'Next reward in ' + until((asOf + next * 1000 - Date.now()) / 1000)));
		}
		const amount = now === 'lapsed' ? "Today's" : num(now === 'due' ? daily.tomorrow : daily.reward);
		const b = button(claiming ? 'Claiming…' : 'Claim ' + amount + ' Peppers', onClaim,
			{ kind: 'primary pill large daily-claim' + (claiming ? '' : ' is-ready'), disabled: claiming || !navigator.onLine });
		if (!navigator.onLine) b.title = 'Needs a connection';
		return b;
	}

	function draw(lit) {
		if (!daily) return;
		const d = daily;
		const now = state();
		drawn = now + (navigator.onLine ? '' : ':offline');
		const held = el.contains(document.activeElement);
		const burning = d.streak > 0 && now !== 'lapsed';
		const week = Array.isArray(d.week) ? d.week : [];
		el.classList.toggle('is-hot', d.streak >= d.streak_days);
		el.style.setProperty('--heat', (d.streak > 0 ? heatOf(d.streak, d) : 0).toFixed(3));
		patch(el,
			h('div', { class: 'daily-head' },
				h('span', { class: 'daily-badge', 'aria-hidden': 'true' }, icon('giftFill')),
				h('div', { class: 'daily-heading' },
					h('div', { class: 'daily-title' }, 'Daily Reward'),
					h('div', { class: 'daily-sub' }, subtitle(d, now))),
				h('span', { class: 'daily-streak' + (burning ? '' : ' is-out') },
					flame(burning, burning ? heatOf(d.streak, d) : 0), burning ? num(d.streak) + '-Day Streak' : 'No Streak Yet')),
			h('ol', { class: 'daily-week', 'aria-label': 'This week of your streak' }, week.map((day) => {
				const big = day.reward >= d.streak_reward;
				return h('li', {
					class: 'daily-day' + (day.done ? ' is-done' : '') + (day.today ? ' is-today' : '') + (big ? ' is-big' : '') +
						(lit && day.today ? ' is-lit-now' : ''),
					'aria-label': 'Day ' + day.day + ', ' + num(day.reward) + ' peppers' + (day.done ? ', claimed' : day.today ? ', today' : '')
				},
				h('span', { class: 'daily-day-label' }, day.today ? 'Today' : 'Day ' + day.day),
				day.done ? h('span', { class: 'daily-day-check' }, icon('check')) : null,
				flame(day.done, heatOf(day.day, d)),
				h('span', { class: 'daily-day-reward' }, num(day.reward)));
			})),
			h('div', { class: 'daily-foot' }, h('div', { class: 'daily-hint' }, hint(d, asOf)), footer(now)));
		// The one on the page, which patch() may have kept.
		countdown = el.querySelector('.daily-wait span');
		if (held && !el.contains(document.activeElement)) focusBack();
		if (lit) embers();
	}

	// Rebuilds the card only when where the day has got to changes: rebuilding every flame restarted their flicker and took focus off Claim.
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

	function focusBack() {
		const back = el.querySelector('.daily-claim:not([disabled]), .daily-wait');
		if (back) back.focus({ preventScroll: true });
	}

	async function onClaim() {
		if (claiming || !daily) return;
		const held = el.contains(document.activeElement);
		claiming = true;
		draw(false);
		const result = await claim();
		claiming = false;
		if (held) setTimeout(focusBack, 0);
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
		// An older app showing the site's newer screens.
		if (error.code === 'invalid') toast('Update Empanadas.io to claim from here, or claim it on the website.', 'info');
		else toast(error.message || "Couldn't claim it. Try again in a moment.", 'error');
	}

	ticker = setInterval(tick, 30000);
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
