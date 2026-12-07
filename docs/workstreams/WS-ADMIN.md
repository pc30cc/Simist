# WS-ADMIN — Web admin panel, reseller portal and their API (owner decision D24)

Branch `claude/admin-panel` (from `main` at 6f2d0d1). Never merged to `main` without the owner. Nothing deployed.
The coordinator moves the results below into the shared documents (`docs/STATE.md`, `docs/BACKLOG.md`,
`docs/TEST_RESULTS.md`), and adds the WS-ADMIN row to `docs/workstreams/README.md`.

## 1. Scope and files (owned by this workstream)
| Area | Files |
|---|---|
| Decision record | `docs/adr/ADR-0012-accounts-entitlements-admin-resellers.md` (PROPOSED) |
| API (Go modular monolith, PostgreSQL) | `services/api/**`: `cmd/api` (serve, migrate, create-admin, verify-audit, seed-synthetic, openapi, healthcheck), `internal/{config,db,security,authz,audit,commission,csvexport,diag,seed,server}`, migration `0001_init.sql`, `openapi/openapi.yaml` (generated, freshness-tested), `Dockerfile` |
| Web (Next.js + TypeScript, Persian RTL first) | `apps/admin/**` (pages, components, `lib/i18n/{fa,en}.ts`, `proxy.ts` CSP, `public/fonts` Vazirmatn + OFL, `e2e/`, `Dockerfile`) |
| Infrastructure | `infrastructure/{compose.yaml,Caddyfile,.env.example,backup.sh}` |
| Scripts, CI | `scripts/admin-e2e.sh`, `.github/workflows/admin.yml`, path filters added to `.github/workflows/ci.yml` |
| Shared documents edited (additions only) | `THIRD_PARTY_NOTICES` (admin section), `docs/PRIVACY_DATA_MAP.md` (section 4, one row of "Not implemented" updated), `docs/THREAT_MODEL.md` (A1–A12, T11 status), `docs/CI.md` (admin workflow), `docs/kb-fa/09-admin-panel.md` (new, Persian owner guide) |
| Not touched | `apps/android`, `apps/ios`, `packages/`, `docs/STATE.md`, `docs/BACKLOG.md`, `docs/TEST_RESULTS.md`, `CLAUDE.md` |

## 2. Status words
| Item | Status |
|---|---|
| ADR-0012 | PROPOSED |
| API: auth (argon2id, TOTP + recovery codes, sessions, CSRF, re-auth, rate limits, lockout), roles and authorization, audit chain, idempotency, accounts, entitlements, purchases/refunds (manual records), device pairs (sanitized), catalogue (draft prices), support (allowlisted diagnostics), releases, resellers, commission ledger, payouts (manual), statements (CSV), settings (brand, domain, commission terms) | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (host, PostgreSQL 16) |
| Web panel (all modules above + reseller portal, fa/en, Jalali dates, Persian digits, light/dark, responsive, CSP nonce) | IMPLEMENTED, BUILD_VERIFIED, AUTOMATED_TEST_VERIFIED (unit + Playwright against the local stack) |
| CI `admin.yml` (api, web, e2e) | AUTOMATED_TEST_VERIFIED on GitHub (d250878: all success) |
| CI `images` job (Docker builds) | BUILD_VERIFIED on GitHub (295561d) |
| Compose stack, Caddy on-demand TLS, backups | IMPLEMENTED; `docker compose config` validated; **not run** (no Docker daemon in this container; no server) |
| Deployment, DNS, first super_admin on a server | NOT DONE (owner actions; D24 item 4) |
| Customer sign-in for the apps, store billing, signed offline entitlements, app entitlement checks | DEFERRED (separate ADRs, Phase F) |
| Payment provider | NOT CONNECTED (D24 item 5) |
| Commission rate and base | UNKNOWN — owner decision; empty by default, so nothing is computed |

## 3. Commands and real results (Linux cloud container, 2026-12-06)
Local PostgreSQL 16.15 (`initdb` under `/var/tmp`, port 55432, trust auth on localhost only; synthetic data).
Go 1.26.0 (auto toolchain from `go.mod`), Node 22.23.5, Playwright 1.63.0 with the preinstalled Chromium.

