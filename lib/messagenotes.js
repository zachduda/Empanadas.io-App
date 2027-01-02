'use strict';

// Message notifications still up (main.js). Each inbox answer retires those it no longer stands for:
// conversation read on any device or gone, or message deleted.

const MAX_NOTES = 50;

// A group they were just put in, which is unread with no message in it.
const addedIn = (c) => !!(c.last && (c.last.kind === 'group_added' || c.last.kind === 'group_created'));
// Not one only marked unread: its messages were read.
const waiting = (c) => !!c && Number(c.unread) > 0 && (!c.marked_unread || addedIn(c));

/*
 * Whether a conversation's last message is news to the player `me` (raw id). In a group its notes and what someone blocked writes
 * are not, but being added to one is, and so is more unread behind them than `before` (undefined: a group not seen yet).
 */
function isNews(c, me, before) {
	if (!(Number(c.unread) > 0)) return false;
	if (!c.group || (!c.last.kind && !c.last.blocked)) return !c.marked_unread;
	if (addedIn(c) && (c.last.who || []).some((who) => String(who).replace(/-/g, '').toLowerCase() === me)) return true;
	return Number(c.unread) > (before || 0) && (!c.marked_unread || before === undefined);
}

function createMessageNotes({ thread }) {
	let notes = [];

	function close(entry) {
		try { entry.note.close(); } catch (err) { /* already gone */ }
		notes = notes.filter((e) => e !== entry);
	}

	return {
		get size() { return notes.length; },

		add(note, fresh) {
			if (!note || !fresh.length) return;
			notes.push({
				note,
				convos: fresh.map((c) => String(c.with.id).toLowerCase()),
				message: fresh.length === 1 ? Number(fresh[0].last.id) : 0,
				unread: fresh.length === 1 ? Number(fresh[0].unread) : 0
			});
			if (notes.length > MAX_NOTES) close(notes[0]);
		},

		// Fewer unread but not none may mean this message was deleted: its conversation is asked.
		retire(list) {
			const byId = new Map((list || []).filter((c) => c && c.with).map((c) => [String(c.with.id).toLowerCase(), c]));
			const asked = [];
			for (const entry of notes.slice()) {
				const rows = entry.convos.map((id) => byId.get(id));
				if (!rows.some(waiting)) {
					close(entry);
					continue;
				}
				const c = rows[0];
				if (!entry.message || !c) continue;
				if (c.last && c.last.deleted && Number(c.last.id) === entry.message) {
					close(entry);
				} else if (Number(c.unread) < entry.unread) {
					entry.unread = Number(c.unread);
					asked.push(Promise.resolve(thread(entry.convos[0], { after: entry.message - 1 })).then((answer) => {
						const m = answer && (answer.messages || []).find((x) => Number(x.id) === entry.message);
						if (m && m.deleted) close(entry);
					}, () => { /* asked again next time */ }));
				}
			}
			return Promise.all(asked);
		},

		clear() {
			for (const entry of notes.slice()) close(entry);
		}
	};
}

module.exports = { createMessageNotes, addedIn, isNews, MAX_NOTES };
