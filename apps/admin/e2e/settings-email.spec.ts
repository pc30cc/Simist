import { createServer, type Server } from 'node:http'
import { expect, test } from '@playwright/test'
import { logins, signIn } from './helpers'

// The super admin's Email page against a fake Resend API (RESEND_API_BASE in scripts/admin-e2e.sh). This file runs
// last: after it, the stack sends through the fake provider instead of the log.
const L = logins()

test('email settings: Resend key is write-only, test email reports the outcome class', async ({ page }) => {
  test.setTimeout(120_000)
  const calls: { auth: string; to: string[] }[] = []
  let status = 200
  const fake: Server = createServer((req, res) => {
    let body = ''
    req.on('data', (c) => (body += c))
    req.on('end', () => {
      calls.push({ auth: req.headers.authorization ?? '', to: (JSON.parse(body || '{}').to as string[]) ?? [] })
      res.writeHead(status, { 'Content-Type': 'application/json' })
      res.end(status === 200 ? '{"id":"fake"}' : '{"name":"invalid_api_key","message":"API key is invalid"}')
    })
  })
  await new Promise<void>((r) => fake.listen(18089, '127.0.0.1', r))
  try {
    await signIn(page, L['superadmin@example.test']!)
    await page.getByRole('link', { name: 'ایمیل', exact: true }).click()
    await expect(page.getByRole('heading', { name: 'تنظیمات ایمیل' })).toBeVisible()
    await page.locator('select[name="provider"]').selectOption('resend')
    await page.locator('input[name="from_address"]').fill('no-reply@2tell.app')
    await page.locator('input[name="from_name"]').fill('2Tell')
    const key = 're_E2E_SYNTHETIC_0123456789'
    await page.locator('input[name="resend_api_key"]').fill(key)
    await page.locator('input[name="reason"]').fill('آزمون تنظیم ایمیل')
    await page.getByRole('button', { name: 'ذخیره' }).click()
    await expect(page.getByText('تنظیمات ایمیل ذخیره شد.')).toBeVisible()
    await expect(page.getByText('ثبت شده', { exact: true })).toBeVisible()
    await expect(page.locator('input[name="resend_api_key"]')).toHaveValue('')
    const html = await page.content()
    expect(html).not.toContain(key)
    const view = await page.evaluate(async () => (await fetch('/v1/admin/mail-settings')).text())
    expect(view).not.toContain(key)

    await page.locator('input[name="test_to"]').fill('owner@example.test')
    await page.getByRole('button', { name: 'فرستادن ایمیل آزمایشی' }).click()
    await expect(page.getByRole('status').filter({ hasText: 'فرستاده شد.' })).toBeVisible()
    expect(calls.at(-1)).toEqual({ auth: 'Bearer ' + key, to: ['owner@example.test'] })

    status = 401
    await page.getByRole('button', { name: 'فرستادن ایمیل آزمایشی' }).click()
    await expect(page.getByRole('status').filter({ hasText: 'پذیرفته نشد' })).toBeVisible()
  } finally {
    await new Promise<void>((r) => fake.close(() => r()))
  }
})