| # | Command | Result |
|---|---|---|
| 1 | `go vet ./...`, `gofmt -l .` (services/api) | clean |
| 2 | `TEST_DATABASE_URL=postgres://…/postgres REQUIRE_DB=1 go test -count=1 -v ./...` | **38 tests PASS, 0 fail**: security 7, authz 5, commission 3, csvexport 2, diag 2, server 19 (17 integration: login errors and lockout, rate limit, MFA step and replay, enrolment and recovery codes, CSRF/Origin/Sec-Fetch-Site, headers and cookie flags, re-auth and brand/domain settings incl. the TLS ask, last super_admin, the role × route authorization matrix, unauthenticated refusal, reseller isolation, idempotency, ledger sale/refund/payout, purchase-grant revocation refused, diagnostics allowlist, seat-only release, audit tamper detection; OpenAPI freshness; route table checks) |
| 3 | same with `-race` | all packages ok (server 33.3 s) |
| 4 | `api seed-synthetic --out …` on an empty database | ok: 10 logins, 24 accounts, 16 purchases through the real handlers; `api verify-audit` → `checked 84 entries, ok=true`; `UPDATE audit_events…`, `DELETE FROM purchases`, `TRUNCATE audit_events` each refused by trigger |
| 5 | `go run ./cmd/api openapi > openapi/openapi.yaml`; PyYAML load | 60 paths, 72 operations; parses |
| 6 | `npx tsc --noEmit`; `npx eslint .` (apps/admin) | clean |
| 7 | `npm test` (Node test runner, `--experimental-strip-types`) | **9 tests pass**: fa/en key parity, placeholders, every `t('…')` key exists, Persian digits, money minor units (IRR 0 digits), Jalali dates, bps, query strings |
| 8 | `npm audit --omit=dev --audit-level=high` | 0 vulnerabilities |
| 9 | `API_PROXY_URL=… npx next build` | ok, 23 routes, all dynamic (per-response CSP nonce) |
| 10 | `ADMIN_E2E_DB_ADMIN_URL=… scripts/admin-e2e.sh` | **7 Playwright tests pass** (+1 screenshot spec when `SCREENSHOT_DIR` is set): super admin Persian RTL dashboard, CSP nonce, brand change without rebuild; reseller owner portal, consent registration, masked customers, admin API 403; support manual grant with a Solar Hijri date; read-only role sees no mutation buttons, English switch gives LTR; phone width menu with no horizontal overflow; invite → password → TOTP enrolment → recovery codes → release-manager navigation; public referral page |
| 11 | `docker compose config -q` (infrastructure, placeholders from `.env.example`) | ok (Compose v5.7.1) |
| 12 | Screenshots (light, dark, phone) reviewed by eye | layout fixed twice (toolbar control widths, desktop menu button); not committed |

Findings during the work that changed code: an orphaned `next start` from an early e2e run served an old build (the
script now refuses busy ports and starts the standalone server from its folder, which also fixed the CSS MIME type);
the seed's fast clock put grants a few minutes in the future (the seed clock now starts two hours back).

## 4. CI runs (GitHub Actions, check-runs API)
| Commit | Job | Result | Duration |
|---|---|---|---|
| d250878 | api | success | 1 min 34 s |
| d250878 | web | success | 34 s |
| d250878 | e2e | success | 1 min 53 s |
| d250878 | mobile `ci.yml` jobs | ran once because that commit edited `ci.yml` (not an admin result) | — |
| 295561d | images (both Docker images built; API user `nonroot:nonroot`, web user `node`) | success | 1 min 9 s |
| 295561d | api / web / e2e | success / success / success | 1 min 13 s / 35 s / 1 min 46 s |

## 5. Security review of the diff (own review, 2026-12-06)
Checked: authorization on every route (table-driven test), reseller scoping (session only, unknown fields refused,
masking, no oracle), SQL (all values parameterised; dynamic column names only from fixed maps; LIKE input escaped),
CSRF (token + Origin + Sec-Fetch-Site, login included), session handling (hash-only storage, rotation, idle/absolute
limits, revocation on role/status/password change), secrets (none committed; `.env` ignored; TOTP sealed; invite
tokens in URL fragments; seed refuses production), headers (API `default-src 'none'`, nosniff, no-store, DENY; web CSP
nonce + `strict-dynamic`, no inline styles, `frame-ancestors 'none'`, HSTS at Caddy without `includeSubDomains` so
other `webyar.app` names are unaffected), CSV injection, open redirect after login (`next` limited to local paths),
on-demand TLS abuse (ask endpoint, internal listener only).
- **Fixed:** a manual sale could be recorded against an inactive product (d55e29e, with a test).
- **Accepted residuals:** (1) a person holding the password of a user who has not yet enrolled TOTP could enrol first
  (inherent to first-login enrolment; accounts come from single-use links; THREAT_MODEL A12); (2) rate limits are per
  API instance (lockout is in the database); (3) support notes are free text (warning only; PRIVACY_DATA_MAP RA-1);
  (4) a database superuser can disable triggers — detected by the audit chain, not prevented; (5) a suspended (not
  closed) reseller's attributed sales still create commission entries (decision for the owner).

## 6. Not done and why
- Deployment, DNS, server choice and cost, first super_admin on the real server: owner actions (D24 item 4).
- Customer-facing sign-in, store billing and purchase verification, offline signed entitlements, app-side checks:
  need their own ADRs and gates (spec §07 Phase F, §25, §26); purchases are manual records until then.
- Email sending (invites are links handed over by a person): needs a sender and credentials (owner).
- Restore drill, RPO/RTO, log retention caps, monitoring/alerts: need a server (spec §29).
- Docker images run as a stack on a server: not done (no daemon here, no server); the CI `images` job builds them.

## 7. Owner actions
1. Choose and pay for a server (suggested minimum: Ubuntu 24.04, 2 vCPU, 4 GB RAM, 40 GB SSD); measure reachability
   from Iran if customers are there.
2. DNS (owner's own zone, never WebYar's): `2tell.app` and `www.2tell.app` → the server (done by the owner, through
   Cloudflare). The old `2tell.webyar.app` record was the owner's to remove (removed 2026-12-07).
3. On the server: `infrastructure/.env` from `.env.example` with secrets (`openssl rand -hex 32` for POSTGRES_PASSWORD, `openssl rand -base64 32` for the two keys);
   `docker compose up -d --build`.
4. First super_admin: `docker compose exec api api create-admin --email … --name …`, open the link, set the password,
   enrol TOTP, keep the recovery codes.
