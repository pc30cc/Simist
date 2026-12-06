# ADR-0013 — Customer sign-in in the Android gateway app (its first network access)

- **Status:** PROPOSED (2026-12-06, workstream WS-ACCOUNT, branch `claude/android-signin`). Nothing here is accepted
  until the owner and the coordinator review it; nothing is installed on a phone or merged to `main` without the owner
  (D21, D24).
- **Question.** D24 item 9 puts customer sign-in in the Android gateway app "through the same API" as the web customer
  area. The gateway handles SMS, calls, contacts and the pairing keys, and until now had **no network permission and no
  network code**. How does it sign a customer in without giving any of that a way off the phone, and without making the
  local link depend on a server (ADMIN_SCOPE §1)?
- **Builds on:** ADR-0012 (WS-ADMIN, branch `claude/admin-panel`, not on `main`): the customer API contract, frozen
  for this work at commit `c7a1fe37f6cf8e5ac2b8623e02be73fc561d0b32` (`services/api/openapi/openapi.yaml` and the
  field schemas in `services/api/internal/server/openapi_customer.go`). D21 (debug builds only, development screens
  stay the default), D23 (commercial quality), D24 items 3, 4 and 9. ADR-0007 decision 9 (the Keystore sealing pattern
  reused for the refresh token).
- **Does not change:** the local link, pairing, SMS, call and contact code; ADR-0007's stored pairing record; the lab
  flavor and LAB-001's isolation; spec §07 gates (no commercial backend, billing or final UI before their gates).
  **No acceptance criterion is loosened.**

## Decision

### 1. Isolation: one module may use the network
- A new Gradle module **`:account`** (`apps/android/account`, package `com.example.simcompanion.account`) holds the
  whole client: the HTTPS transport, the API calls, token rotation, the sealed-token store format, the resend gate and
  the log lines. It is **pure Kotlin/JVM**: it cannot see Android, and it depends on no telephony, SMS, contacts, call
  log, link, pairing, secure-session or protocol code (its only library is kotlinx-serialization-json, used as a JSON
  tree, no compiler plugin). It is tested on the host against a local fake server.
- The Android glue lives in **`com.example.simcompanion.gateway.account`** under `app/src/developmentDebug/` (the
  Keystore sealer, the no-backup file, the screens, the controller). It calls only `:account`; it opens no connection
  itself.
- **`android.permission.INTERNET` is declared only in `app/src/developmentDebug/AndroidManifest.xml`**, and `:account`
  is a `developmentDebugImplementation` dependency: development release builds, lab builds and any future store build
  contain neither the permission nor the client. Main code reaches the account screen only by class name
  (`AccountEntry`, through the package manager), so it has no compile-time link to the client.
