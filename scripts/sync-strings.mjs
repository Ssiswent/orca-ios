#!/usr/bin/env node
// Adds the strings the Swift sources use but App/Resources/Localizable.xcstrings lacks, and changes nothing else.
// An official key comes from the official app's catalogs (its newer English lives in the code, as t('key', 'English'));
// this client's own keys come from scripts/strings-extra.json. A key found in neither is listed and the script fails.
// Usage: node scripts/sync-strings.mjs <official mobile dir> [--find <english text>]
import { readFileSync, writeFileSync, readdirSync } from 'node:fs'
import path from 'node:path'

const [mobileDir, flag, wanted] = process.argv.slice(2)
if (!mobileDir) {
  console.error('usage: sync-strings.mjs <official mobile dir> [--find <english text>]')
  process.exit(1)
}
const root = path.join(path.dirname(new URL(import.meta.url).pathname), '..')
const LOCALES = { en: 'en', zh: 'zh-Hans', 'zh-Hant': 'zh-Hant' }
// Only what the official catalogs translate. A key they lack shows its English, and nothing is reported.
const OFFICIAL_ONLY = ['de', 'es', 'fr', 'ja', 'ko', 'pt', 'ru', 'tr']
const PLURAL = /_(zero|one|two|few|many|other)$/

function flatten(object, prefix = '', out = {}) {
  for (const [key, value] of Object.entries(object)) {
    const full = prefix ? `${prefix}.${key}` : key
    if (value && typeof value === 'object') flatten(value, full, out)
    else if (typeof value === 'string' && value !== '') out[full] = value
  }
  return out
}

function files(dir, extensions) {
  return readdirSync(dir, { withFileTypes: true, recursive: true })
    .filter((entry) => entry.isFile() && extensions.test(entry.name) && !entry.parentPath.includes('node_modules'))
    .map((entry) => path.join(entry.parentPath, entry.name))
}

const extra = JSON.parse(readFileSync(path.join(root, 'scripts/strings-extra.json'), 'utf8'))
const officialTexts = (file) => flatten(JSON.parse(readFileSync(path.join(mobileDir, 'src/i18n/locales', `${file}.json`), 'utf8')))
const catalogs = {}
for (const [file, locale] of Object.entries(LOCALES)) {
  const { overrides = {}, ...own } = extra[file] ?? {}
  const official = officialTexts(file)
  catalogs[locale] = { ...flatten(own), ...official, ...flatten(overrides) }
  if (locale === 'zh-Hans') for (const [key, text] of Object.entries(catalogs[locale])) catalogs[locale][key] = named(text)
}
// t('key', 'English') and t("key", `English`): the English of keys newer than en.json.
const literal = String.raw`(?:'((?:[^'\\]|\\.)*)'|"((?:[^"\\]|\\.)*)")`
const call = new RegExp(String.raw`['"]([a-zA-Z][\w]*(?:\.[\w-]+)+)['"]\s*,\s*` + literal, 'g')
for (const dir of ['src', 'app']) {
  for (const file of files(path.join(mobileDir, dir), /(?<!\.test)\.tsx?$/)) {
    for (const [, key, single, double] of readFileSync(file, 'utf8').matchAll(call)) {
      const text = (single ?? double).replace(/\\(u[0-9a-fA-F]{4}|.)/g, (_, c) =>
        c.length > 1 ? String.fromCharCode(parseInt(c.slice(1), 16)) : c === 'n' ? '\n' : c)
      catalogs.en[key] ??= text
    }
  }
}

if (flag === '--find') {
  for (const [key, text] of Object.entries(catalogs.en)) {
    if (text.toLowerCase().includes(wanted.toLowerCase())) console.log(`${key}\t${text}\t${catalogs['zh-Hans'][key] ?? '-'}`)
  }
  process.exit(0)
}

/** The official Chinese names an agent and a bot in more than one way; here each has one name. */
function named(text) {
  return text
    .replace(/代理(?!服务器|設定|设置|地址)/g, '智能体')
    .replace(/([\u4e00-\u9fff])?机器人(?=([\u4e00-\u9fff])?)/g, (_, before, after) => `${before ? `${before} ` : ''}bot${after ? ' ' : ''}`)
}