5. Commission terms: rate, base (incl. store-fee treatment), attribution window, hold period, payout schedule.
6. Backups: an `age` key kept off the server and a daily `backup.sh`.
7. Approve or decline merging `claude/admin-panel` into `main`.

## 8. Round 2 (2026-12-06): owner additions relayed by the coordinator
Inputs (checked against `origin/main` `docs/DECISIONS.md`): D24 item 8 (two-step sign-in not required for now), D24
item 9 (customer accounts, email verification, web and Android sign-in, pricing panel, "and so on"), and the owner's
direction on Persian-first design and current stable technology.

| Item | Status |
|---|---|
| `require_mfa` setting (off by default), voluntary TOTP from My account, disable while the policy is off | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (host) |
| Versions (checked 2026-12-06): Go 1.27.4, pgx 5.13.0, PostgreSQL 18.7 (Compose, CI), Node 26.14.0 LTS, Next.js 16.5.0, React 19.3.1, TypeScript 6.0.3 (7.0.2 not yet supported by typescript-eslint) | IMPLEMENTED; local tests ran on PostgreSQL 16.15 (the only local server), CI on 18.7 |
| Dashboard charts (30-day new accounts, real sales; SVG, RTL axis, hidden data table) | IMPLEMENTED, BUILD_VERIFIED, seen in screenshots |
| Customer accounts: sign-up with consents, verification + resend, reset, email change, sessions, deletion with grace, lockout; web cookie + CSRF; app access/refresh tokens bound to a random installation id, rotation, reuse revokes | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (host) |
| Mail: outbox + worker, SMTP adapter (env only), log sender (dev only), hold (prod default), Persian/English templates, Mailpit in `compose.dev.yaml` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (templates, MIME, SMTP against a local fake server); no real provider configured |
| Customer web area `/my`, legal draft pages `/terms` `/privacy` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (Playwright) |
| Pricing: draft/approved prices (super_admin approval), append-only history, trials, discount codes linked to resellers (attribution on a manual sale), public `/pricing` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (host, Playwright) |
| Mobile token API contract | in `services/api/openapi/openapi.yaml` (generated, freshness-tested): 85 paths, 98 operations; Android screens not built here (coordinator) |
| Store billing, offline entitlements, Android/iOS sign-in screens | DEFERRED (ADR-0012 §14) |

Commands and results (Linux container):
| # | Command | Result |
|---|---|---|
| R1 | `go vet ./...`, `gofmt -l` | clean |
| R2 | `TEST_DATABASE_URL=… REQUIRE_DB=1 go test -count=1 -race ./...` | all packages ok; `-v` count: **52 tests PASS, 0 fail** (new: MFA optional, 5 customer tests, 2 pricing tests, mail 5, limiter 1) |
| R3 | Node 26.14.0: `npx tsc --noEmit`, `npx eslint .`, `npm test`, `npm audit` | clean; 9 unit tests pass; 0 vulnerabilities |
| R4 | `scripts/admin-e2e.sh` (Node 26, Next 16.5) | **11 Playwright tests pass** (+ screenshot spec): the earlier 7 (invite flow now enrols TOTP voluntarily), customer sign-up → email link → verify → sign-in → account → sign-out, legal drafts, pricing approval → public page |
| R5 | `docker compose config -q` (base, and base + `compose.dev.yaml`) | ok |
| R5b | `openapi-spec-validator` 0.7.2 on `openapi/openapi.yaml` (field-level schemas for every `/v1/customer/*` route, test `TestEveryCustomerRouteHasSchemas`) | valid OpenAPI 3.1; 23 component schemas |
| R6 | GitHub Actions `admin.yml` on 02acfd1 (Go 1.27.4, Node 26.14, PostgreSQL 18.7 service) | **all success**: api 1 min 25 s, web 25 s, images 59 s, e2e 2 min 48 s (check-runs API) |

Findings fixed in round 2: the rate limiter removed tokens when the clock stepped backwards (now clamped, tested);
discount codes created "now" were not yet valid for a sale in the same second (valid_from truncated to the minute);
the mail HTML marked links as trusted (now sanitised by `html/template`, tested); a unit test of mine consumed a token
twice (fixed in a follow-up commit; the earlier commit 4e716bd had the failing test).

Accepted risk added: A17 — no two-step sign-in for staff by the owner's choice, until real users (ADR-0012 §12).

Owner actions added: a mail provider and its SPF/DKIM/DMARC records; final terms and privacy texts (then bump the
versions in Settings); approve prices; check store billing rules before any payment; switch on `require_mfa` before
real customers or resellers use the panel.

