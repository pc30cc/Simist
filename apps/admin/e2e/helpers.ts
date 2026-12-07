import { createHmac } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { expect, type Page } from '@playwright/test'

export interface Login {
  email: string
  role: string
  password: string
  totp_secret?: string
}

export function logins(): Record<string, Login> {
  const file = process.env.E2E_LOGINS
  if (!file) throw new Error('E2E_LOGINS must point to the JSON written by `api seed-synthetic --out`')
  const data = JSON.parse(readFileSync(file, 'utf8')) as { logins: Login[] }
  return Object.fromEntries(data.logins.map((l) => [l.email, l]))
}

function base32(s: string): Buffer {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
  let bits = ''
  for (const c of s.replace(/=+$/, '').toUpperCase()) bits += alphabet.indexOf(c).toString(2).padStart(5, '0')
  const bytes: number[] = []
  for (let i = 0; i + 8 <= bits.length; i += 8) bytes.push(parseInt(bits.slice(i, i + 8), 2))
  return Buffer.from(bytes)
}

/** RFC 6238 (SHA-1, 6 digits, 30 s), for the synthetic test secrets only. */
export function totp(secret: string, step: number): string {
  const msg = Buffer.alloc(8)
  msg.writeBigUInt64BE(BigInt(step))
  const h = createHmac('sha1', base32(secret)).update(msg).digest()
  const o = h[h.length - 1]! & 0xf
  const n = ((h[o]! & 0x7f) << 24) | (h[o + 1]! << 16) | (h[o + 2]! << 8) | h[o + 3]!
  return String(n % 1_000_000).padStart(6, '0')
}

const lastStep = new Map<string, number>()

/** A code for a step this secret has not used yet in this run (the server refuses replays). */
export async function freshCode(secret: string): Promise<string> {
  for (;;) {
    const step = Math.floor(Date.now() / 30_000)
    if ((lastStep.get(secret) ?? -1) < step) {
      lastStep.set(secret, step)
      return totp(secret, step)
    }
    await new Promise((r) => setTimeout(r, 1000))
  }
}

export async function signIn(page: Page, l: Login, area: 'admin' | 'reseller' = 'admin') {
  await page.goto(`/${area}/login`)
  await page.locator('input[name="email"]').fill(l.email)
  await page.locator('input[name="password"]').fill(l.password)
  await page.locator('form button[type="submit"]').click()
  if (l.totp_secret) {
    await expect(page.locator('input[name="code"]')).toBeVisible()
    await page.locator('input[name="code"]').fill(await freshCode(l.totp_secret))
    await page.locator('form button[type="submit"]').click()
  }
  await page.waitForURL(/\/(admin\/dashboard|reseller)/)
}

// The API runs with MAIL_MODE=log in the e2e stack (APP_ENV=test): the verification link is read from its log.
export async function mailLink(to: string, path: string): Promise<string> {
  const file = process.env.E2E_API_LOG
  if (!file) throw new Error('E2E_API_LOG is not set')
  for (let i = 0; i < 40; i++) {
    const lines = readFileSync(file, 'utf8').split('\n').filter((l) => l.includes('"to":"' + to + '"'))
    for (const l of lines.reverse()) {
      const m = new RegExp(`https://[^\\s"]+${path}#t=[A-Za-z0-9_-]+`).exec(JSON.parse(l).text as string)
      if (m) return m[0]
    }
    await new Promise((r) => setTimeout(r, 1000))
  }
  throw new Error('no mail for ' + to)
}

