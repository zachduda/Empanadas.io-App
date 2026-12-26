'use strict';

// Turns the iOS String Catalogs into CSV a friend can edit in a spreadsheet, and back. See ios/README.md.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const IOS = path.join(__dirname, '..', 'ios');
const FOLDER = path.join(IOS, 'Translations');
const SOURCE = 'en';
const CATALOGS = {
	app: 'Empanadas/Resources/Localizable.xcstrings',
	permissions: 'Empanadas/Resources/InfoPlist.xcstrings',
	siri: 'Empanadas/Resources/AppShortcuts.xcstrings',
	widget: 'EmpanadasWidget/Localizable.xcstrings',
	notifications: 'EmpanadasNotifications/Localizable.xcstrings'
};

const SPEC = /%(?:(\d+)\$)?(@|l{0,2}[du]|(?:\.\d+)?l?f)/g;
const isMap = (value) => !!value && typeof value === 'object' && !Array.isArray(value);
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
const idOf = (key) => crypto.createHash('sha256').update(key).digest('hex').slice(0, 8);
const mapValues = (object, fn) => Object.fromEntries(Object.entries(object).map(([k, v]) => [k, fn(v, k)]));
const sorted = (object) => Object.fromEntries(Object.entries(object).sort(([a], [b]) => (a < b ? -1 : 1)));

// As Xcode writes it, so a diff is only what changed.
function serialize(value, indent = '') {
	const inner = indent + '  ';
	if (Array.isArray(value)) {
		return '[\n' + value.map((v) => inner + serialize(v, inner)).join(',\n') + '\n' + indent + ']';
	}
	if (!isMap(value)) return JSON.stringify(value);
	const lines = Object.entries(value).map(([k, v]) => inner + JSON.stringify(k) + ' : ' + serialize(v, inner));
	return '{\n' + lines.join(',\n') + '\n' + indent + '}';
}

function languageOf(name) {
	let code;
	try {
		[code] = Intl.getCanonicalLocales(String(name).replace(/_/g, '-'));
	} catch {
		code = null;
	}
	if (!code || !new Intl.DisplayNames('en', { type: 'language', fallback: 'none' }).of(code)) throw new Error('"' + name + '" is not a language code (such as es, fr or pt-BR)');
	return code;
}

function pluralForms(language) {
	const rules = new Intl.PluralRules(language);
	const used = new Set(['other']);
	for (let n = 0; n <= 200; n++) used.add(rules.select(n));
	return ['zero', 'one', 'two', 'few', 'many', 'other'].filter((form) => used.has(form));
}

function argumentsOf(key, entry) {
	const args = {};
	const english = entry.localizations?.[SOURCE];
	const read = (text) => [...text.matchAll(SPEC)].forEach((m, i) => { args[m[1] || i + 1] = m[2]; });
	read(key);
	if (!Object.keys(args).length && english?.stringUnit) read(english.stringUnit.value);
	const several = Object.keys(args).length > 1;
	return mapValues(args, (spec, at) => ({ spec, several, label: (spec === '@' ? 'text' : 'number') + (several ? at : '') }));
}

