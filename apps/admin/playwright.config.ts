import { defineConfig, devices } from '@playwright/test'

// Runs against a local stack started by scripts/admin-e2e.sh (API + web + PostgreSQL with synthetic data).
export default defineConfig({
  testDir: './e2e',
  timeout: 90_000,
  fullyParallel: false,
  workers: 1,
  retries: 0,
  reporter: [['list']],
  outputDir: 'e2e-results',
  use: {
    baseURL: process.env.E2E_BASE_URL ?? 'http://127.0.0.1:3000',
    trace: 'off',
    locale: 'fa-IR',
    timezoneId: 'Asia/Tehran',
  },
  projects: [{ name: 'chromium', use: { ...devices['Desktop Chrome'] } }],
})
