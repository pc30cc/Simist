import fa from './fa.ts'
import en from './en.ts'
import type { Dict, Locale } from './types.ts'

export type { Dict, Locale }
export const dictionaries: Record<Locale, Dict> = { fa, en }

export function isLocale(v: unknown): v is Locale {
  return v === 'fa' || v === 'en'
}

export function dirOf(l: Locale): 'rtl' | 'ltr' {
  return l === 'fa' ? 'rtl' : 'ltr'
}

/** Looks up a dotted key ("nav.dashboard") and fills {name} placeholders. Missing keys show the key itself. */
export function translate(dict: Dict, key: string, vars?: Record<string, string | number>): string {
  let cur: unknown = dict
  for (const part of key.split('.')) {
    if (cur && typeof cur === 'object' && part in (cur as Record<string, unknown>)) {
      cur = (cur as Record<string, unknown>)[part]
    } else {
      return key
    }
  }
  if (typeof cur !== 'string') return key
  if (!vars) return cur
  return cur.replace(/\{(\w+)\}/g, (m, name: string) => (name in vars ? String(vars[name]) : m))
}
