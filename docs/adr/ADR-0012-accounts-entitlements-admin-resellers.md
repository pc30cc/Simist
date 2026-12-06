# ADR-0012 — Accounts, entitlements, the admin panel and resellers, with the local link independent of the server

- **Status:** PROPOSED (2026-12-06, WS-ADMIN, branch `claude/admin-panel`). Built now because of owner decision D24
  (timing only; every boundary of `docs/product/ADMIN_SCOPE.md` §1–§3 and D19 item 5 stays). Not merged to `main`, not
  deployed anywhere. IMPLEMENTED and AUTOMATED_TEST_VERIFIED on a Linux host only (`docs/workstreams/WS-ADMIN.md`);
  no store, payment provider, mail sender or production secret is connected.
- **Decides:** the server-side model for customer accounts, entitlements (licences), the administrative roles of spec
  §28, the reseller (mobile shop) part of §28, the authentication of panel users, the audit trail, and how
  configuration carries the product name and the public domain. It does **not** decide the customer-facing sign-in of
  the mobile apps, store billing, offline signed entitlements (spec §26) or any entitlement check in the apps; those
  need their own ADRs before any app talks to this server.

## Context
- Spec §24 (Go modular monolith, PostgreSQL, OpenAPI, versioned migrations, idempotency, identity from verified
  authentication), §26 (separate pairing identity, account identity, purchase, entitlement and device assignment),
  §28 (roles, views, mutations with actor/reason/before/after and an immutable audit, resellers with a transparent
  referral and a commission ledger PENDING → … → PAID/REVERSED, no auto-pay), §29 (Compose, Caddy, backups).
- D24: a complete, professional Persian (RTL) web panel on `2tell.webyar.app`, domain and app name changeable later;
  dealerships for mobile shops. D23: commercial quality.
- ADMIN_SCOPE §2: pairing keys, PSKs, QR contents, handshake hashes, session keys, Keystore/Keychain records, SMS,
  OTPs, contacts, call logs, call audio and phone numbers never go to a server.

## Decisions

### 1. The local link stays fully independent of the server
1. **No link material on the server.** The schema has no column that can hold a key, key fingerprint, PSK, QR
   content, handshake hash, session key, link identifier, phone number, IMEI or serial (a test checks the
   `device_pairs` columns). "Device pair" is an account-level seat record with sanitized compatibility facts only
   (OS major/minor and app version strings constrained by `CHECK` patterns, and a compatibility enum).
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
- Second factor: TOTP (RFC 6238 via `github.com/pquerna/otp`, SHA-1/6 digits/30 s for authenticator compatibility),
  required for every administrative role and for `reseller_owner`; optional for `reseller_staff`. Steps ±1 accepted;
  a step at or below the last accepted one is refused (no replay). TOTP secrets are sealed at rest with AES-256-GCM
  (`DATA_ENCRYPTION_KEY`) bound to the user id. Ten one-time recovery codes, shown once, stored as SHA-256.
- Sessions: 256-bit random id in a host-only cookie (`__Host-panel_session`, `Secure`, `HttpOnly`,
  `SameSite=Strict`, `Path=/`); only its SHA-256 is stored; idle 30 min, absolute 12 h; a new id at sign-in and at
  every privilege step (MFA done), so a fixed id is never promoted. Role/status changes and password changes end the
  affected sessions.
- CSRF: every unsafe method needs `X-CSRF-Token` = HMAC-SHA-256(`SESSION_SECRET`, session id); additionally `Origin`
  (when sent) must equal the request host and `Sec-Fetch-Site` must not be cross-site (also protects the login form).
- Recent re-authentication (password + TOTP within 10 minutes) for sensitive changes: settings, staff, resellers,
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
`APP_NAME` (default `2Tell`) and `PUBLIC_DOMAIN` (default `2tell.webyar.app`) are environment defaults; a super_admin
overrides both in Settings (table `settings`, audited). The web app reads them from the API on every request (titles,
headings, invite and referral links), so a change needs no rebuild. TLS: Caddy uses on-demand certificates and asks
the API's internal listener (`/internal/tls-ask`, never routed publicly) whether a host is allowed; only the current
setting and the default are. Changing the domain = point the new DNS name at the server + change the setting.
Package ids stay placeholders until D01.

### 8. Stack
Go 1.26 (stdlib `net/http` routing, `pgx/v5`, `x/crypto`, `pquerna/otp`), PostgreSQL 16, embedded numbered migrations
with checksums and an advisory lock; OpenAPI 3.1 generated from the route table and checked for freshness by a test.
Next.js 16 + React 19 + TypeScript, Persian first (RTL), English second, Intl for Persian digits and the Solar Hijri
calendar, self-hosted Vazirmatn (OFL 1.1), per-response CSP nonce, no inline styles. Docker Compose with Caddy 2,
non-root read-only containers, an internal network for the database.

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