function toFormat(text, order) {
  if (/\{\{/.test(text)) text = text.replace(/%/g, '%%')
  return text.replace(/\{\{\s*(\w+)\s*\}\}/g, (_, name) => {
    if (!order.includes(name)) order.push(name)
    return name === 'count' ? `%${order.indexOf(name) + 1}$lld` : `%${order.indexOf(name) + 1}$@`
  })
}

const out = path.join(root, 'App/Resources/Localizable.xcstrings')
const catalog = JSON.parse(readFileSync(out, 'utf8'))
const used = new Set()
// Keys and key prefixes looked up by hand (Bundle.localizedString), and anything else that reads like one.
const literals = new Set()
const prefixes = new Set()
for (const dir of ['App', 'Shared', 'Widgets', 'packages/OrcaCore/Sources']) {
  for (const file of files(path.join(root, dir), /\.swift$/)) {
    const source = readFileSync(file, 'utf8')
    for (const [, key] of source.matchAll(/localized:\s*"([a-zA-Z][\w]*(?:\.[\w-]+)+)"/g)) used.add(key)
    for (const [, key] of source.matchAll(/"([a-zA-Z]\w*(?:\.[\w-]+)+)"/g)) literals.add(key)
    for (const [, prefix] of source.matchAll(/"([a-zA-Z]\w*(?:\.[\w-]+)*\.)\\\(/g)) prefixes.add(prefix)
  }
}
// Host sentences are matched against these whole groups at run time (App/Session/HostText.swift), not named one by one.
const GROUPS = ['session.failure.', 'hostCopy.', 'chat.restartNote.', 'chat.hostStatus.', 'chat.turnStatus.', 'chat.notice.notSignedIn', 'session.writeNotice.', 'chat.nativeChatToolLine.', 'components.native-chat.slashCommandDescriptions.', 'components.native-chat.composer.mcpSkill']
for (const key of Object.keys(catalogs.en)) {
  if (GROUPS.some((group) => key.startsWith(group))) used.add(key.replace(PLURAL, ''))
}
// A key looked up by hand is used as much as one in `String(localized:)`. Method names look alike, but have no Chinese.
for (const key of literals) if (catalogs['zh-Hans'][key] !== undefined || catalogs['zh-Hans'][`${key}_other`] !== undefined) used.add(key)
// One key's translations, their placeholders numbered as the English orders them.
function localized(key, english, byLocale) {
  const order = []
  toFormat(english, order)
  const localizations = {}
  for (const [locale, texts] of Object.entries(byLocale)) {
    const unit = (value) => ({ stringUnit: { state: 'translated', value: toFormat(value, [...order]) } })
    if (texts[key] !== undefined && texts[`${key}_other`] === undefined) {
      localizations[locale] = unit(texts[key])
      continue
    }
    const forms = Object.keys(texts).filter((form) => form.replace(PLURAL, '') === key && PLURAL.test(form))
    if (forms.length === 0) continue
    const plural = Object.fromEntries(forms.map((form) => [PLURAL.exec(form)[1], unit(texts[form])]))
    const values = Object.values(plural).map((form) => form.stringUnit.value)
    localizations[locale] =
      values.length === 1 || values.some((value) => !/%\d+\$lld/.test(value))
        ? (plural.other ?? Object.values(plural)[0]) : { variations: { plural } }
  }
  return localizations
}

// A value this app passes as a number stays one, whatever the official text calls it.
function keepNumbers(english, localizations) {
  const numbers = new Set((JSON.stringify(english ?? '').match(/%\d+\$lld/g) ?? []).map((one) => one.replace('lld', '@')))
  for (const [locale, localization] of Object.entries(localizations)) {
    const text = JSON.stringify(localization).replace(/%\d+\$@/g, (one) => (numbers.has(one) ? one.replace('@', 'lld') : one))
    localizations[locale] = JSON.parse(text)
  }
}

// --refresh takes the official app's words of today for the keys already there.
const refresh = flag === '--refresh'
const missing = []
let added = 0
for (const key of [...used].sort()) {
  // A key already there keeps its words; only a language it lacks is filled in.
  const known = catalog.strings[key]
  const filled = (locale) => {
    const unit = known?.localizations?.[locale]
    return unit && (unit.variations || unit.stringUnit?.value)
  }
  if (known && !refresh && Object.keys(catalogs).every(filled)) continue
  const english = catalogs.en[key] ?? catalogs.en[`${key}_other`]
  if (english === undefined) {
    if (!known) missing.push(key)
    continue
  }
  const localizations = localized(key, english, catalogs)
  if (known) keepNumbers(known.localizations?.en, localizations)
  for (const locale of Object.keys(catalogs)) if (!localizations[locale] && !filled(locale)) missing.push(`${key} (${locale})`)
  if (known) {
    const stale = (locale) => refresh && JSON.stringify(known.localizations?.[locale]) !== JSON.stringify(localizations[locale])
    const gaps = Object.keys(localizations).filter((locale) => !filled(locale) || stale(locale))
    if (stale('en') && filled('en')) console.log(`${key}\n  - ${JSON.stringify(known.localizations.en)}\n  + ${JSON.stringify(localizations.en)}`)
    else if (stale('zh-Hans') && filled('zh-Hans')) console.log(`${key}\n  - ${JSON.stringify(known.localizations['zh-Hans'])}\n  + ${JSON.stringify(localizations['zh-Hans'])}`)
    for (const locale of gaps) known.localizations[locale] = localizations[locale]
    added += gaps.length > 0 ? 1 : 0
    continue
  }
  catalog.strings[key] = { extractionState: 'manual', localizations }
  added += 1
}

// The other languages follow the English this app shows: a translation of a different sentence, one naming a value the
// code does not pass, would crash or mislead, so that key stays English.
const others = Object.fromEntries(OFFICIAL_ONLY.map((locale) => [locale, officialTexts(locale)]))
const values = (localization) =>
  localization?.variations ? Object.values(localization.variations.plural).map((form) => form.stringUnit.value) : [localization?.stringUnit?.value ?? '']
const placeholders = (localization) => new Set(values(localization).flatMap((value) => value.match(/%\d+\$(?:@|lld)/g) ?? []))
// Xcode writes a key with placeholders into a language that lacks it as itself, and the screen shows the key. Those
// languages hold the English, marked for review, until the official app translates it.
const borrowed = (localization) => JSON.stringify(localization ?? null).includes('"needs_review"')
let translated = 0
for (const [key, entry] of Object.entries(catalog.strings)) {
  for (const locale of OFFICIAL_ONLY) if (borrowed(entry.localizations?.[locale])) delete entry.localizations[locale]
  if (!used.has(key) && !literals.has(key) && ![...prefixes].some((prefix) => key.startsWith(prefix))) continue
  if (OFFICIAL_ONLY.every((locale) => entry.localizations?.[locale])) continue
  const english = catalogs.en[key] ?? catalogs.en[`${key}_other`]
  if (english === undefined) continue
  const { en, ...found } = localized(key, english, { en: catalogs.en, ...others })
  const passed = placeholders(entry.localizations?.en)
  if (placeholders(en).size !== passed.size || [...placeholders(en)].some((one) => !passed.has(one))) continue
  for (const [locale, localization] of Object.entries(found)) {
    if (entry.localizations[locale] || [...placeholders(localization)].some((one) => !passed.has(one))) continue
    entry.localizations[locale] = localization
    translated += 1
  }
}
for (const entry of Object.values(catalog.strings)) {
  const english = entry.localizations?.en
  if (!values(english).some((value) => /%\d*\$?(?:@|lld)/.test(value))) continue
  const copy = JSON.stringify(english).replaceAll('"translated"', '"needs_review"')
  for (const locale of OFFICIAL_ONLY) entry.localizations[locale] ??= JSON.parse(copy)
}
catalog.strings = Object.fromEntries(Object.entries(catalog.strings).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)))
writeFileSync(out, JSON.stringify(catalog, null, 2) + '\n')
console.log(`added ${added} keys, ${translated} translations in other languages`)
if (missing.length) {
  console.error(`no text for:\n  ${missing.join('\n  ')}`)
  process.exitCode = 1
}