- **`scripts/check-network-isolation.sh`** checks the built APKs at dex level (exit 0 ok, 1 fail, 2 usage, 3 BLOCKED
  without the Android SDK or an APK; `--self-test` runs its rules on synthetic dexdump text without the SDK):
  - **N1** no first-party class outside `com.example.simcompanion.account` (the glue package included) references a
    network API (`java.net` except `URI`, `javax.net`, socket channels of `java.nio`, `android.net.http`,
    `android.net.ssl`, `android.webkit`, OkHttp, Apache HTTP, Volley, Ktor, Retrofit, Cronet) or names one in a string;
  - **N2** `:account` classes reference no Android type and no other first-party package;
  - **N3** a third-party class that references a network API must be listed with a reason in
    `scripts/network-isolation-allowlist.txt` (ten entries today: D8 API stubs for `android.net.http`/`android.net.ssl`,
    androidx.core socket tagging and Linkify, zxing's URL decoder, JNA's library lookup, Kotlin's `URL.readBytes`,
    coroutines' service loader); a new one fails the check;
  - **N4** a non-debuggable APK declares no INTERNET and carries no account class and no `/v1/customer/` string (release
    builds are minified, so class-name rules N1–N3 apply to debuggable APKs; without INTERNET the platform refuses every
    socket);
  - **N5** a debuggable APK with INTERNET carries the account client (the permission exists for it alone).
  A first-party class can therefore only reach a socket through `:account`. The lab flavor is outside this check (its
  helper bridge uses a loopback `java.net.Socket`; LAB-001 has its own isolation check); see "Overlaps".

### 2. What leaves the phone
Only account data, to the configured account server:
- sign-up: email, password, UI language (`fa`/`en`), the accepted Terms and Privacy versions (read from
  `GET /v1/public/legal`), `client: "app"`; no referral code is sent (field left out of the app for now);
- sign-in: email, password, `client: "app"`, the **installation id** (a random UUID v4 made on first use);
- verify (the token from the emailed link, pasted), resend (email), password reset start (email) and finish (token,
  new password), refresh (refresh token, installation id), sign-out, sign-out everywhere, end one session, deletion
  (password) and its cancel;
- every request: a fixed `User-Agent: SimCompanion-Gateway/<versionName> (Android)` (no phone model or OS build),
  `Accept: application/json`, `Connection: close`, the bearer access token where needed.
**Never sent:** SMS, calls, call log, contacts, phone numbers, SIM or carrier data, device identifiers (IMEI, Android
ID, advertising id), the pairing keys or fingerprint, link or session data, telemetry. The `/me` answer's
`device_pairs` and `purchases` are not read; the app sends no `device_pairs` data. What the server learns from these
requests (IP address, times, the user agent above, language, consents) is in PRIVACY_DATA_MAP G27 and THREAT_MODEL T14.

### 3. Transport
- **HTTPS only.** `res/xml/network_security_config.xml` (main): cleartext off, system CAs only (user-added CAs not
  trusted), in every build. The development debug variant's copy adds cleartext for exactly `127.0.0.1`, `localhost`
  and `10.0.2.2` (the emulator's host) for a local development server.
- **Address.** The release address is a build setting, `-Psimcompanion.accountBaseUrl=https://host[:port]`, checked
  at configuration time (an HTTPS origin or empty). **It is empty by default**: with no address the screens say so and
  nothing is sent anywhere. Today's domain (D24) is not compiled in: its server and DNS do not exist and are owner
  actions, and the domain can change.
- **Development override** (debug builds only): a "Development server" switch on the account screen, off by default,
  set by the person at the phone, changeable only while signed out (a session never moves to another server); HTTPS
  anywhere or HTTP to the three local hosts above; a banner shows it is in use. It is not a launch extra: the gateway's
  MainActivity is exported, and an extra could point a typed password at another host.
- `HttpURLConnection` from the platform (no new HTTP library): no redirects followed (a 3xx is a server error), no
  cache, a non-JSON answer (a captive portal) is a server error, answers capped at 256 KiB.
- No certificate pinning: the domain can change (D24) and its certificate authority is not chosen; system CAs only.
  To revisit with the production domain.

### 4. Bounded time and retries
- Connect timeout 10 s, read timeout 15 s, a hard deadline of 30 s per attempt (before the body a watchdog closes the
  connection; while the body is read, the reading thread checks the deadline after every read, so a server that drips
  bytes is cut off at most one read timeout late; an abandoned exchange is closed on another thread), at most 3
  attempts within a 40 s budget, backoff 0.5 s then 1.5 s. Nothing retries forever.
- Retried: any request that certainly did not reach the server (connection refused, DNS, connect timeout); a `GET`
  after a broken connection or a 502/503/504. **Never retried:** a `POST` that may have been sent (sign-in, refresh and
  the rest are not idempotent), TLS failures, oversized answers, 4xx. **429** is never retried automatically; its
  `Retry-After` is honoured: shown to the person and, for verification and reset emails, enforced locally.
- Verification and reset emails: the client mirrors the server's limits (60 s between emails, at most 5 an hour per
  address) and shows the countdown on the button; a 429 extends the wait by its `Retry-After`.

### 5. Tokens and storage
- **Access token** (15 min): memory only, refreshed 60 s before expiry.
- **Refresh token** (60 days, rotating, bound to the installation id): sealed with AES-256-GCM under its own
  non-exportable Android Keystore key `sc_account_wrap_v1` (StrongBox when present, randomized encryption, associated
  data "SimCompanion account session v1"; the pattern of the pairing record, ADR-0007 decision 9, with a separate key
  and class), in `no_backup/account/session-v1.bin` (credential-encrypted storage, excluded from backup and device
  transfer by `data_extraction_rules.xml`). A file that does not open (after a reinstall the key is gone) is deleted
  and reads as signed out.
- **Installation id**: random UUID v4 in `no_backup/account/installation-id`, plain (not a secret), never derived from
  hardware, SIM or pairing; a reinstall makes a new one.
- **Password**: never stored; typed fields use `remember`, not `rememberSaveable`, so they are not written to the saved
  instance state; the account screen hides its Recents thumbnail.
- **Rotation.** The new refresh token is sealed and written before the new access token is used. Refresh is
  single-flight: concurrent callers wait for one request and share its result. A request answered 401 gets one
  refresh and one retry; a second 401 ends the session. A refused refresh (`refresh_invalid`: expired, revoked, or a
  replay that the server treats as theft and answers by revoking the session) deletes the tokens and the key and shows
  "the server ended this session". A network or server failure during refresh keeps the tokens.
- **Sign-out** deletes the tokens and the key first, whatever the network does, then tells the server (refreshing once
  if needed) and says whether the server confirmed it. **Sign-out everywhere** deletes the phone's tokens only after the
  server confirmed it, so a failed request leaves the person signed in and able to retry.

### 6. Logs
Only enumerations and numbers, tag `SC-ACCOUNT`: `event=… op=… status=… attempt=… failure=…`. Tokens, email
addresses, passwords, links, request and response bodies and server messages are never logged; model classes mask them
in `toString()`. A host test (`LogPrivacyTest`) runs a flow from sign-up through refresh, deletion, password reset
and sign-out, with error paths, and searches the captured log, the console and the returned values' text for the
synthetic secrets and the address.

### 7. What sign-in unlocks
**Nothing yet.** The account view shows whether a licence is active, read from `/me`; no feature of the gateway reads
it. Entitlement checks belong to billing (D23, spec §07 Phase F) and a later ADR; the local link never waits for or
depends on the account (ADMIN_SCOPE §1).

### 8. Placement (D21)
Development **debug** builds only: an "Account (dev)" entry beside the Diagnostics and BLE link test tabs opens a
separate, non-exported `AccountActivity`; it is never the selected tab, so the development screens stay the default on
every launch. Screens: sign-in, sign-up (with the current Terms/Privacy versions to accept), confirm-your-email (paste
the link, resend with countdown), forgot password (send link, paste link with a new password), the signed-in account
view (email, confirmation state, licence state, sessions with "end this session", refresh, sign out, sign out
everywhere, deletion request and cancel) and the development server setting. Error states are stated honestly: wrong
email or password **or** a temporary lockout (the server answers both the same, on purpose), email not confirmed, too
many attempts (with the wait), invalid or used link, no connection (and whether the request may have been sent),
timeout, TLS failure, server error with its status, local key-store failure. Strings in English and Persian; the
Persian file is marked as a draft for native review. Email change, password change and language change are left to the
web customer area for now.

## Alternatives considered
- **OkHttp or Ktor**: rejected for now; a new dependency and its transitive tree for a few JSON calls. The platform's
  `HttpURLConnection` with explicit timeouts, no redirects and no pooling is enough and adds nothing to the APK.
- **Android `HttpEngine` (Cronet in the platform)**: API 34+ (minSdk is 33) and not JVM-testable.
- **Account code in `main` behind a flag**: rejected; the dex check can prove absence, not the state of a flag.
- **`AccountManager` / `EncryptedSharedPreferences`**: the former exposes accounts to other apps' account UI, the
  latter is deprecated; the Keystore pattern is already reviewed in this repository.
- **Code-based verification instead of links**: the contract sends web links (`https://<domain>/my/verify#t=…`); the
  app takes a pasted link until app links exist (needs the domain, D24).

## Open items (owner / coordinator)
1. **Release gate.** When a store build may carry INTERNET and sign-in (with billing, Phase F) is an owner decision;
   until then N4 fails any non-debuggable APK with it.
2. **Production address.** The value of `simcompanion.accountBaseUrl` once the server and domain exist (owner
   actions, D24 (4)).
3. **Unlocked-device requirement on the refresh key** (`setUnlockedDeviceRequired`): considered and left out until
   tried on phones with and without a secure lock screen.
4. **Referral code at sign-up** (contract field `referral_code`): not offered in the app; product decision with the
   reseller flow (D24 (7)).
5. **Contract gaps** for WS-ADMIN are listed in `docs/workstreams/WS-ACCOUNT.md` §6 (a lost refresh answer ends the
   session; `Retry-After` and per-operation statuses not in the OpenAPI document; no app link for emailed links).

## Overlaps
- Branch `claude/audio-r2-lab` (not merged) adds INTERNET to the **lab** manifest and a check in
  `scripts/check-lab-isolation.sh` that the development variant has no INTERNET. This ADR gives the development debug
  variant INTERNET; that check, if merged as described, would fail on it. The coordinator resolves this at merge time
  (for example: the lab check asserts no INTERNET in non-debuggable development builds and leaves the debug variant to
  N1–N5). `check-lab-isolation.sh` is not edited here.

## Verification (status words)
IMPLEMENTED. AUTOMATED_TEST_VERIFIED on the host only: `:account:test` (JVM, fake HTTP server on 127.0.0.1),
`:app:testDevelopmentDebugUnitTest` (Robolectric glue tests, Keystore faked), `scripts/check-network-isolation.sh` on
the built development debug APK and its `--self-test`. BUILD_VERIFIED for the development debug APK in this container.
**Not run:** anything on a phone or emulator, any real account server (the contract server was not run here), TLS
against a real certificate. Commands and outputs: `docs/workstreams/WS-ACCOUNT.md`.
