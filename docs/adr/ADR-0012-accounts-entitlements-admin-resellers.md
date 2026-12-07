# ADR-0012 — Accounts, entitlements, the admin panel and resellers, with the local link independent of the server

- **Status:** PROPOSED (2026-12-06, WS-ADMIN, branch `claude/admin-panel`). Built now because of owner decision D24
  (timing only; every boundary of `docs/product/ADMIN_SCOPE.md` §1–§3 and D19 item 5 stays). Not merged to `main`, not
  deployed anywhere. IMPLEMENTED and AUTOMATED_TEST_VERIFIED on a Linux host only (`docs/workstreams/WS-ADMIN.md`);
  no store, payment provider, mail sender or production secret is connected.
- **Decides:** the server-side model for customer accounts, entitlements (licences), the administrative roles of spec
  §28, the reseller (mobile shop) part of §28, the authentication of panel users and of customers (web and app,
  D24 item 9), mail, the pricing panel, the audit trail, and how configuration carries the product name and the
  public domain. It does **not** decide store billing, offline signed entitlements (spec §26) or what the apps do with
  the entitlement they read; those need their own ADRs before any payment or enforcement exists.
- **Owner additions after the first version (2026-12-06, via the coordinator; DECISIONS.md D24 items 8 and 9):**
  two-step sign-in not required for now (§3, §12); customer accounts with email verification, a web customer area and
  a token API for the apps (§9); mail (§10); a pricing panel (§11); Persian-first design and current stable versions
  (§13).

## Context
- Spec §24 (Go modular monolith, PostgreSQL, OpenAPI, versioned migrations, idempotency, identity from verified
  authentication), §26 (separate pairing identity, account identity, purchase, entitlement and device assignment),
  §28 (roles, views, mutations with actor/reason/before/after and an immutable audit, resellers with a transparent
  referral and a commission ledger PENDING → … → PAID/REVERSED, no auto-pay), §29 (Compose, Caddy, backups).
- D24: a complete, professional Persian (RTL) web panel on `2tell.app`, domain and app name changeable later;
  dealerships for mobile shops. D23: commercial quality.
- ADMIN_SCOPE §2: pairing keys, PSKs, QR contents, handshake hashes, session keys, Keystore/Keychain records, SMS,
  OTPs, contacts, call logs, call audio and phone numbers never go to a server.

## Decisions

### 1. The local link stays fully independent of the server
1. **No link material on the server.** The schema has no column that can hold a key, key fingerprint, PSK, QR
   content, handshake hash, session key, link identifier, phone number, IMEI or serial (a test checks the
   `device_pairs` columns). "Device pair" is an account-level seat record with sanitized compatibility facts only
   (OS major/minor and app version strings constrained by `CHECK` patterns, and a compatibility enum).
   **Exactly what a pair record holds** (`device_pairs`, migration 0001): `id` (a server-generated UUID with no
   meaning outside this database), `account_id`, `gateway_os` (e.g. "Android 15", pattern-checked),
   `gateway_app_version` and `companion_app_version` ("major.minor.patch", pattern-checked), `companion_os`
   (e.g. "iOS 18.2"), `compatibility` (COMPATIBLE | LIMITED | UNSUPPORTED | UNKNOWN), `assigned_at`, and, after a
   seat release, `released_at`, `released_by` (a staff user) and `release_reason`. Nothing else. **The server never
   receives or stores** pairing keys or any key material, key fingerprints or hashes, PSKs, QR contents, handshake
   hashes, session keys, Bluetooth addresses, names or UUIDs, link or peer identifiers, IMEI, serials, advertising
   ids, or phone numbers (ADMIN_SCOPE §2). A test (`TestReleasePairIsSeatOnly`) fails if a `device_pairs` column
   name suggests any of these.
   **Who creates it:** today nobody in production. No app sends pairing data and **no API endpoint creates a pair**;
   the only writer is the synthetic development seed (`api seed-synthetic`, refused in production). The admin side
   can only list pairs and record a seat release; the customer side (`/v1/customer/me`) reads the same sanitized
   facts without the id. Whether and how an app reports compatibility facts later (opt-in, the exact allowlisted
   fields, and never anything from the pairing) is a separate decision with its own ADR before any endpoint exists.