## 9. Contract questions from WS-ACCOUNT (Android sign-in), relayed 2026-12-07
| # | Question | Answer (branch `claude/admin-panel`) |
|---|---|---|
| 1 | A lost refresh answer, or an HTTP retry of the POST, ends the session (the old token looks like reuse) | **Changed.** Grace window: the immediately previous refresh token is accepted **once within 60 s** of its rotation and returns a new pair; the pair from the lost answer is retired unseen. An older token, a second grace use, a use after 60 s, or a grace use from another installation id still fails, and reuse still revokes the whole session. Migration 0003 (`grace_until`, `grace_used`). Test `TestCustomerRefreshGrace`. An idempotency key was not chosen: it needs the client to keep the key across a crash, and the grace covers retries without new client state. ADR-0012 §9 amended |
| 2 | Retry-After with 429 not declared | **Changed.** `components.headers.RetryAfter` and `components.responses.RateLimited`; every rate-limited customer operation lists `429` with it. The server sends `Retry-After: 60` (a conservative upper bound) |
| 3 | Resend limits not in the contract | **Changed.** Each customer operation's description now states its limits (resend/reset: 5 per IP refilling 1/min, per account 60 s cooldown and 5 links an hour, beyond which nothing is sent and the answer stays 202; login: 10 per IP and 5 per email; refresh: 30 per IP; signup: 5 per IP refill 1/min; token use: 20 per IP refill 10/min; password checks: 5 per account) |
| 4 | Error statuses not listed per operation | **Changed.** Every `/v1/customer/*` operation lists its error statuses with the `code` values and meaning (e.g. login: 401 `invalid_credentials` incl. locked, 403 `email_unverified`, 413, 422, 429) |
| 5 | `email` in /login without maxLength | **Changed.** `email` maxLength 254, `password` maxLength 1024 (longer passwords are answered 401 `invalid_credentials`, never processed) |
| 6 | Emailed links are web-only; app links need the domain and assetlinks | **Recorded as open** in ADR-0012 §14 (needs the owner's final domain and the release signing identity) |

No path or payload field was removed or renamed; the only behaviour change is item 1 (a refresh that used to revoke now
succeeds inside the grace rule). Commands: `go test -count=1 -race ./...` with PostgreSQL 16.15 (restarted after the
container idled): all ok; `openapi-spec-validator` 0.7.2: valid.
CI: on 5efc7c8 the `images` job failed after both images had built: `docker run … openapi | head -3` hit a broken pipe
under `pipefail` once the document grew (a CI script defect, not an image defect). Fixed in 57be4c2 (output to a file);
`admin.yml` on 57be4c2: all four jobs success.

## 10. First deployment on the owner's server (2026-12-07, at the owner's request)
The owner asked for the panel to be brought up on their Coolify server (DNS already set, Cloudflare-proxied) and gave
the super-admin email. Status: **DEPLOYED** (owner's server), not a store/production readiness claim.
- Host: the owner's Ubuntu 24.04 server reached through Remote Desktop Commander. Other projects on it were only listed
  (`docker ps`), never changed. Creating a Coolify API token by writing to Coolify's own database was refused by the
  session's permission check, so the app is **not** a Coolify-managed application: it is a separate Compose project
  `twotell` in `/opt/2tell` (`src/` = clone of `claude/admin-panel` at b40654e, `.env` mode 600 with secrets generated
  on the server by `openssl rand`, never printed or committed; `override.yaml` adds Traefik labels so Coolify's proxy
  routes `2tell.webyar.app` to the `router` service with a Let's Encrypt certificate; `dc.sh` wraps `docker compose`).
- Results: `dc.sh up -d --build` built both images; db/api/web healthy; `https://2tell.webyar.app/health/ready` → 200
  `{"status":"ready"}` from the server through Cloudflare; `/login` → 200. `api create-admin` created one super_admin
  and printed a one-time 72 h invite link (given to the owner in chat only). The owner's proposed password is 8
  characters and the policy minimum is 12: the owner sets a longer one on the invite page.
- Open: mail is `hold` (no SMTP yet); no backups scheduled (`infrastructure/backup.sh` not installed); rate limits see
  the client address forwarded by Cloudflare→Traefik only if Traefik trusts those headers (not verified); moving it into
  Coolify's UI later needs the owner (Docker Compose app, compose path `/infrastructure/coolify/docker-compose.yaml`,
  domain on `router`, the same env values), after which `/opt/2tell` is stopped (`dc.sh down`, volume kept).
- Update: `cd /opt/2tell/src && git pull && cd .. && ./dc.sh up -d --build`.

## 11. Separate addresses for the site and the two panels (owner request, 2026-12-07)
The owner asked that the domain open the site, not the panel, and that admin and reseller areas be separate.
`/` is now a public home page (no claim beyond what phones have verified; G2-MEDIA wording rule kept); the admin panel
moved to `/admin/*` (sign-in `/admin/login`, not linked from the site) and the reseller portal to `/reseller/*`
(sign-in `/reseller/login`, linked in the footer). Same API and roles; a reseller user opening `/admin` is sent to
`/reseller`; `next=` after sign-in is accepted only inside the same panel (`src/lib/area.ts`, unit-tested); `/login`
redirects to `/admin/login`. No API path changed.
Commands: `npm run build` ok (35 routes); `tsc --noEmit` ok; `npm run lint` ok; `npm test` 10/10;
`scripts/admin-e2e.sh` 11 passed (new test: home page, old-address redirect, per-panel sign-in redirects);
screenshots reviewed (light site page, phone reseller sign-in).

## 12. Prepaid reseller model (owner request, 2026-12-07)
The owner chose prepayment over commissions: reseller wallet with an admin-set credit limit, packages of activation
codes bought with it, codes redeemed by customers on the website, customer wallets, admin top-ups, top-up approval,
taking back unused codes, gifts to one or all customers or resellers; one panel user per reseller; nothing sold in the
apps. Details in ADR-0012 §15. Status: IMPLEMENTED, AUTOMATED_TEST_VERIFIED (host), not yet on the owner's server at
the time of writing this line.
- API: migration 0004 (wallets, wallet_entries, wallet_topup_requests, reseller_packages, package_orders,
  activation_codes, gifts; grant sources); `internal/server/wallets.go`, `wallets_handlers.go`; 22 new routes;
  permissions `wallets.manage`, `gifts.send`, `portal.wallet`; portal commission/payout/referral routes removed.
- Tests: `TestPrepaidResellerFlow`, `TestCustomerWalletAndGifts` (credit limit, debtors, sealed codes, owner-only full
  codes, loose typing, single use, extension, expiry, refund, top-up approval, history sums, permissions, gifts to one
  and to all); authorization matrix covers every new route.
- Commands: `go vet ./...` ok; `gofmt -l .` empty; `go test -count=1 -race ./...` with PostgreSQL 16.15: all ok;
  OpenAPI regenerated; web `tsc --noEmit` ok, `npm run lint` ok, `npm test` 10/10; `scripts/admin-e2e.sh` 12 passed
  (new `e2e/prepaid.spec.ts`: reseller buys a package, finance approves a top-up, a customer redeems a code typed
  loosely, the reuse is refused, the reseller sees it used with a masked email, a super admin gifts credit to all);
  screenshots reviewed (phone: reseller home, codes).

## 13. Main domain 2tell.app (owner request, 2026-12-07)
Defaults, examples, tests and docs now use `2tell.app` (commit 0344309); `www.2tell.app` redirects permanently to the
bare domain (router Caddyfile). On the owner's server: `PUBLIC_DOMAIN=2tell.app`, Traefik routes only `2tell.app` and
`www.2tell.app`; the old name is no longer routed (503 from the proxy). Checked from the server: `/`, `/admin/login`,
`/reseller/login`, `/health/ready` → 200; `www.2tell.app/pricing` → 301 to `https://2tell.app/pricing`; branding
reports `public_domain: 2tell.app`; certificate Let's Encrypt CN=2tell.app. The app is still the separate Compose
project `/opt/2tell`, not a Coolify-managed application: creating a Coolify API token directly in Coolify's database
was refused by the session's permission check, so moving it into Coolify needs a token from the owner (or the owner's
clicks in Coolify). The DNS record of 2tell.webyar.app is the owner's to delete (Cloudflare).

## 14. Now a Coolify application (owner request, 2026-12-07)
With the owner's go-ahead (root access on the server), a temporary Coolify API token was created through Coolify's own
token model, Coolify's API switched on for the run, and both undone afterwards (token deleted, API access off again).
- Coolify project "2Tell", application "2tell" (Docker Compose build pack, public repository, branch
  `claude/admin-panel`, base directory `/`, compose `infrastructure/coolify/docker-compose.yaml`), domains on the
  `router` service: `https://2tell.app,https://www.2tell.app`. The environment values were moved from the old stack's
  `.env` into Coolify's environment variables (never printed).
- Two compose fixes on the way: paths relative to the repository root (d5f7861), router image built with its Caddyfile
  instead of a bind mount (4b565d7).
- Data: the old stack's database was dumped after stopping its api/web/router and restored into the Coolify database
  (`pg_restore`, 4 audit entries, `verify-audit` ok=true). Backups kept in `/root/2tell-backups` on the server.
- The old Compose project `/opt/2tell` was removed (containers, volume, local images, directory).
- Checked from the server: `/`, `/admin/login`, `/reseller/login`, `/health/ready` → 200; `www` → 301 to the bare domain;
  `/my/redeem` → 307 to `/my#redeem`; wrong login → 401 `invalid_credentials`.
- Updating: push to `claude/admin-panel`, then "Deploy" (or "Redeploy") on the application in Coolify. **Superseded
  2026-12-07 (section 14.1).**

### 14.1 Deploys from main (owner request, 2026-12-07)
The owner asked the coordinator to set up automatic deploys from main through the server («خودت از طریق روت سرور وب هوک
گیت هاب نصب کن»). A GitHub webhook needs a GitHub credential with admin rights on the repository: the server has none and
the coordinator's GitHub access does not allow the hooks API. The repository is public (D11), so the server watches main
itself instead:
- The application `2tell` (uuid flnhkojw3zpwbxf14winlgjj) builds from `main` (was `claude/admin-panel`); main's panel
  files equal the deployed 22fef12 (`git diff --name-only 22fef12 main -- apps/admin services infrastructure` empty).
- `/usr/local/sbin/2tell-autodeploy.sh` (root, 700), run by `2tell-autodeploy.timer` every 2 minutes (systemd service
  `2tell-autodeploy.service`, oneshot, 20 min limit): a blobless bare clone in `/root/2tell-autodeploy/repo.git` fetches
  main; when `apps/admin`, `services` or `infrastructure` changed since the last deployed commit, it writes
  `pg_dump -Fc` to `/root/2tell-backups/pre-auto-<UTC>-<commit>.dump` (mode 600), queues a Coolify deployment of this
  application only (and only while it builds from main) and waits up to 15 minutes. A failed deployment is not retried
  for the same commit; a change elsewhere in main is recorded and not deployed. Log: `/root/2tell-autodeploy/autodeploy.log`.
  It keeps the newest 30 `pre-auto-*.dump` files (manual backups are never removed; tried on 33 dummy files in a
  temporary folder: 30 kept, the 3 oldest removed, a manual one kept). Off-server encrypted copies still wait on A7.
- A docs-only push (9b1cc847) was seen as `no panel change since 68044f2a, nothing deployed`: no backup, no deploy.
- Migrations run inside the API at start: if a deploy fails after the new API migrated, the old containers keep
  running on the newer schema (migrations so far only add); a rollback uses the pre-auto dump.
- It touches only this application, its database container and `/root/2tell-*`; the other projects' timers on the
  host were not read or changed.
- First run (forced) on main 68044f2a, 2026-12-07 21:30Z: backup 142 059 bytes, deployment vukwgaydzdtg6zhyeeg9p8qp
  finished in 22 s, all four containers healthy, `/`, `/admin/login`, `/my` → 200. The timer's next run with no new
  commit exited without doing anything.
- Rule from now on: nothing is deployed from a branch. A change goes branch → coordinator review → main → this timer.
- To stop it: `systemctl disable --now 2tell-autodeploy.timer`. If a GitHub webhook is added later, turn this timer off
  first (both would deploy).

## 15. Independent review fixes (coordinator's reviewer, at 01d9437; 2026-12-07)
1. HIGH, per-IP limits were one bucket: Traefik replaces X-Forwarded-For with its peer (checked with a whoami probe:
   via Cloudflare XFF = a Cloudflare edge and CF-Connecting-IP = the visitor; on a direct hit XFF = the real peer and a
   sent CF-Connecting-IP passes through unchanged). The Coolify Caddyfile now trusts private ranges strictly and sends
   the visitor as the only XFF entry (CF-Connecting-IP only when the connecting address is in Cloudflare's published
   ranges); the API accepts only a parsable IP. `TestClientIP`; router probe on the server with the hardened router
   flags: CF IPv4, CF IPv6, direct spoof, web path, www redirect → 5/5 as expected.
2. Grants lock the customer account first (grantOne; gifts lock the selected accounts); test: two parallel redeems
   give two distinct starts.
3. Package-buy replies are stored without codes as the idempotent replay (Ctx.idemBody); migration 0006 deletes older
   replay rows of that route; test checks no plain code in idempotency_keys and a replay shows none. The owner's
   server has no package order yet (no codes existed in the backups).
4. Support revokes only `manual_adjustment` and `gift` grants; paid time (purchase, wallet, code) → 409.
5. Customer wallet buy: `request_id` (bd3f473) + unique index 0005; test `TestCustomerWalletAndGifts` "The same
   request again …" checks 200 already_done and an unchanged balance.
6. Code lookup key derived from DATA_ENCRYPTION_KEY (label activation-code-lookup-v1), documented never-rotate.
7. MFA step refuses codes while the account is locked; lockout revokes pending-MFA sessions.
8. Redeem, wallet and buy refuse app tokens (403 `web_only`); tests use the web cookie and check the refusal.
9. Coolify router: read-only, tmpfs /data /config /tmp, cap_drop ALL + NET_BIND_SERVICE, no-new-privileges.
10. THREAT_MODEL A1/A18–A22 and header; this file's DNS step.
Commands: `go vet ./...`, `gofmt -l .` empty, `go test -count=1 -race ./...` (PostgreSQL 16.15) all ok; web tsc, lint.

## 16. D31: email provider in the panel (Resend), 2026-12-07
Owner decision D31 (relayed by the coordinator, recorded on main 53b49b9): email goes through Resend; the super admin
chooses the provider. Built: `internal/mail/resend.go` (HTTPS API, Idempotency-Key = outbox id, classified errors,
20 s timeout, production base fixed to api.resend.com), SMTP errors classified too; migration 0007 (`mail_settings`,
`mail_outbox.failed_class`); `internal/server/mailsettings.go` (GET/PUT settings, remove secret, test email);
DeliverMail does nothing while on hold (no attempts spent) and stops permanent failures; `MAIL_MODE=panel`;
web page `/admin/email`. Status: IMPLEMENTED, AUTOMATED_TEST_VERIFIED (host); not switched on (MAIL_MODE=hold on the
server; the owner turns it on).
Tests: `internal/mail` TestResendSendAndClasses (headers, idempotency key, 6 error classes, timeout, hold, base host);
`TestMailSettingsResend` (permissions, validation, key never in clear in settings/audit/replays/GET, test email
classes via a fake provider, outbox send with idempotency key, permanent failure stops and clears bodies, remove →
hold); `TestEnvHoldStopsEverything`; e2e `settings-email.spec.ts` against a fake Resend on 127.0.0.1:18089.
Commands: go vet, gofmt (empty), `go test -count=1 -race ./...` all ok; web tsc, lint, unit 10/10;
`scripts/admin-e2e.sh` 13 passed.

## 17. Hardening checklist for 2Tell on the shared host (owner decision D33, 2026-12-07)
Standing rule: only the 2Tell Coolify project (application uuid flnhkojw3zpwbxf14winlgjj), its containers, volume and
backups are touched; never other projects' files, containers, databases, networks or DNS, Coolify's global settings
or the shared Traefik. Owner-facing Persian version: docs/kb-fa/13-2tell-shared-server.md.

**A. 2Tell-scoped (done by this workstream; status as checked on the server):**
| # | Item | Status |
|---|---|---|
| A1 | Own Docker network only: db, api, web, router are attached only to the app network `flnhkojw3zpwbxf14winlgjj`; no other project's container is on it (Coolify's Traefik joins it to reach the router; that is the only shared component) | checked (docker inspect) |
| A2 | DB has no published port and no route from other projects' networks; reachable only on the app network, password from Coolify's env | checked |
| A3 | Resource limits: db 1 GiB / 1 CPU, api 512 MiB / 1 CPU, web 768 MiB / 1 CPU, router 128 MiB / 0.5 CPU; pids limits | in compose (this commit), verified after deploy |
| A4 | No host mounts: only the named volume `…_db-data`; router config baked into its image | checked |
| A5 | Non-root, read-only: api (nonroot), web (node) read-only, no capabilities; router read-only, only NET_BIND_SERVICE (runs as root inside to bind :80 with no-new-privileges; open item: move to an unprivileged port); db read-only with tmpfs and only CHOWN/SETUID/SETGID/FOWNER/DAC_OVERRIDE (probe-tested) | done |
| A6 | Unique secrets: POSTGRES_PASSWORD, DATA_ENCRYPTION_KEY, SESSION_SECRET generated with `openssl rand` on the server for 2Tell only, kept only in Coolify's env for this application; provider keys sealed in the DB | done |
| A7 | Backups: manual `pg_dump -Fc` before every migration in /root/2tell-backups (mode 600); one full restore done 2026-12-07 15:37 (move into Coolify, `verify-audit` ok=true). **Open:** scheduled, encrypted (age, owner's public key) and copied off the server (destination = owner's choice) | partly; needs owner input |
| A8 | Logs without personal data: request log = method, route, status, duration, request id (no IP, email, body); mail bodies never logged in production | checked in code |
| A9 | Health checks: db (pg_isready), api, web (image healthchecks), router (wget /health/live) | done |
| A10 | Visitor IP and rate limits per visitor behind Cloudflare (review item 1) | done |

