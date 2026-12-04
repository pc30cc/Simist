# Admin panel: scope boundaries (DEFERRED to Phase F)

Status: **DOCUMENTED, DEFERRED.** Nothing is built. Recording this scope does not start the build (owner decision
D19 item 5, 2026-12-04). The panel and the commercial backend wait for the gates of spec §07 Phase F. This note adds
the boundaries the owner set for the local link to the spec's own §28 ("Administration, support, resellers, and
website"). Nothing here changes §28.

## 1. What the panel is not
- **It does not replace memory wiping.** Nothing a server does can wipe keys in a phone's memory. The `snow` key-state
  exception (RA-001, `docs/security/RA-001-snow-key-state.md`) is handled on the phones: zeroing our own copies,
  reading keys per handshake, closing sessions and the exit condition in RA-001 §6. A server, an account or a
  revocation list is never presented as a mitigation for it.
- **It is not part of the local link.** Pairing, reconnecting, the session, SMS and call control between the two
  phones never wait for, ask or depend on a server answer. With no network, or with the backend down, a paired pair
  of phones works exactly as before. An entitlement check, when one exists, must be designed to leave the
  local link's security unchanged (a separate ADR in Phase F).

## 2. What never goes to a server
- Pairing keys, static private keys, PSKs, QR contents, handshake hashes, session keys or anything derived from
  them. Also any Keystore/Keychain record or part of one.
- SMS bodies, OTPs, contacts, call logs, call audio, phone numbers (spec §28 "No administrator or reseller sees …"
  and the default privacy policy).
- "Assigned device pair" in §28 means an account-level record of which product licences are in use, with sanitized
  compatibility facts only. It holds no key, key fingerprint usable for authentication, or link identifier that would
  let a server join, impersonate or revoke a session.
- Revoking a pair is a local action on the phones (unpair). A server may record that a licence was released. It
  cannot end, open or authenticate a local session.

## 3. Scope taken from spec §28 (unchanged, for later)
- Roles: support_readonly, support_license_limited, finance, release_manager, super_admin. Least privilege, MFA,
  server-side authorization, recent authentication for sensitive changes, no hidden impersonation.
- Views: account and verified entitlement state, sanitized compatibility facts, trial/subscription status, provider
  reconciliation, refund/revocation requests and their real provider result, catalogue and draft pricing, version
  adoption from consented metadata, support cases and reviewed diagnostics, signed compatibility releases, audit
  history.
- Mutations: actor, reason, target, before/after, idempotency, immutable audit. Manual grants are explicit
  adjustments.
- Diagnostics are optional, previewable before upload, and cannot be used as a back door to communication data.

## 4. Preconditions before any build (spec §07 Phase F)
The core gates first: G1 passed (not yet; GATES.md), G2-CONTROL and the gates Phase F names. Then a Phase F ADR for
accounts and entitlements that states how the local link stays independent of the server. The panel starts after
that, with its own threat-model entries (admin compromise, R10).