2. **The server can never open, end or authenticate a local session.** There is no endpoint, message or job that
   reaches a phone. "Release seat" records that a licence seat is free; unpairing remains a local action on the
   phones (ADMIN_SCOPE §2). The panel says so where the button is.
3. **No dependency of the link on the server.** Pairing, reconnecting, sessions, SMS and call control never wait for
   or consult this server. A future entitlement check in the apps (separate ADR, spec §26) must leave the link's
   security unchanged and must not cut an active call (§26 "Expiry/outage behavior").
4. **Not a substitute for memory wiping.** Nothing here mitigates RA-001 (the `snow` key-state residual); no server
   feature is presented as such.

### 2. Entities (logical model; `services/api/internal/db/migrations/0001_init.sql`)
`customer_accounts` (email, locale, status; no phone field), `referral_attributions` (first touch, one reseller,
window fixed at creation), `products` and `product_prices` (DRAFT only), `purchases` and `refunds` (immutable facts;
provider `manual` = recorded by finance because no provider exists), `entitlement_grants` and
`entitlement_revocations` (append-only; a manual grant is an explicit `manual_adjustment`, never an edit of paid
history; a purchase's grant ends only through a recorded full refund), `device_pairs`, `support_cases`,
`support_notes` (append-only), `support_diagnostics` (allowlisted keys only, `internal/diag`), `releases`,
`resellers`, `commission_entries` (amount columns immutable by trigger; `state` is a projection) and
`commission_events` (append-only), `payout_requests`, `staff_users`, `staff_sessions`, `staff_invites`,
`staff_recovery_codes`, `idempotency_keys`, `settings`, `audit_events`. Money is integer minor units plus an ISO 4217
code; times are UTC `timestamptz`. Append-only tables refuse UPDATE, DELETE and TRUNCATE by trigger.

### 3. Authentication of panel users
- Passwords: argon2id (`golang.org/x/crypto/argon2`, m = 64 MiB, t = 3, p = 2; PHC string; rehash on parameter
  change), length 12–128 (NIST SP 800-63B), no composition rules. No password is ever chosen by an administrator:
  new users and resets get a **single-use link** (256-bit token, SHA-256 verifier stored, 72 h) whose token sits in
  the URL **fragment**, so it never reaches a server log; the page removes it from the address bar.
- Second factor: TOTP (RFC 6238 via `github.com/pquerna/otp`, SHA-1/6 digits/30 s for authenticator compatibility).
  **Not required by default** (owner's choice, D24 item 8, against spec §28 and ADMIN_SCOPE §3; see §12): a
  super_admin setting `require_mfa` (off by default) makes it mandatory for every administrative role and
  `reseller_owner`; any user may enrol voluntarily from "My account" and is then always asked for the code, and may
  turn it off again (re-auth) while the policy is off. Steps ±1 accepted;
  a step at or below the last accepted one is refused (no replay). TOTP secrets are sealed at rest with AES-256-GCM
  (`DATA_ENCRYPTION_KEY`) bound to the user id. Ten one-time recovery codes, shown once, stored as SHA-256.
- Sessions: 256-bit random id in a host-only cookie (`__Host-panel_session`, `Secure`, `HttpOnly`,
  `SameSite=Strict`, `Path=/`); only its SHA-256 is stored; idle 30 min, absolute 12 h; a new id at sign-in and at
  every privilege step (MFA done), so a fixed id is never promoted. Role/status changes and password changes end the
  affected sessions.
- CSRF: every unsafe method needs `X-CSRF-Token` = HMAC-SHA-256(`SESSION_SECRET`, session id); additionally `Origin`
  (when sent) must equal the request host and `Sec-Fetch-Site` must not be cross-site (also protects the login form).
- Recent re-authentication (password, plus the TOTP code when the user has one, within 10 minutes) for sensitive changes: settings, staff, resellers,
  manual entitlements, sales and refunds, commission approvals, payouts, password change, seat release, release
  status.
- Abuse: generic sign-in errors with equal work for unknown emails (dummy argon2 verify); per-IP and per-email token
  buckets; 5 consecutive failures lock the account for 15 minutes (audited); a super_admin can unlock.
- **No impersonation** of any kind exists (spec §28).

### 4. Authorization
One route table (`internal/server/routes.go`) names a permission for every route; the server checks it on every
request, and the role → permission table (`internal/authz`) is the only source. Roles: `support_readonly`,
`support_license_limited` (manual grants up to 31 days, seat release, support writes), `finance` (sales, refunds,
catalogue, commissions, payouts, audit read), `release_manager`, `super_admin` (everything incl. staff and
settings), `reseller_owner`, `reseller_staff`. The last super_admin cannot be demoted or disabled. A test signs in
as every role and calls every permissioned route, expecting `forbidden` exactly when the table says so.

**Reseller isolation.** Portal routes (`/v1/portal/*`) take no reseller or account id: the reseller comes from the
session. They return masked customer emails (`c***@example.com`), attribution dates, entitlement yes/no and counts;
never account ids, purchase details beyond the commission base, or anything about other resellers. Request bodies
reject unknown fields, so an id cannot be smuggled. Registering a customer at the shop needs the visible-consent flag,
answers the same for new and existing emails (no existence oracle) and never re-attributes an existing account. A
suspended or closed reseller loses access at once.

### 5. Mutations, idempotency and audit
Every mutation carries a reason (3–500 characters) and writes an audit entry (actor id and role, action, target,
before/after, request id, client IP) in the same transaction. The audit table is append-only and hash-chained:
`hash = SHA-256(prev_hash ‖ canonical JSON(entry))`, serialised by a transaction advisory lock; `/v1/admin/audit/verify`
and `api verify-audit` recompute the chain (a test edits a row with the trigger disabled and the break is found).
Financial and entitlement mutations need an `Idempotency-Key`: the key is claimed in the same transaction as the
effect; the same key and body replays the stored response, a different body is refused (422), a concurrent duplicate
gets 409.

### 6. Resellers and commissions
- A super_admin creates a reseller and invites its owner; more users via the reseller page. Each reseller has a
  referral code (8 characters without look-alikes, rotatable; old links stop, attributions stay) and a public,
  transparent referral page `https://<domain>/r/<code>` that names the shop and the window and stores nothing (no
  tracking, no device data).
- Attribution: first touch, at account creation (referral code entered by staff, or registration at the shop with
  consent); the window is `attribution_window_days` (setting, default 30, labelled a default) fixed at attribution.
- A sale counts for commission only when the account is attributed, the sale lies in `[attributed_at,
  window_ends_at]`, the reseller is not closed, and **commission terms exist**. Rate: the reseller's own
  `commission_rate_bps` or the global setting; **both are empty by default** ("not decided by the owner"; spec §28: 20
  % was only an earlier suggestion), and then nothing is computed. The commission base text is an owner setting too.
  Amount = floor(base × rate / 10 000), integers only.
- States PENDING (hold period `commission_hold_days`, default 14) → ELIGIBLE (system job) → APPROVED (finance) →
  PAYABLE (payout approved) → PAID (finance records a manual transfer reference); REVERSED before payment. A full
  refund before a payout reverses the entry; otherwise an append-only negative `refund_adjustment` entry (APPROVED at
  once) nets against the next payout. Sandbox entries are never payable. **Nothing is ever paid automatically**: the
  system moves no money; "mark paid" records what a person did outside it. One open payout per reseller and currency.
- Statements: CSV (UTF-8 with BOM, formula-leading cells neutralised) for a date range, own only for resellers.

### 7. Brand and domain are configuration
`APP_NAME` (default `2Tell`) and `PUBLIC_DOMAIN` (default `2tell.app`) are environment defaults; a super_admin
overrides both in Settings (table `settings`, audited). The web app reads them from the API on every request (titles,
headings, invite and referral links), so a change needs no rebuild. TLS: Caddy uses on-demand certificates and asks
the API's internal listener (`/internal/tls-ask`, never routed publicly) whether a host is allowed; only the current
setting and the default are. Changing the domain = point the new DNS name at the server + change the setting.
Package ids stay placeholders until D01.

### 8. Stack
Go 1.27 (stdlib `net/http` routing, `pgx/v5`, `x/crypto`, `pquerna/otp`), PostgreSQL 18, embedded numbered migrations
with checksums and an advisory lock; OpenAPI 3.1 generated from the route table and checked for freshness by a test.
Next.js 16.5 + React 19.3 + TypeScript 6 (strict), Persian first (RTL), English second, Intl for Persian digits and the Solar Hijri
calendar, self-hosted Vazirmatn (OFL 1.1), per-response CSP nonce, no inline styles. Docker Compose with Caddy 2,
non-root read-only containers, an internal network for the database.

### 9. Customer accounts (D24 item 9)
- Separate from staff and reseller identities (own tables, own cookie `__Host-customer_session`, own routes
  `/v1/customer/*`); a staff session opens no customer route and the reverse (tests).
- Sign-up: email + password (argon2id as staff), current terms and privacy versions accepted and recorded in the
  append-only `customer_consents`; optional referral code (first-touch attribution, as §6). The answer is identical
  for new and existing emails; an existing unverified address gets a fresh verification (cooldown), a verified one a
  notice to its owner (at most hourly). The password is hashed in both branches so timing does not differ.
- Email tokens (verification 48 h, reset 1 h, email change 24 h): 256-bit, single use, SHA-256 verifier stored,
  delivered in the URL fragment; per-IP limits, per-account cooldown 60 s and at most 5 an hour; generic answers.
  Sign-in requires a verified address (`email_unverified` is said only after the right password). Reset revokes every
  session. Email change needs the current password and confirmation at the new address. Lockout after 10 failures.
- **Web**: host-only cookie (Lax so emailed links land signed in; 14-day idle, 30-day absolute) + CSRF token.
- **Apps**: `client=app` sign-in returns a 15-minute opaque access token and a 60-day refresh token (180 days absolute),
  both random and stored only as hashes. Each session is bound to an `installation_id` that the app generates once as
  a random UUID v4 (never derived from hardware, IMEI, advertising ids or the pairing); refresh must present the same
  id. Refresh rotates both tokens; a rotated-away refresh token presented again revokes the whole session (copy
  detection), with one exception (amendment 2026-12-07, WS-ACCOUNT review): the immediately previous refresh token is
  accepted once within 60 s of its rotation and returns a new pair, so a lost answer or an HTTP retry of the POST does
  not end the session; the pair from the lost answer is retired unseen, and an older token, a second grace use or a use
  after the window still revokes the session. Opaque tokens were chosen over JWTs: every request is checked against revocation, and no signing-key
  management is needed.
- Account: own licence (current grants), sanitized device pairs, production purchases, sessions (revocable one by
  one or all), language. Deletion needs the password, waits `deletion_grace_days` (default 14, setting), can be
  cancelled by signing in, then a job anonymises the account (email placeholder, no password, sessions revoked,
  tokens deleted); financial facts stay for legal retention. The UI says that store subscriptions are not cancelled.
- **The local link never waits for or depends on any of this** (§1). The apps may read `/v1/customer/me`; what they do
  with it (offline grace, never cutting an active call) belongs to the §26 ADR.

### 10. Mail
Pluggable `Sender`: `smtp` (settings only from `MAIL_*` environment variables; STARTTLS required unless
`MAIL_SMTP_TLS=tls` or, outside production, `none` for a local inbox), `log` (development only; refused in
production because it prints links) and `hold` (production default: messages wait until the owner configures a
provider). Messages are written to `mail_outbox` in the same transaction as the change and sent by a worker every 10 s
with exponential back-off (1 min to 6 h, 10 attempts); after sending, bodies are cleared so single-use links do not
remain. Persian (RTL) and English templates in HTML and plain text, filled with `APP_NAME`/`PUBLIC_DOMAIN` from the
settings. Development: `compose.dev.yaml` adds Mailpit. Choosing a provider, its cost, and the SPF, DKIM and DMARC
records are owner actions (Persian guide); none is configured here.

### 11. Pricing panel
Plans are products (kind and duration). Regional prices in integer minor units stay **DRAFT** until a super_admin
approves them (`pricing.approve`, re-auth); any change of amount returns a price to DRAFT. Every change and approval is
an append-only `price_history` row. Trial rules per product (days, eligibility "new accounts", active). Discount codes:
percent or fixed amount, optional product, validity window, redemption cap, optionally linked to a reseller — a manual
sale with such a code attributes a not yet attributed account to that reseller (source `discount_code`) and so feeds
its commission ledger. The public `/pricing` page reads the same data and marks drafts. **No payment provider is
connected**: nothing is charged anywhere. Selling in-app access through a store must follow that store's billing rules
(for example Google Play's payments policy and Apple's App Store Review Guidelines 3.1); this is to be checked before any
payment is connected, and external discount codes may not be usable inside store-distributed apps.

### 12. Owner's choice on two-step sign-in (D24 item 8) and its risk
The owner chose not to require two-step sign-in now. Kept: argon2id, rate limits and lockout, session expiry, CSRF,
password re-authentication for sensitive changes, the audit chain, voluntary TOTP. **Risk:** a panel on the public
internet whose administrators and reseller owners can sign in with a password alone; a phished or reused password is
enough to act as that person (including approving payouts or changing settings). To be revisited, and the
`require_mfa` setting switched on, before real customers or resellers use the panel.

### 13. Design and versions (owner direction: Persian first, a good Persian typeface, current stable technology)
Persian RTL is the primary experience: logical CSS properties, Persian digits and the Solar Hijri calendar for
display (Intl), Persian validation and error texts, RTL time axis in charts; Vazirmatn variable font (OFL 1.1,
self-hosted, weights 100–900, line height 1.7). Own design tokens (colour, radius, spacing, shadows) with light and
dark themes, accessible contrast, keyboard focus, skip link, empty/loading/error states, a dashboard with accessible
SVG charts. Versions checked against official sources on 2026-12-06: Go 1.27.4 (Go module proxy toolchain list),
PostgreSQL 18.7, Node.js 26.14.0 LTS (nodejs.org index), Next.js 16.5.0 (App Router), React 19.3.1, TypeScript 6.0.3
in strict mode — TypeScript 7.0.2 is the newest, but `typescript-eslint` does not support it yet, so 6.0 is used until it
does. Locally the integration tests ran on PostgreSQL 16.15 (the container's only server); CI runs them on 18.7.

### 14. Deliberately left out (for now)
Store billing and purchase verification (Google Play, App Store, others), signed offline entitlements and their key
management (spec §26), in-app trial start and eligibility enforcement, refunds initiated by customers, invoices and
tax handling, a customer support inbox/contact form, social or phone-number sign-in (phone numbers stay off the server),
CAPTCHA, WebAuthn/passkeys, app links for the emailed verification/reset links (they open the web pages today;
Android App Links need the final domain, an `/.well-known/assetlinks.json` with the release signing certificate and an
intent filter: open until the owner fixes the domain and the signing identity), staff email notifications, data export ("download my data"), multi-instance shared rate
limiting, monitoring/alerting, and the Android/iOS sign-in screens (the coordinating session builds them against
`openapi/openapi.yaml`).

### 15. Amendment 2026-12-07: prepaid reseller model (owner decision)
The owner replaced commissions with prepayment, for simplicity:
- **Wallets** (`wallets`, append-only `wallet_entries` with `balance_after`) for resellers and customers, per currency.
  An admin with `wallets.manage` (finance, super_admin) credits or debits any wallet with a reference and reason; a
  reseller reports a transfer (`wallet_topup_requests`), which finance approves (credit) or rejects. Nothing moves
  money: a credit records a transfer a person checked.
- **Credit:** a reseller may buy below zero only down to `credit_limit_minor`, set per reseller by a super_admin
  (default 0). Lowering it below the current debt only blocks further purchases. Customers never go below zero.
- **Packages** (`reseller_packages`: product, 1-500 codes, price) are bought from the portal (`package_orders`, price
  copied); each yields single-use **activation codes**: 12 symbols from a 31-symbol alphabet without look-alikes
  (≈59 bits), looked up by HMAC, stored AES-GCM sealed only so the owning reseller can see and print them again;
  admins see the last four characters. Validity `code_validity_days` (setting, default 365); EXPIRED is derived.
  Redemption is rate-limited per IP and per account. Unused (also expired) codes can be taken back by `wallets.manage`;
  their unit price returns to the reseller wallet (gift codes carry none).
- **Redemption and wallet purchase happen on the website only** (`/v1/customer/redeem`, `/v1/customer/wallet/buy`);
  the apps sell nothing and show no purchase link. A new period starts when the current one of the same product
  ends (no overlap). Grants record `source` `activation_code`, `wallet` or `gift`; website actions have no staff
  author (`created_by` NULL, allowed only for those two sources).
- **Gifts** (`gifts`, append-only, super_admin only, re-auth and Idempotency-Key): wallet credit to one or all
  customers or resellers, a plan of N days to one or all customers, or free codes to one or all resellers.
- **One panel user per reseller** (`reseller_owner`); `reseller_staff` is no longer invited (kept for existing rows).
  The portal's referral, registration, commission, statement and payout routes were removed; the commission ledger
  and its admin routes stay as recorded history and are no longer shown in the panel.
- Risk: codes are bearer values; a leaked unused code can be redeemed by anyone. Mitigations: single use, expiry,
  rate limits, last-4 only for admins, take-back of unused codes. Apple's rules on unlocking features bought outside
  the App Store remain an open question for the iPhone app's display (it shows status only, no purchase link).

### 16. Amendment 2026-12-07: email provider chosen in the panel (D31)
The owner sends email through Resend and wants the provider set in the panel. A super-admin-only Email page chooses
hold, SMTP or Resend, the sender and the secret (Resend API key or SMTP password). Secrets are write-only and sealed
(AES-256-GCM, data key); the page shows "set"/"not set" and the last change; "remove" clears them. Resend is reached
through its documented HTTPS email API (`POST https://api.resend.com/emails`,
https://resend.com/docs/api-reference/emails/send-email) with a 20 s timeout and its documented `Idempotency-Key`
header (https://resend.com/docs/dashboard/emails/idempotency-keys) set to the outbox id, so a retry after a lost answer
is not delivered twice. Errors are classified (auth_failed, domain_not_verified, rate_limited, invalid_request,
unavailable, held); only rate_limited, unavailable and held are retried with back-off; permanent failures stop and
clear the bodies. Precedence: `MAIL_MODE=hold` in the environment stops everything; otherwise the panel's choice;
otherwise the environment's SMTP. New `MAIL_MODE=panel` means "the panel decides". A test button sends one message and
reports the class only. No library added (Go standard library).

## Alternatives considered
- **Hosted identity service** (spec §24 allows it): rejected for now: a foreign SaaS may be unreachable from Iran
  (spec §29 "Regional reachability") and adds an external dependency and cost; the chosen pieces are standard,
  maintained libraries with no custom cryptography.
- **Email codes instead of passwords for staff:** needs a mail sender with credentials (owner decision); invite links
  are handed over manually instead. Can be added later for customer sign-in.
- **Server-side check of pairing state** (e.g. storing a key fingerprint to "revoke" a pair): rejected by ADMIN_SCOPE
  §2; it would let the server join or block a local session.
- **Commission by default at 20 %:** rejected; spec §28 says it is not approved.

## Consequences and open items
- The mobile apps do not use this server yet; customer sign-in, store billing, signed offline entitlements and the
  apps' entitlement check are separate ADRs (Phase F). Until then purchases are manual records.
- Rate limiting is per API instance (in memory); the per-account lockout is in the database. Several API instances
  would need a shared limiter.
- Backups are the owner's to schedule (`infrastructure/backup.sh`, age-encrypted); restore drills and RPO/RTO are not
  done (spec §29).
- Owner decisions: server and its cost, DNS record, first super_admin, commission rate and base, attribution window,
  hold period, payout schedule, merge.