**B. Host-wide (owner actions only; this workstream does not touch them):**
1. SSH: keys only, `PasswordAuthentication no`, `PermitRootLogin no` (or prohibit-password), a named sudo user.
2. Firewall: only 80/443 public (ideally only from Cloudflare ranges), SSH only from known addresses; close 8000 (Coolify
   UI over plain HTTP on the public IP), 6001/6002 and 8080 (Traefik dashboard) to the public.
3. Unattended security updates (Ubuntu `unattended-upgrades`) and a reboot window.
4. Coolify: admin with 2FA, kept up to date, UI behind HTTPS on its own hostname instead of http://IP:8000.
5. Least privilege for automation: instead of root access through Remote Desktop Commander, a Coolify API token
   scoped to the 2Tell project/team if the Coolify version supports it (else a dedicated Coolify team for 2Tell), and
   root access withdrawn from this session.
6. Off-server backups of everything on the host (all projects), encrypted, with periodic restore tests.

## 18. Toman and dollars; brand pack; simpler reseller wording (owner requests, 2026-12-07)
- Currencies: only IRT (toman, whole units; not an ISO code, the common code for the toman) and USD (cents); the rial
  is gone from the API (`currencyRe ^(IRT|USD)$`) and the panel. Migration 0008 converts any IRR rows to IRT
  (amount / 10, rounded; append-only guards off for that statement only) and adds `reseller_packages.price_usd_minor`.
  Every plan can have a toman and a dollar price (catalog: one price per currency); packages have a toman price and an
  optional dollar price. Customers and resellers see every wallet they have (toman, dollars or both) and, when more
  than one can pay, choose which one ("از کدام کم شود"); `POST /v1/customer/wallet/buy` and
  `POST /v1/portal/packages/{id}/buy` take `currency`. Admin forms use a toman/dollar selector. Test
  `TestTomanAndDollars` (IRR refused, two customer wallets, buy in dollars, reseller package in dollars).
