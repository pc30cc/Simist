import type { Locale } from './i18n/types.ts'

// People see Persian digits and the Jalali (Solar Hijri) calendar in Persian; values are stored as UTC instants
// (Gregorian) and integer minor units. Formatting uses the platform's Intl (CLDR), no extra library.

const numberLocale = (l: Locale) => (l === 'fa' ? 'fa-IR' : 'en-GB')
const dateLocale = (l: Locale) => (l === 'fa' ? 'fa-IR-u-ca-persian-nu-arabext' : 'en-GB-u-ca-gregory')

export function formatNumber(n: number | bigint, l: Locale): string {
  return new Intl.NumberFormat(numberLocale(l)).format(n)
}

/** Converts Latin digits in any text to Persian digits (for codes shown inside Persian sentences). */
export function toPersianDigits(s: string): string {
  return s.replace(/[0-9]/g, (d) => String.fromCharCode(0x06f0 + Number(d)))
}

/** Converts Persian and Arabic-Indic digits typed by a person to Latin digits before sending to the API. */
export function toLatinDigits(s: string): string {
  return s
    .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x06f0))
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660))
}

/** Number of minor-unit digits of a currency according to ISO 4217 as the platform knows it (IRR: 0 here). */
export function minorDigits(currency: string): number {
  try {
    return new Intl.NumberFormat('en', { style: 'currency', currency }).resolvedOptions().maximumFractionDigits ?? 2
  } catch {
    return 2
  }
}

export function formatMoney(amountMinor: number, currency: string, l: Locale): string {
  const digits = minorDigits(currency)
  const value = amountMinor / 10 ** digits
  try {
    return new Intl.NumberFormat(numberLocale(l), {
      style: 'currency',
      currency,
      minimumFractionDigits: digits,
      maximumFractionDigits: digits,
    }).format(value)
  } catch {
    return `${formatNumber(value, l)} ${currency}`
  }
}

/** Parses a typed amount ("۱۲٬۵۰۰", "12,500.5") into integer minor units; null when invalid. */
export function parseMoney(input: string, currency: string): number | null {
  const s = toLatinDigits(input).replace(/[\s,٬،]/g, '').replace('٫', '.')
  if (!/^\d+(\.\d+)?$/.test(s)) return null
  const digits = minorDigits(currency)
  const [whole = '0', frac = ''] = s.split('.')
  if (frac.length > digits) return null
  const minor = Number(whole) * 10 ** digits + Number((frac + '0'.repeat(digits)).slice(0, digits) || '0')
  return Number.isSafeInteger(minor) ? minor : null
}

export function formatDate(iso: string | null | undefined, l: Locale, withTime = true): string {
  if (!iso) return '—'
  const d = new Date(iso)
  if (Number.isNaN(d.getTime())) return '—'
  return new Intl.DateTimeFormat(dateLocale(l), withTime ? { dateStyle: 'medium', timeStyle: 'short' } : { dateStyle: 'medium' }).format(d)
}

export function formatBps(bps: number | null | undefined, l: Locale): string | null {
  if (bps === null || bps === undefined) return null
  return new Intl.NumberFormat(numberLocale(l), { style: 'percent', maximumFractionDigits: 2 }).format(bps / 10000)
}
