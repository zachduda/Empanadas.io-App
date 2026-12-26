'use strict';

// Turns the iOS String Catalogs into YAML a friend can edit, and back. See ios/README.md.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const YAML = require('yaml');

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
const idOf = (key) => 's' + crypto.createHash('sha256').update(key).digest('hex').slice(0, 8);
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
	if (!code) throw new Error('"' + name + '" is not a language code (such as es, fr or pt-BR)');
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

function header(language) {
	const name = new Intl.DisplayNames('en', { type: 'language' }).of(language);
	return [
		language === SOURCE ? ' Empanadas.io: English. Fix the text in quotes.'
			: ' Empanadas.io: ' + name + '. Edit the "' + language + '" lines; "en" is only for reference.',
		'',
		' - Keep anything in {braces} exactly as it is. You can move it within the sentence.',
		' - Keep the quotes around the text. For a quote inside it, use “ ” or \\".',
		' - one, few, many, other: the wording for different counts.',
		' - Leave "" if you are not sure.'
	].join('\n');
}

function toYaml(catalogs, language) {
	const out = { language };
	for (const [section, catalog] of Object.entries(catalogs)) {
		// Siri's English has to match the code.
		if (section === 'siri' && language === SOURCE) continue;
		const strings = {};
		for (const { id, entry, args, english } of entriesOf(catalog)) {
			if (strings[id]) throw new Error('two strings share the id ' + id);
			const localization = entry.localizations?.[language];
			const mine = language === SOURCE ? english
				: localization ? view(localization, args) : blankFor(entry, english, args, language);
			strings[id] = language === SOURCE ? mine : { [SOURCE]: english, [language]: mine };
		}
		if (Object.keys(strings).length) out[section] = strings;
	}
	const doc = new YAML.Document(out, { aliasDuplicateObjects: false });
	doc.commentBefore = header(language);
	for (const section of doc.contents.items.slice(1)) {
		section.key.spaceBefore = true;
		if (language !== SOURCE) section.value.items.slice(1).forEach((item) => { item.key.spaceBefore = true; });
	}
	return doc.toString({ lineWidth: 0, defaultStringType: 'QUOTE_DOUBLE', defaultKeyType: 'PLAIN' });
}

// Changes the catalogs given to it, leaving out what has a problem.
function fromYaml(catalogs, source) {
	// failsafe: everything is text, so an unquoted No or 1.0 stays as typed.
	const doc = YAML.parseDocument(source, { schema: 'failsafe' });
	if (doc.errors.length) throw new Error(doc.errors[0].message);
	const file = doc.toJS();
	if (!isMap(file) || !file.language) throw new Error('no "language:" line');
	const language = languageOf(file.language);
	const result = { language, changed: [], problems: [], blank: 0 };

	for (const [section, strings] of Object.entries(file)) {
		if (section === 'language') continue;
		if (!catalogs[section] || !isMap(strings) || (section === 'siri' && language === SOURCE)) {
			result.problems.push(section + ': not a section this file can have');
			continue;
		}
		const byId = new Map([...entriesOf(catalogs[section])].map((item) => [item.id, item]));
		for (const [id, given] of Object.entries(strings)) {
			const where = section + '.' + id;
			const item = byId.get(id);
			if (!item) {
				result.problems.push(where + ': no longer in the app');
				continue;
			}
			const { key, entry, args, english } = item;
			let value = language === SOURCE ? given : given?.[language];
			if (typeof value === 'string' && !key.endsWith('\n')) value = value.replace(/\n+$/, '');
			const texts = leaves(value ?? '');
			if (texts.every((text) => text === '')) {
				result.blank++;
				continue;
			}
			try {
				if (texts.includes('')) throw new Error('only partly filled in');
				const old = entry.localizations?.[language];
				const was = language === SOURCE ? english : old && view(old, args);
				if (was !== undefined && same(sortDeep(was), sortDeep(value))) continue;
				if (language !== SOURCE && !same(sortDeep(given[SOURCE]), sortDeep(english))) {
					throw new Error('the English is not what the app has now, export again');
				}
				const localization = build(value, entry, args, english, language);
				entry.localizations = sorted({ ...entry.localizations, [language]: localization });
				catalogs[section].strings[key] = sorted(entry);
				result.changed.push({ where, was, now: value });
			} catch (err) {
				result.problems.push(where + ': ' + err.message + ' in ' + JSON.stringify(value));
			}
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

function exportFiles(names, force) {
	const catalogs = load();
	const existing = Object.values(catalogs).flatMap((c) => Object.values(c.strings).flatMap((e) => Object.keys(e.localizations || {})));
	const languages = names.length ? names.map(languageOf) : [...new Set([SOURCE, ...existing])];
	fs.mkdirSync(FOLDER, { recursive: true });
	for (const language of languages) {
		const file = path.join(FOLDER, language + '.yml');
		const shown = path.relative(process.cwd(), file);
		if (!force && fs.existsSync(file)) {
			let pending = true;
			try {
				const result = fromYaml(load(), fs.readFileSync(file, 'utf8'));
				pending = result.changed.length + result.problems.length > 0;
			} catch { /* unreadable: keep it */ }
			if (pending) {
				console.error('kept ' + shown + ': it differs from the app. Import it first, or add --force to replace it.');
				process.exitCode = 1;
				continue;
			}
		}
		fs.writeFileSync(file, toYaml(catalogs, language));
		console.log('wrote ' + shown);
	}
}

function importFiles(names, dryRun) {
	const files = names.length ? names
		: fs.existsSync(FOLDER) ? fs.readdirSync(FOLDER).filter((name) => /\.ya?ml$/.test(name)).map((name) => path.join(FOLDER, name)) : [];
	if (!files.length) throw new Error('nothing to import, run the export first');
	const catalogs = load();
	// English last: changing it would make the others look out of date.
	const read = files.map((file) => ({ file, source: fs.readFileSync(file, 'utf8') }));
	const isSource = ({ source }) => /^language:\s*["']?en["']?\s*$/m.test(source);
	read.sort((a, b) => isSource(a) - isSource(b));
	for (const { file, source } of read) {
		let result;
		try {
			result = fromYaml(catalogs, source);
		} catch (err) {
			throw new Error(file + ': ' + err.message);
		}
		console.log(file + ' (' + result.language + '): ' + result.changed.length + ' changed, ' + result.blank + ' blank, ' + result.problems.length + ' skipped');
		for (const { where, was, now } of result.changed) {
			if (was !== undefined) console.log('  ' + where + '\n    - ' + JSON.stringify(was) + '\n    + ' + JSON.stringify(now));
		}
		for (const problem of result.problems) console.error('  skipped ' + problem);
		if (result.problems.length) process.exitCode = 1;
	}
	if (dryRun) console.log('dry run, nothing written');
	else save(catalogs);
}

if (require.main === module) {
	const [command, ...rest] = process.argv.slice(2);
	const flags = rest.filter((arg) => arg.startsWith('--'));
	const names = rest.filter((arg) => !arg.startsWith('--'));
	const allowed = { export: '--force', import: '--dry-run' }[command];
	try {
		if (!allowed || flags.some((flag) => flag !== allowed)) {
			throw new Error('usage: strings.js export [language...] [--force]\n       strings.js import [file...] [--dry-run]');
		}
		if (command === 'export') exportFiles(names, flags.length > 0);
		else importFiles(names, flags.length > 0);
	} catch (err) {
		console.error(err.message);
		process.exitCode = 1;
	}
}

module.exports = { toYaml, fromYaml, serialize, load, pluralForms };