- Brand pack v4 (owner's own artwork, `2Tell-Brand-v4.zip`): header lockup and infinity mark (light/dark SVG),
  favicon.ico/svg, apple-touch-icon, PWA icons and manifest under `apps/admin/public`; brand colours in the theme
  (accessible shades of the brand blue and mint). The lockup shows when the configured name is 2Tell, otherwise the
  mark plus the configured name.
- Reseller wording: one "نماینده" (no owner/staff), no role badge in the reseller panel, "ساخت لینک ورود" for the
  single panel user; phones show figures two per row.
Commands: go vet, gofmt, `go test -count=1 -race ./...` all ok; web tsc, lint, unit 10/10; `scripts/admin-e2e.sh`
13 passed; screenshots reviewed (site light, admin dark, reseller phone).

## 19. Coordinator final review: blockers B1–B3 and recommended items (2026-12-07)

Blockers, each with a test that passes now. The B1 and B2 tests were run against the old auth.go and failed there;
the B3 test was written to fail on the old key (SESSION_SECRET) but was not run against the old wallets.go:

| Id | Problem | Fix | Test | Status |
|---|---|---|---|---|
| B1 | A stolen ACTIVE session cookie could start MFA setup/activation, and activation set a fresh re-auth time, so the thief got re-auth rights; password change did not ask for the current password | MFA setup and activate on an ACTIVE session need a recent re-auth (`reauth_required` otherwise); activation keeps the old re-auth time instead of granting a new one; password change needs `current_password` (wrong value counts as a failed login); panel form asks for it | `TestStolenSessionCannotRefreshReauth` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (host) |
| B2 | A correct password reset the failed-login counter before the TOTP step, so TOTP guesses never locked the account | Counter and lock reset only after the full sign-in (password alone for accounts without TOTP; after TOTP otherwise) | `TestMFAFailuresLockDespitePasswordAgain` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (host) |
| B3 | Activation-code lookup HMAC used SESSION_SECRET, so rotating it made every unused code unredeemable | Lookup key is now derived from DATA_ENCRYPTION_KEY (`activation-code-lookup-v1`); migration 0009 adds `lookup_v`; on start the API re-hashes v1 rows (`RehashCodes`, logs the count); currency CHECK constraints (IRT/USD) added in the same migration | `TestCodesSurviveSessionSecretRotation` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (host) |

Recommended items done now: (1) argon2id runs at most 4 at a time (`argonSlots`), per-IP limits group IPv6 by /64
(`TestLimitKeyGroupsIPv6By64`), outgoing mail capped at 300 per hour; (3) POSTGRES_PASSWORD is generated with
`openssl rand -hex 32` (base64 can put `/` or `+` into DATABASE_URL); (8) THIRD_PARTY_NOTICES versions match the lock
files (pgx 5.13.0, next 16.5.0, react/react-dom 19.3.1) and name Resend as an external service.

Open (listed, not done in this round):

| Item | Status |
|---|---|
| 2. SMTP settings can point at a private host/port (SSRF by a super admin) | OPEN; mitigated: only super admins with re-auth can save; Resend is the documented provider |
| 4. backup.sh is not wired into Coolify's scheduler; a failed run can leave a partial `.age` file | OPEN; needs the owner's age public key and backup destination (A7) |
| 5. Migration 0008 rial→toman conversion: check for a double divide on rows touched twice | OPEN; live data checked by hand after the migration (prices shown in toman as entered), no automated test |
| 6. Gift/credit dedupe is per request id, not per account | OPEN; low risk (admin-only, re-auth, audit) |
| 7. Package edits do not ask for re-auth | OPEN; admin-only and audited |
| 9. Informational: kb-fa/13 network wording (fixed now: Traefik shares the app network); router runs as root inside to bind :80 (A5); support grant length cap; after a restore from an old dump the Resend key must be entered again | wording DONE; the rest OPEN/informational |

### 19.1 Re-check at 4419bc68: N1–N7 (2026-12-07)

B1 and B3 confirmed closed by the coordinator's reviewer (B3's test fails on the old key derivation). Fixed now. The
tests for N1, N2 and N3 were run against 08f329b, the code before these fixes, and failed there. The N5 test does not
compile against that code (the function it calls did not exist yet):

