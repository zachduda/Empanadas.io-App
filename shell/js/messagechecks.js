// What a message's envelope and the site don't agree on, as lib/api.js opened it: ref (as later messages name it) and stamp ({ time, own, other }: when its sender's device says it was sent, and after which).

// A device's clock can be this far off, in seconds.
const CLOCK_DRIFT = 600;

// By message id: 'plain' (sent without encryption, where it is on as far as this computer knows), 'time' (its sender's device says another), or 'order' (sent after one that shows below it).
export function notesOf(messages, encrypted) {
	const places = new Map(messages.filter((m) => m.ref).map((m) => [m.ref, m.id]));
	const out = new Map();
	for (const m of messages) {
		if (m.kind || m.deleted || !m.id) continue;
		const notes = [];
		if (encrypted && !m.encrypted) notes.push('plain');
		if (m.stamp && m.sent && Math.abs(m.stamp.time - m.sent) > CLOCK_DRIFT) notes.push('time');
		if (m.stamp && [m.stamp.own, m.stamp.other].some((ref) => ref && places.get(ref) > m.id)) notes.push('order');
		if (notes.length) out.set(m.id, notes);
	}
	return out;
}

// Whether b's notes say what a's do too, and so for both. Two times within two minutes count as one.
export function covers(notes, a, b) {
	return (notes.get(a.id) || []).every((kind) => (notes.get(b.id) || []).includes(kind) && (kind !== 'time' || Math.abs(a.stamp.time - b.stamp.time) <= 120));
}

// when: the time its device says, written out.
export function noteText(kind, m, name, when) {
	if (kind === 'plain') return 'Not encrypted';
	if (kind === 'order') return 'Sent after a message that shows below it.';
	return (m.from_me ? 'Your' : (name || 'They') + "'s") + ' device says this was sent ' + when + '.';
}
