import { expect, test } from '@playwright/test'
import { logins, mailLink, signIn } from './helpers'

const L = logins()

// The prepaid model end to end: a reseller buys a package with its wallet, finance approves a reported transfer,
// a super admin sends a gift, and a customer redeems one of the codes on the website.
test('prepaid: reseller buys codes, a customer redeems one on the website', async ({ page, browser }) => {
  test.setTimeout(300_000) // waits for fresh TOTP steps between sign-ins
  await signIn(page, L['owner.alef@example.test']!, 'reseller')
  const pkg = page.locator('article', { hasText: '۵ اشتراک یک‌ماهه' })
  await pkg.getByRole('button', { name: 'خرید' }).click()
  const dlg = page.locator('dialog[open]')
  await expect(dlg).toContainText('از کیف پول کم می‌شود')
  await dlg.getByRole('button', { name: 'خرید' }).click()
  await expect(page.locator('dialog[open]')).toContainText('کدهای تازهٔ شما')
  const codes = page.locator('dialog[open] .code-list code')
  await expect(codes).toHaveCount(5)
  const code = (await codes.first().textContent())!.trim()
  expect(code).toMatch(/^[A-Z2-9]{4}-[A-Z2-9]{4}-[A-Z2-9]{4}$/)
  await page.locator('dialog[open]').getByRole('link', { name: 'کدهای من' }).click()
  await expect(page.locator('tbody')).toContainText(code)

  // Finance approves shop B's reported transfer.
  const ctxF = await browser.newContext({ locale: 'fa-IR' })
  const fin = await ctxF.newPage()
  await signIn(fin, L['finance@example.test']!)
  await fin.getByRole('link', { name: 'کیف پول و شارژ' }).click()
  const row = fin.locator('tr', { hasText: 'SYN-TRACK-77' })
  await row.getByRole('button', { name: 'تأیید و شارژ' }).click()
  await fin.locator('dialog[open] input[name="reason"]').fill('واریز در صورت‌حساب دیده شد')
  await fin.locator('dialog[open]').getByRole('button', { name: 'تأیید و شارژ' }).click()
  await expect(fin.getByText('درخواستی در انتظار نیست.')).toBeVisible()
  await ctxF.close()

  // A customer signs up, confirms, and redeems the code typed loosely.
  const ctxC = await browser.newContext({ locale: 'fa-IR' })
  const cust = await ctxC.newPage()
  const email = `e2e.redeem.${Date.now()}@example.test`
  await cust.goto('/my/signup')
  await cust.locator('input[name="email"]').fill(email)
  await cust.locator('input[name="password"]').fill('a customer passphrase')
  await cust.locator('input[name="password2"]').fill('a customer passphrase')
  await cust.locator('input[name="terms"]').check()
  await cust.locator('input[name="privacy"]').check()
  await cust.getByRole('button', { name: 'ساخت حساب' }).click()
  const link = await mailLink(email, '/my/verify')
  await cust.goto('/my/verify' + link.slice(link.indexOf('#')))
  await expect(cust.getByText('ایمیل شما تأیید شد.')).toBeVisible()
  await cust.goto('/my/login')
  await cust.locator('input[name="email"]').fill(email)
  await cust.locator('input[name="password"]').fill('a customer passphrase')
  await cust.getByRole('button', { name: 'ورود' }).first().click()
  await expect(cust).toHaveURL(/\/my$/)
  await cust.locator('input[name="code"]').fill(code.toLowerCase().replaceAll('-', ' '))
  await cust.getByRole('button', { name: 'فعال‌سازی' }).click()
  await expect(cust.getByText('مجوز فعال دارید')).toBeVisible()
  await cust.locator('input[name="code"]').fill(code)
  await cust.getByRole('button', { name: 'فعال‌سازی' }).click()
  await expect(cust.getByText('این کد قبلاً استفاده شده است.')).toBeVisible()
  await ctxC.close()

  // The reseller sees the code as used, with the customer's email masked.
  await page.getByRole('button', { name: 'استفاده‌شده' }).click()
  const used = page.locator('tr', { hasText: '••••-••••-' + code.slice(-4) })
  await expect(used).toContainText('***@example.test')
  await expect(used).not.toContainText(email)

  // A super admin gives every customer some wallet credit.
  const ctxS = await browser.newContext({ locale: 'fa-IR' })
  const sa = await ctxS.newPage()
  await signIn(sa, L['superadmin@example.test']!)
  await sa.getByRole('link', { name: 'هدیه‌ها' }).click()
  await sa.locator('select[name="target"]').selectOption('all_customers')
  await sa.locator('input[name="amount"]').fill('50000')
  await sa.locator('input[name="reason"]').fill('هدیهٔ آزمایشی')
  await sa.getByRole('button', { name: 'ارسال هدیه' }).click()
  await expect(sa.getByText('هدیه برای', { exact: false })).toBeVisible()
  await expect(sa.locator('tbody tr').first()).toContainText('همهٔ کاربران')
  await ctxS.close()
})