// %1$@ is shown as {text1}, %lld as {number}, %arg as {count}, ${game} as {game}.
function friendly(text, args) {
	let seen = 0;
	const out = text
		.replace(/%#@(\w+)@/g, '{$1}')
		.replace(/%arg/g, '{count}')
		.replace(/\$\{(\w+)\}/g, '{$1}')
		.replace(SPEC, (raw, at, spec) => {
			seen++;
			const arg = args[at || seen];
			return arg && arg.spec === spec ? '{' + arg.label + '}' : raw;
		});
	return Object.keys(args).length ? out.replace(/%%/g, '%') : out;
}

function native(text, args, subs) {
	const formatted = Object.keys(args).length > 0;
	return (formatted ? text.replace(/%/g, '%%') : text).replace(/\{(\w+)\}/g, (raw, name) => {
		if (name === 'count') return '%arg';
		if (subs.includes(name)) return '%#@' + name + '@';
		const found = Object.entries(args).find(([, arg]) => arg.label === name);
		if (!found) return '${' + name + '}';
		return '%' + (found[1].several ? found[0] + '$' : '') + found[1].spec;
	});
}

const placeholders = (text) => new Set([...text.matchAll(/\{([^{}]*)\}/g)].map((m) => m[1]));

// Plain text, a list (what Siri hears), plural forms, or a sentence with plural parts.
function view(localization, args) {
	const forms = (variations) => {
		if (!same(Object.keys(variations), ['plural'])) throw new Error('only plural variations are supported');
		return mapValues(variations.plural, (form) => friendly(form.stringUnit.value, args));
	};
	if (localization.stringSet) return localization.stringSet.values.map((text) => friendly(text, args));
	if (localization.variations) return forms(localization.variations);
	const text = friendly(localization.stringUnit.value, args);
	if (!localization.substitutions) return text;
	return { text, ...mapValues(localization.substitutions, (sub) => forms(sub.variations)) };
}

const englishView = (key, entry, args) =>
	view(entry.localizations?.[SOURCE] || { stringUnit: { value: key } }, args);

function blankFor(entry, english, args, language) {
	const forms = () => Object.fromEntries(pluralForms(language).map((form) => [form, '']));
	if (Array.isArray(english)) return english.map(() => '');
	if (isMap(english) && 'text' in english) return mapValues(english, (_, name) => (name === 'text' ? '' : forms()));
	const plural = Object.values(entry.localizations || {}).some((l) => l.variations);
	return plural && Object.keys(args).length === 1 ? forms() : '';
}

const leaves = (value) => (typeof value === 'object' && value ? Object.values(value).flatMap(leaves) : [value]);

function build(value, entry, args, english, language) {
	const old = entry.localizations?.[language] || {};
	const expected = new Set(leaves(english).flatMap((text) => [...placeholders(text)]));
	const subs = Object.assign({}, ...Object.values(entry.localizations || {}).map((l) => l.substitutions || {}));
	for (const name of ['count', ...Object.keys(subs)]) expected.delete(name);
	for (const arg of Object.values(args)) expected.add(arg.label);

	const check = (text, wanted, optional = []) => {
		if (typeof text !== 'string') throw new Error('expected text');
		const has = placeholders(text);
		const unknown = [...has].filter((name) => !wanted.includes(name) && !optional.includes(name));
		const missing = wanted.filter((name) => !has.has(name));
		if (unknown.length) throw new Error('unknown ' + unknown.map((n) => '{' + n + '}').join(', '));
		if (missing.length) throw new Error('missing ' + missing.map((n) => '{' + n + '}').join(', '));
	};
	const unit = (text, was) => (was && friendly(was.value, args) === text ? was
		: { state: 'translated', value: native(text, args, Object.keys(subs)) });
	const plural = (forms, was, wanted) => {
		const known = new Set([...new Intl.PluralRules(language).resolvedOptions().pluralCategories, 'zero']);
		const odd = Object.keys(forms).find((form) => !known.has(form));
		if (odd) throw new Error('"' + odd + '" is not a plural form in ' + language);
		if (!('other' in forms)) throw new Error('missing the "other" form');
		return {
			plural: sorted(mapValues(forms, (text, form) => {
				check(text, form === 'other' ? wanted : [], wanted);
				return { stringUnit: unit(text, was?.plural?.[form]?.stringUnit) };
			}))
		};
	};

	if (Array.isArray(english)) {
		if (!Array.isArray(value) || !value.length) throw new Error('expected a list');
		value.forEach((text) => check(text, ['applicationName'], [...expected]));
		return { stringSet: { state: 'translated', values: value.map((text) => native(text, args, [])) } };
	}
	if (Array.isArray(value)) throw new Error('expected text, not a list');
	if (!isMap(value)) {
		check(value, [...expected]);
		return { stringUnit: unit(value, old.stringUnit) };
	}
	if (!('text' in value)) {
		const only = Object.values(args);
		if (only.length !== 1 || only[0].spec === '@') throw new Error('plural forms need a string with a single {number}');
		return { variations: plural(value, old.variations, [...expected]) };
	}

	const { text, ...parts } = value;
	const names = Object.keys(parts);
	const odd = names.find((name) => !subs[name] || !isMap(parts[name]));
	if (odd) throw new Error('unknown part "' + odd + '"');
	const counted = names.map((name) => args[subs[name].argNum].label);
	check(text, [...[...expected].filter((name) => !counted.includes(name)), ...names]);
	return {
		stringUnit: unit(text, old.stringUnit),
		substitutions: sorted(mapValues(parts, (forms, name) => ({
			argNum: subs[name].argNum,
			formatSpecifier: subs[name].formatSpecifier,
			variations: plural(forms, old.substitutions?.[name]?.variations, ['count'])
		})))
	};
}

function* entriesOf(catalog) {
	for (const [key, entry] of Object.entries(catalog.strings)) {
		if (entry.shouldTranslate === false || entry.extractionState === 'stale') continue;
		const args = argumentsOf(key, entry);
		yield { id: idOf(key), key, entry, args, english: englishView(key, entry, args) };
	}
}

// One row per wording: '' for plain text, 'one', 'text', 'days.other', or a place in a list.
function flatten(value, at = '') {
	if (typeof value === 'string') return [[at, value]];
	return Object.entries(value).flatMap(([name, inner]) =>
		flatten(inner, at + (at && '.') + (Array.isArray(value) ? Number(name) + 1 : name)));
}

function unflatten(rows) {
	const forms = [...rows.keys()];
	if (forms.length === 1 && forms[0] === '') return rows.get('');
	if (forms.every((form) => /^\d+$/.test(form))) return forms.sort((a, b) => a - b).map((form) => rows.get(form));
	const out = {};
	for (const [form, text] of rows) {
		const [name, inner, ...rest] = form.split('.');
		if (!name || rest.length || (inner !== undefined && name in out && !isMap(out[name]))) throw new Error('unexpected form "' + form + '"');
		if (inner === undefined) out[name] = text;
		else (out[name] ??= {})[inner] = text;
	}
	return out;
}

function englishAt(english, form) {
	let at = english;
	for (const name of form ? form.split('.') : []) {
		if (typeof at === 'string') break;
		at = Array.isArray(at) ? at[name - 1] : at[name] ?? at.other;
	}
	while (isMap(at)) at = at.text ?? at.other;
	return at ?? '';
}

const cell = (text) => (/[",;\r\n]|^\s|\s$/.test(text) ? '"' + text.replace(/"/g, '""') + '"' : text);

function parseCsv(source) {
	const text = source.replace(/^\uFEFF/, '');
	// Excel separates with ; where the comma is the decimal point.
	const [, separator] = /^"?id"?([,;\t])/.exec(text) || [];
	if (!separator) throw new Error('the first row should start with id,form,en');
	const rows = [];
	let row = [], value = '', quoted = false;
	const endRow = () => { rows.push([...row, value]); row = []; value = ''; };
	for (let i = 0; i < text.length; i++) {
		const c = text[i];
		if (quoted) {
			if (c !== '"') value += c;
			else if (text[i + 1] === '"') { value += '"'; i++; }
			else quoted = false;
		} else if (c === '"' && value === '') quoted = true;
		else if (c === separator) { row.push(value); value = ''; }
		else if (c === '\n') endRow();
		else if (c !== '\r') value += c;
	}
	if (quoted) throw new Error('a quote is never closed');
	if (value || row.length) endRow();
	return rows.filter((cells) => cells.some(Boolean));
}

function toCsv(catalogs, language) {
	const translated = language !== SOURCE;
	const rows = [['id', 'form', SOURCE, ...(translated ? [language] : [])]];
	for (const [section, catalog] of Object.entries(catalogs)) {
		// Siri's English has to match the code.
		if (section === 'siri' && !translated) continue;
		const ids = new Set();
		for (const { id, entry, args, english } of entriesOf(catalog)) {
			if (ids.has(id)) throw new Error('two strings share the id ' + id);
			ids.add(id);
			const localization = entry.localizations?.[language];
			const mine = !translated ? english
				: localization ? view(localization, args) : blankFor(entry, english, args, language);
			for (const [form, text] of flatten(mine)) {
				rows.push([section + '.' + id, form, englishAt(english, form), ...(translated ? [text] : [])]);
			}
		}
	}
	// The mark is what makes Excel read the accents.
	return '\uFEFF' + rows.map((cells) => cells.map(cell).join(',') + '\n').join('');
}

// A spreadsheet can lose the space after "Draft: ".
function spacedLike(text, english) {
	if (!text.trim() || !english.trim()) return text.trim();
	return /^\s*/.exec(english)[0] + text.trim() + /\s*$/.exec(english)[0];
}

// Changes the catalogs given to it, leaving out what has a problem.
function fromCsv(catalogs, source) {
	const [head, ...rows] = parseCsv(source);
	const names = head.map((name) => name.trim());
	if (!same(names.slice(0, 3), ['id', 'form', SOURCE])) throw new Error('the first row should start with id,form,en');
	const language = names[3] ? languageOf(names[3]) : SOURCE;
	const column = language === SOURCE ? 2 : 3;
	const result = { language, changed: [], problems: [], gone: [], blank: 0 };

	const items = new Map(Object.entries(catalogs).flatMap(([section, catalog]) =>
		(section === 'siri' && language === SOURCE ? [] : [...entriesOf(catalog)].map((item) => [section + '.' + item.id, { ...item, section }]))));
	const given = new Map();
	for (const cells of rows) {
		const [id, form] = cells.map((text) => text.trim());
		if (!given.has(id)) given.set(id, { forms: new Map(), english: new Map() });
		const string = given.get(id);
		if (string.forms.has(form)) string.twice = true;
		string.forms.set(form, cells[column] ?? '');
		string.english.set(form, cells[2] ?? '');
	}

	for (const [where, { forms, english: reference, twice }] of given) {
		const item = items.get(where);
		if (!item) {
			result.gone.push(where);
			continue;
		}
		const { section, key, entry, args, english } = item;
		for (const [form, text] of forms) forms.set(form, spacedLike(text, englishAt(english, form)));
		const texts = [...forms.values()];
		if (texts.every((text) => text === '')) {
			result.blank++;
			continue;
		}
		try {
			if (twice) throw new Error('listed twice');
			if (texts.includes('')) throw new Error('only partly filled in');
			if (texts.some((text) => /^#(ERROR!|NAME\?|VALUE!|REF!|N\/A)/.test(text))) throw new Error('the spreadsheet took it for a formula');
			const value = unflatten(forms);
			const old = entry.localizations?.[language];
			const was = language === SOURCE ? english : old && view(old, args);
			if (was !== undefined && same(sortDeep(was), sortDeep(value))) continue;
			if (language !== SOURCE && [...reference].some(([form, text]) => text.trim() !== englishAt(english, form).trim())) {
				throw new Error('the English is not what the app has now, export again');
			}
			const localization = build(value, entry, args, english, language);
			entry.localizations = sorted({ ...entry.localizations, [language]: localization });
			catalogs[section].strings[key] = sorted(entry);
			result.changed.push({ where, was, now: value });
		} catch (err) {
			result.problems.push(where + ': ' + err.message + ' in ' + JSON.stringify(texts.length > 1 ? texts : texts[0]));
		}
	}
	return result;
}

function sortDeep(value) {
	return isMap(value) ? sorted(mapValues(value, sortDeep)) : value;
}

const load = () => mapValues(CATALOGS, (file) => JSON.parse(fs.readFileSync(path.join(IOS, file), 'utf8')));

function save(catalogs) {
	for (const [section, catalog] of Object.entries(catalogs)) {
		const file = path.join(IOS, CATALOGS[section]);
		const before = fs.readFileSync(file, 'utf8');
		if (same(JSON.parse(before), catalog)) continue;
		fs.writeFileSync(file, serialize(catalog) + (before.endsWith('\n') ? '\n' : ''));
	}
}

function read(file) {
	try {
		return new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(fs.readFileSync(file));
	} catch (err) {
		if (err.code !== 'ERR_ENCODING_INVALID_ENCODED_DATA') throw err;
		throw new Error(file + ': not UTF-8, save it as "CSV UTF-8"');
	}
}

function warn(file, text) {
	const shown = path.relative(process.cwd(), file);
	if (!process.env.GITHUB_ACTIONS) console.error('  skipped ' + shown + ': ' + text);
	else console.log('::warning file=' + path.relative(path.join(__dirname, '..'), file) + '::' + text.replace(/%/g, '%25').replace(/\r/g, '%0D').replace(/\n/g, '%0A'));
}

const fileOf = (language) => path.join(FOLDER, language + '.csv');
const listed = () => (fs.existsSync(FOLDER) ? fs.readdirSync(FOLDER).filter((name) => /^[\w-]+\.csv$/.test(name)).map((name) => path.join(FOLDER, name)) : []);

// A file whose columns were moved would put one language in another's place.
function readOwn(file) {
	const source = read(file);
	const [head] = parseCsv(source);
	const language = head[3]?.trim() ? languageOf(head[3].trim()) : SOURCE;
	if (path.resolve(file) !== fileOf(language) && path.dirname(path.resolve(file)) === FOLDER) {
		throw new Error('its columns are for ' + language);
	}
	return source;
}

// Whether it has wording the catalogs don't.
function pending(file) {
	try {
		const { changed, problems } = fromCsv(load(), readOwn(file));
		return changed.length + problems.length > 0;
	} catch {
		return true;
	}
}

function languagesIn(catalogs) {
	const existing = Object.values(catalogs).flatMap((c) => Object.values(c.strings).flatMap((e) => Object.keys(e.localizations || {})));
	return [...new Set([SOURCE, ...existing, ...listed().map((file) => languageOf(path.basename(file, '.csv')))])];
}

function outdated() {
	const catalogs = load();
	return languagesIn(catalogs).filter((language) => !fs.existsSync(fileOf(language)) ||
		read(fileOf(language)).replace(/\r\n/g, '\n') !== toCsv(catalogs, language)).map(fileOf);
}

// The CSVs win: their wording goes in the catalogs, then new strings go in the CSVs. What can't be used is warned about and kept.
function sync() {
	const usable = listed().filter((file) => {
		try {
			fromCsv(load(), readOwn(file));
			return true;
		} catch (err) {
			warn(file, err.message);
			return false;
		}
	});
	if (usable.length) importFiles(usable, false);
	exportFiles([], false);
	process.exitCode = 0;
}

function exportFiles(names, force) {
	const catalogs = load();
	const languages = names.length ? names.map(languageOf) : languagesIn(catalogs);
	fs.mkdirSync(FOLDER, { recursive: true });
	for (const language of languages) {
		const file = fileOf(language);
		const shown = path.relative(process.cwd(), file);
		if (!force && fs.existsSync(file) && pending(file)) {
			console.error('kept ' + shown + ': it has wording the app does not. Import it first, or add --force to replace it.');
			process.exitCode = 1;
			continue;
		}
		fs.writeFileSync(file, toCsv(catalogs, language));
		console.log('wrote ' + shown);
	}
}

function importFiles(names, dryRun) {
	const files = names.length ? names : listed();
	if (!files.length) throw new Error('nothing to import, run the export first');
	const catalogs = load();
	const current = new Set(listed().filter((file) => !pending(file)));
	// English last: changing it would make the others look out of date.
	const sources = files.map((file) => ({ file, source: readOwn(file) }));
	const isSource = ({ source }) => !parseCsv(source)[0]?.[3]?.trim();
	sources.sort((a, b) => isSource(a) - isSource(b));
	for (const { file, source } of sources) {
		let result;
		try {
			result = fromCsv(catalogs, source);
		} catch (err) {
			throw new Error(file + ': ' + err.message);
		}
		const { language, changed, problems, gone, blank } = result;
		console.log(path.relative(process.cwd(), file) + ' (' + language + '): ' + changed.length + ' changed, ' + blank + ' blank, ' +
			problems.length + ' skipped, ' + gone.length + ' no longer in the app');
		for (const { where, was, now } of changed) {
			if (was !== undefined) console.log('  ' + where + '\n    - ' + JSON.stringify(was) + '\n    + ' + JSON.stringify(now));
		}
		for (const problem of problems) warn(file, problem);
		const own = path.resolve(file) === fileOf(language);
		if (problems.length) {
			process.exitCode = 1;
			if (own) current.delete(fileOf(language));
		} else if (own || !fs.existsSync(fileOf(language))) current.add(fileOf(language));
	}
	if (dryRun) {
		console.log('dry run, nothing written');
		return;
	}
	save(catalogs);
	fs.mkdirSync(FOLDER, { recursive: true });
	for (const file of current) fs.writeFileSync(file, toCsv(catalogs, languageOf(path.basename(file, '.csv'))));
}

if (require.main === module) {
	const [command, ...rest] = process.argv.slice(2);
	const flags = rest.filter((arg) => arg.startsWith('--'));
	const names = rest.filter((arg) => !arg.startsWith('--'));
	const allowed = { export: '--force', import: '--dry-run', sync: 'none' }[command];
	try {
		if (!allowed || flags.some((flag) => flag !== allowed)) {
			throw new Error('usage: strings.js export [language...] [--force]\n       strings.js import [file...] [--dry-run]\n       strings.js sync');
		}
		if (command === 'export') exportFiles(names, flags.length > 0);
		else if (command === 'sync') sync();
		else importFiles(names, flags.length > 0);
	} catch (err) {
		console.error(err.message);
		process.exitCode = 1;
	}
}

module.exports = { toCsv, fromCsv, parseCsv, serialize, load, outdated, pluralForms };