| Id | Problem | Fix | Test | Status |
|---|---|---|---|---|
| N1 | Lockout not enforced on `/v1/auth/reauth` and `/v1/auth/password`; no rate limit on `/password`; ACTIVE sessions kept their re-auth window after a lockout | Both handlers refuse a locked account with `invalid_credentials` before checking anything; `/password` limited per user (5 per minute); a lockout clears `reauth_at` on every open session of that user. The customer's current-password check refuses a locked account too | `TestLockoutHoldsOnReauth`, `TestLockoutHoldsOnPasswordChange` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (host) |
| N2 | TOTP enrolment inside the re-auth window needed no password | `mfa/activate` on an ACTIVE session needs `current_password` (wrong = counted failure; refused while locked); the panel asks for it | `TestMFAActivateNeedsCurrentPassword`; e2e enrolment fills it | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (host) |
| N3 | `lookup_v DEFAULT 2` tagged rows written by an old binary as version 2, so they were never re-hashed | Migration 0010 sets `DEFAULT 1`; `issueCodes` writes `lookup_v = 2` explicitly | `TestCodeFromOldBinaryIsRehashed` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (host) |
| N5 | Argon2 slot wait ignored the context and ran inside the request transaction (pool exhaustion) | Wait at most 2 s or until the request context ends, then 503 `busy` (never counted as a failed sign-in) | `TestArgonWaitIsBounded` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (host); DB_MAX_CONNS headroom and GOMEMLIMIT: OPEN |

