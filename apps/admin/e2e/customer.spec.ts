import { expect, test } from '@playwright/test'
import { mailLink } from './helpers'

test('customer: sign up with consent, confirm by email link, sign in, see the account, sign out', async ({ page }) => {
  const email = `e2e.customer.${Date.now()}@example.test`
  await page.goto('/my/signup')
  await expect(page.locator('html')).toHaveAttribute('dir', 'rtl')
  await page.locator('input[name="email"]').fill(email)
  await page.locator('input[name="password"]').fill('a customer passphrase')
  await page.locator('input[name="password2"]').fill('a customer passphrase')
  const submit = page.getByRole('button', { name: 'ساخت حساب' })
  await expect(submit).toBeDisabled() // consents first
  await page.locator('input[name="terms"]').check()
  await page.locator('input[name="privacy"]').check()
  await submit.click()
  await expect(page.getByText('صندوق ایمیل', { exact: false })).toBeVisible()

  // Before confirming, sign-in offers a resend.
  await page.goto('/my/login')
  await page.locator('input[name="email"]').fill(email)
  await page.locator('input[name="password"]').fill('a customer passphrase')
  await page.getByRole('button', { name: 'ورود' }).first().click()
  await expect(page.getByText('ایمیل شما هنوز تأیید نشده است.')).toBeVisible()

  const link = await mailLink(email, '/my/verify')
  await page.goto('/my/verify' + link.slice(link.indexOf('#')))
  await expect(page.getByText('ایمیل شما تأیید شد.')).toBeVisible()
  await expect(page).not.toHaveURL(/#t=/)

  await page.goto('/my/login')
  await page.locator('input[name="email"]').fill(email)
  await page.locator('input[name="password"]').fill('a customer passphrase')
  await page.getByRole('button', { name: 'ورود' }).first().click()
  await expect(page).toHaveURL(/\/my$/)
  await expect(page.getByText('مجوز فعالی ندارید')).toBeVisible()
  await expect(page.getByText('همین نشست', { exact: false })).toBeVisible()
  await expect(page.getByText('هنوز خریدی ثبت نشده است.', { exact: false })).toBeVisible()
  await page.getByRole('button', { name: 'خروج' }).first().click()
  await expect(page).toHaveURL(/\/my\/login$/)
})

test('public legal pages say they are drafts', async ({ page }) => {
  await page.goto('/terms')
  await expect(page.getByRole('heading', { name: 'شرایط استفاده' })).toBeVisible()
  await expect(page.getByText('پیش‌نویس', { exact: false })).toBeVisible()
})
