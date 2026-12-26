'use strict';

const assert = require('assert');
const { toYaml, fromYaml, serialize, load, pluralForms } = require('../scripts/strings');

const unit = (value, state = 'translated') => ({ stringUnit: { state, value } });
const plural = (one, other) => ({ plural: { one: unit(one), other: unit(other) } });
const sub = (one, other) => ({ days: { argNum: 2, formatSpecifier: 'lld', variations: plural(one, other) } });
const make = () => ({
	app: {
		sourceLanguage: 'en',
		strings: {
			'%@': {},
			'%@ sent %lld': { localizations: { en: unit('%1$@ sent %2$lld', 'new'), es: unit('%1$@ envió %2$lld') } },
			'%lld days': { localizations: { en: { variations: plural('%lld day', '%lld days') }, es: { variations: plural('%lld día', '%lld días') } } },
			'%@ for %lld days': {
				localizations: {
					en: { ...unit('%1$@ for %#@days@'), substitutions: sub('a day', '%arg days') },
					es: { ...unit('%1$@ por %#@days@'), substitutions: sub('un día', '%arg días') }
				}
			},
			'%lld%% off': { localizations: { es: unit('%lld%% menos') } },
			No: { localizations: { es: unit('No') } },
			Hidden: { shouldTranslate: false }
		},
		version: '1.0'
	},
	siri: {
		sourceLanguage: 'en',
		strings: {
			'Open ${applicationName}': { localizations: { en: { stringSet: { state: 'new', values: ['Open ${applicationName}'] } }, es: { stringSet: { state: 'translated', values: ['Abrir ${applicationName}'] } } } }
		},
		version: '1.0'
	}
});

// Through YAML with one edit.
function edit(language, from, to) {
	const catalogs = make();
	const yaml = toYaml(catalogs, language);
	assert.ok(yaml.includes(from), 'not in the YAML: ' + from + '\n' + yaml);
	const result = fromYaml(catalogs, yaml.replace(from, () => to));
	return { catalogs, result, strings: catalogs.app.strings };
}

for (const catalogs of [make(), load()]) {
	const before = JSON.stringify(catalogs);
	for (const language of ['en', 'es', 'ru']) {
		const { changed, problems } = fromYaml(catalogs, toYaml(catalogs, language));
		assert.deepStrictEqual([changed, problems], [[], []], language);
	}
	assert.strictEqual(JSON.stringify(catalogs), before, 'an untouched file changes nothing');
}
assert.ok(!toYaml(make(), 'es').includes('Hidden'));

let { strings, result, catalogs } = edit('es', '"{text1} envió {number2}"', '"{number2} de {text1}"');
assert.strictEqual(result.changed.length, 1);
assert.deepStrictEqual(strings['%@ sent %lld'].localizations.es, unit('%2$lld de %1$@'), 'placeholders can move');

({ strings } = edit('es', '"{number}% menos"', '"menos {number}%"'));
assert.strictEqual(strings['%lld%% off'].localizations.es.stringUnit.value, 'menos %lld%%');

({ strings } = edit('es', '"{count} días"', '"{count} jornadas"'));
assert.strictEqual(strings['%@ for %lld days'].localizations.es.substitutions.days.variations.plural.other.stringUnit.value, '%arg jornadas');

({ strings } = edit('en', '"No"', 'Nope'));
assert.deepStrictEqual(strings.No.localizations.en, unit('Nope'), 'English is corrected without changing the key');

({ catalogs } = edit('es', '"Abrir {applicationName}"', '"Abre {applicationName}"'));
assert.deepStrictEqual(Object.values(catalogs.siri.strings)[0].localizations.es.stringSet.values, ['Abre ${applicationName}']);

for (const [from, to, why] of [
	['"{text1} envió {number2}"', '"{text1} envió"', /missing \{number2\}/],
	['"{text1} envió {number2}"', '"{texto} envió {number2}"', /unknown \{texto\}/],
	['"{number} días"', '""', /partly/],
	['en: "No"', 'en: "Nope"', null],
	['es: "No"', 'es: "Nones"\n    en: "x"', 'duplicate']
]) {
	if (why === 'duplicate') {
		assert.throws(() => edit('es', from, to), /unique/);
		continue;
	}
	const { catalogs: after, result: { problems } } = edit('es', from, to);
	assert.strictEqual(problems.length, why ? 1 : 0, to);
	if (why) assert.match(problems[0], why);
	assert.deepStrictEqual(after, make(), 'a string with a problem is left alone');
}

const moved = make();
const old = toYaml(moved, 'es').replace('es: "No"', 'es: "Nones"');
moved.app.strings.No.localizations.en = unit('Nope');
assert.match(fromYaml(moved, old).problems[0], /export again/);

assert.deepStrictEqual(pluralForms('ru'), ['one', 'few', 'many', 'other']);
assert.deepStrictEqual(pluralForms('es'), ['one', 'other']);
({ strings, result } = edit('fr', 'sent {number2}"\n    fr: ""', 'sent {number2}"\n    fr: "{text1} a envoyé {number2}"'));
assert.deepStrictEqual([result.changed.length, result.problems.length], [1, 0]);
assert.deepStrictEqual(Object.keys(strings['%@ sent %lld'].localizations), ['en', 'es', 'fr']);

assert.strictEqual(serialize({ a: {}, b: ['x'] }), '{\n  "a" : {\n\n  },\n  "b" : [\n    "x"\n  ]\n}');
console.log('  ok    strings to YAML and back');