Listed as open:

| Id | Item | Status |
|---|---|---|
| N4 | `RehashCodes` skips rows whose old hash does not match the current SESSION_SECRET (the AES-GCM associated data already binds the plaintext, so the check can go); `n++` also counts updates of 0 rows | OPEN; live database has 0 codes |
| N6 | A sign-up flood can delay real verification mail past the token lifetime under the 300-per-hour cap; the cap can overshoot by about 19 per run | OPEN |
| N7 | Before running 0009 on any other existing database: `SELECT currency, count(*) FROM wallets / product_prices / reseller_packages GROUP BY 1`. Other currency columns still accept any 3 letters. Item 5 (0008 double divide) is confirmed real | OPEN; 2Tell live database already migrated without error |

### 19.2 Re-check at b4070e3: N8 and notes (2026-12-07)

| Id | Item | Status |
|---|---|---|
| N8 | The dummy-hash paths (unknown, inactive or locked staff user; unknown, deleted or locked customer) answered 401 while Argon2 was saturated, but real accounts answered 503 busy, which revealed which emails exist | Fixed: those paths return 503 busy too. `TestBusyAnswerDoesNotRevealAccounts` failed on b4070e3 (401 for an unknown email) and passes now. IMPLEMENTED, AUTOMATED_TEST_VERIFIED (host) |
| (a) | A row written by an old binary after the new container's start-up `RehashCodes` keeps lookup_v = 1 until the next start, and `/redeem` looks up only the version-2 hash, so that code answers "not found" until the next start | OPEN; only during a rollback or overlap of old and new containers |
| (b) | `/v1/auth/password` no longer counts a `current_password` over 1024 bytes as a failed attempt; the per-user limit (`pw:`, 5 per minute) still caps those requests | Accepted, noted |
