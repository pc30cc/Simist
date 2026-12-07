// Unit tests run with Node's built-in runner: node --test --experimental-strip-types
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, readdirSync, statSync } from 'node:fs'
import { join } from 'node:path'
import fa from './i18n/fa.ts'
import en from './i18n/en.ts'
import { translate, dirOf } from './i18n/index.ts'
import { formatMoney, parseMoney, toLatinDigits, toPersianDigits, formatDate, formatNumber, formatBps, minorDigits } from './format.ts'
import { areaOf, homeFor, loginPath, safeNext } from './area.ts'
import { qs } from './api.ts'

function keys(o: object, prefix = ''): string[] {
  return Object.entries(o).flatMap(([k, v]) => (typeof v === 'string' ? [prefix + k] : keys(v as object, prefix + k + '.')))
}

test('fa and en have the same keys and no empty text', () => {
  assert.deepEqual(keys(fa).sort(), keys(en).sort())
  for (const k of keys(fa)) {
    assert.notEqual(translate(fa, k).trim(), '', `fa ${k}`)
    assert.notEqual(translate(en, k).trim(), '', `en ${k}`)
  }
})

test('placeholders match between languages', () => {
  for (const k of keys(fa)) {
    const ph = (s: string) => (s.match(/\{\w+\}/g) ?? []).sort().join(',')
    assert.equal(ph(translate(fa, k)), ph(translate(en, k)), k)
  }
})

function walk(dir: string): string[] {
  return readdirSync(dir).flatMap((f) => {
    const p = join(dir, f)
    return statSync(p).isDirectory() ? walk(p) : /\.tsx?$/.test(f) ? [p] : []
  })
}

test('every literal t("…") key used in the source exists', () => {
  const src = join(import.meta.dirname, '..')
  const missing: string[] = []
  for (const file of walk(src)) {
    const text = readFileSync(file, 'utf8')
    for (const m of text.matchAll(/\bt\(\s*'([a-zA-Z_]+\.[a-zA-Z_.]+)'/g)) {
      if (translate(fa, m[1]!) === m[1]) missing.push(`${file}: ${m[1]}`)
    }
  }
  assert.deepEqual(missing, [])
})

test('translate fills placeholders and falls back to the key', () => {
  assert.equal(translate(fa, 'common.appPanel', { app: '2Tell' }), 'پنل مدیریت 2Tell')
  assert.equal(translate(en, 'nope.key'), 'nope.key')
  assert.equal(dirOf('fa'), 'rtl')
  assert.equal(dirOf('en'), 'ltr')
})

test('Persian digits both ways', () => {
  assert.equal(toPersianDigits('A1-2025'), 'A۱-۲۰۲۵')
  assert.equal(toLatinDigits('۱۲۳٤٥'), '12345')
  assert.equal(formatNumber(1234567, 'fa'), '۱٬۲۳۴٬۵۶۷')
})

test('money: integer minor units, toman without decimals', () => {
  assert.equal(minorDigits('IRT'), 0)
  assert.equal(formatMoney(150000, 'IRT', 'fa'), '۱۵۰٬۰۰۰ تومان')
  assert.equal(formatMoney(150000, 'IRT', 'en'), '150,000 Toman')
  assert.equal(minorDigits('USD'), 2)
  assert.equal(parseMoney('2.99', 'USD'), 299)
  assert.equal(minorDigits('USD'), 2)
  assert.equal(parseMoney('۱۲٬۵۰۰', 'IRT'), 12500)
  assert.equal(parseMoney('12.5', 'USD'), 1250)
  assert.equal(parseMoney('12.555', 'USD'), null)
  assert.equal(parseMoney('-3', 'USD'), null)
  assert.equal(parseMoney('abc', 'IRT'), null)
  assert.match(formatMoney(1500000, 'IRT', 'fa'), /۱٬۵۰۰٬۰۰۰/)
  assert.match(formatMoney(1250, 'USD', 'en'), /12\.50/)
})

test('Jalali dates in Persian, Gregorian in English', () => {
  const iso = '2026-03-21T08:00:00Z' // 1 Farvardin 1405
  const f = formatDate(iso, 'fa', false)
  assert.match(f, /۱۴۰۵/)
  assert.match(f, /فروردین/)
  assert.match(formatDate(iso, 'en', false), /2026/)
  assert.equal(formatDate(null, 'fa'), '—')
  assert.equal(formatDate('garbage', 'en'), '—')
})

test('basis points as percent', () => {
  assert.equal(formatBps(null, 'fa'), null)
  assert.equal(formatBps(1500, 'en'), '15%')
})

test('query strings skip empty values', () => {
  assert.equal(qs({ a: 1, b: '', c: undefined, q: 'x y' }), '?a=1&q=x+y')
  assert.equal(qs({}), '')
})

test('panel areas: sign-in, landing and redirects stay inside their own panel', () => {
  assert.equal(areaOf('/reseller/finance'), 'reseller')
  assert.equal(areaOf('/admin/accounts'), 'admin')
  assert.equal(loginPath('reseller'), '/reseller/login')
  assert.equal(homeFor(['dashboard.view', 'portal.view'], 'reseller'), '/reseller')
  assert.equal(homeFor(['dashboard.view']), '/admin/dashboard')
  assert.equal(homeFor(['portal.view'], 'admin'), '/reseller')
  assert.equal(safeNext('/admin/accounts', 'admin'), '/admin/accounts')
  assert.equal(safeNext('/reseller', 'admin'), null)
  assert.equal(safeNext('//evil.example', 'admin'), null)
  assert.equal(safeNext('/\\evil.example', 'admin'), null)
  assert.equal(safeNext('/administrator', 'admin'), null)
})
