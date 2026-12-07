import { test } from '@playwright/test'
import { logins, signIn } from './helpers'

// Screenshots for a human review; runs only with SCREENSHOT_DIR set.
const dir = process.env.SCREENSHOT_DIR
test.skip(!dir, 'SCREENSHOT_DIR not set')

test('screens', async ({ browser }) => {
  test.setTimeout(240_000) // waits for fresh TOTP steps between sign-ins
  const L = logins()
  for (const [name, opts] of [
    ['light', { viewport: { width: 1280, height: 860 }, colorScheme: 'light' as const }],
    ['dark', { viewport: { width: 1280, height: 860 }, colorScheme: 'dark' as const }],
    ['phone', { viewport: { width: 390, height: 844 }, colorScheme: 'light' as const }],
  ] as const) {
    const ctx = await browser.newContext({ ...opts, locale: 'fa-IR' })
    const page = await ctx.newPage()
    await page.goto('/')
    await page.screenshot({ path: `${dir}/${name}-site.png`, fullPage: true })
    await page.goto(name === 'phone' ? '/reseller/login' : '/admin/login')
    await page.screenshot({ path: `${dir}/${name}-login.png` })
    await signIn(page, L[name === 'phone' ? 'owner.alef@example.test' : name === 'dark' ? 'finance@example.test' : 'superadmin@example.test']!, name === 'phone' ? 'reseller' : 'admin')
    await page.waitForTimeout(500)
    await page.screenshot({ path: `${dir}/${name}-home.png`, fullPage: true })
    if (name !== 'phone') {
      await page.goto(name === 'dark' ? '/admin/commissions' : '/admin/resellers')
      await page.waitForTimeout(700)
      await page.screenshot({ path: `${dir}/${name}-list.png`, fullPage: true })
    } else {
      await page.goto('/reseller/finance')
      await page.waitForTimeout(700)
      await page.screenshot({ path: `${dir}/${name}-finance.png`, fullPage: true })
    }
    await ctx.close()
  }
})
