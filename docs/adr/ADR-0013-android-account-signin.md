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
  tree, no compiler plugin). It is tested on the host against a local fake server. Its transport, request, endpoint
  parsing and retry types are `internal`: the app sees `AccountClient.create`, the session and the results, and can
  only make an endpoint for the configured server or a development host (§3).
- The Android glue lives in **`com.example.simcompanion.gateway.account`** under `app/src/developmentDebug/` (the
  Keystore sealer, the no-backup file, the screens, the controller). It calls only `:account`; it opens no connection
  itself.
- **`android.permission.INTERNET`** is declared in `app/src/developmentDebug/AndroidManifest.xml` for the account
  client, and `:account` is a `developmentDebugImplementation` dependency. The lab flavor declares INTERNET separately,
  for its loopback socket to the shell-uid helper (LAB-001, audio r2 U2), and carries no account client. The
  development release build declares no INTERNET and carries no account client. Main code reaches the account screen
  only by class name (`AccountEntry`, through the package manager), so it has no compile-time link to the client.
- **`scripts/check-lab-isolation.sh`** builds the three variants and reads each with aapt2 and dexdump: **P1** each
  variant's permissions equal its exact list (development debug: the development list plus INTERNET; development
  release: the development list; lab debug: its own list with INTERNET and RECORD_AUDIO), so any added or missing
  permission fails; **P2** package and debuggable flag match the variant; **L1/L2** no lab or helper code, app_process
  string or hidden call-audio API name in a development variant, `:labhelper` not on its classpath; **A1** no account or
  glue class, `/v1/customer/` string, glue component or `:account` dependency in the lab and development release
  variants. Each rule has a positive control on the variant that must have the thing, and `--self-test` runs the
  comparisons on synthetic text.
- **`scripts/check-network-isolation.sh`** reads the built APKs (exit 0 ok, 1 fail, 2 usage, 3 BLOCKED without the
  Android SDK, a build tool or an APK; `--self-test` runs every rule on synthetic text, 88 cases). "First-party" means
  a class named `com/example/simcompanion/…`:
  - **N1** no first-party class references a network API or names one in a string, except `:account` (and, in the lab
    APK only, `com/example/simcompanion/gateway/lab/` and `com/example/simcompanion/lab/`). Network APIs: `java.net`
    except `URI`/`URISyntaxException`, `javax.net`, the `java.nio` socket channels, `android.net.http`, `.ssl`, `.rtp`,
    `.sip`, `.nsd`, `android.net.Network`, `SSLCertificateSocketFactory`, `SSLSessionCache`, `android.webkit`,
    `android.app.DownloadManager`, `MediaPlayer`, `MediaExtractor`, `MediaMetadataRetriever`, `AsyncPlayer`,
    androidx.media3, ExoPlayer 2, OkHttp, Apache HTTP, Volley, Ktor, Retrofit, Cronet. Positive control: `:account`
    must have such a reference;
  - **N2** `:account` classes reference no Android type, no other first-party package, no reflection or class loading
    (`java.lang.reflect`, `ClassLoader`, `dalvik.system`, `Class.forName`), and name no Android or other first-party
    class in a string;
  - **N3** a class outside the first-party packages that references a network API, or is defined in a network package,
    must be listed by its exact name with a reason in `scripts/network-isolation-allowlist.txt` (37 entries today: 27
    D8 API stubs, androidx.core socket tagging, FileProvider and Linkify, zxing's URL decoder, JNA's library lookup,
    Kotlin's `URL.readBytes`, coroutines' service loader); prefixes are refused and a new class fails the check;
  - **N4** the development release APK declares no INTERNET and carries no account or glue class and no
    `/v1/customer/` string (it is minified, so the class-name rules N1–N3, N6 and N7 are not applied to it);
  - **N5** the development debug APK, if it declares INTERNET, carries the account client;
  - **N6** every class outside the account and glue packages, wherever it sits, has no reference to an account or glue
    class and no string naming one (dot or slash form); the one exception is the exact
    `com.example.simcompanion.gateway.account.AccountActivity` string in `AccountEntry`;
  - **N7** the glue package references, of first-party code, only `:account`, itself and the app's `R` and
    `BuildConfig` (so no link, pairing, telephony, media, command, core, protocol or secure-session code); no
    `android.telephony`, `.provider`, `.bluetooth`, `.location`, `.accounts`, `.hardware`, `.media`, `.database`,
    `.nfc`, usage, admin, notification-listener, accessibility or Wi-Fi API, no `android.os.Build`, no content resolver
    or provider client, `Intent`, broadcast receiver, service connection, clipboard or package manager, no reflection
    or class loading, no `getSystemService`/`getContentResolver`/`bindService`/`registerReceiver`/`sendBroadcast`/
    `startService`/`startActivity`/`getPackageManager`/`Class.forName` call, and no string with `content:`, those
    Android package names, `dalvik.system`, `java.lang.reflect` or another first-party package name;
  - **N8** the network security config the manifest names (resolved through the resource table, read with
    `aapt2 dump xmltree`): only the expected elements, one `base-config` with cleartext off, `certificates src="system"`
    only, no `debug-overrides`, no pins; cleartext domains (`includeSubdomains=false`) exactly `127.0.0.1`,
    `localhost` and `10.0.2.2` in the development debug APK and none in the others;
  - **N9** dexdump exits 0 on every `classes*.dex` and lists at least the header's `class_defs_size` classes; the APK
    holds no other dex, jar, apk, zip, odex, vdex or oat entry;
  - **N10** the variant is taken from the APK file name and must match the badging package and debuggable flag;
  - **NL** the lab debug APK declares INTERNET, carries no account client and has a lab network reference.
  So a first-party class of a development debug build reaches a socket only through `:account`, and the code that
  feeds `:account` (the glue) cannot reach device data or other first-party code by any reference the dex shows.

#### What the checks do not cover
They read class references and constant strings in the dex, and the manifest and resources. They do not see:
- **native code**: the APK's `.so` files (JNA's `libjnidispatch`, androidx's graphics path library, and in phone builds
  the secure-session library) can open sockets through libc, and JNA lets any class call a libc function such as
  `socket`/`connect` through an interface, with no `java.net` reference;
- **code loaded at run time** from anywhere but the APK's `classes*.dex` (a file, a download, an asset under another
  name; N9 refuses only dex, jar, apk, zip, odex, vdex and oat entries by name, and class loading is refused only in
  `:account` and the glue);
- **names built at run time**: a class or package name split into pieces and joined before `Class.forName` passes the
  string rules of N1, N2, N6 and N7;
- **data handed over through shared state**: files (the glue can open any of the app's files by name), preferences,
  static fields of library classes, system properties;
- **what library code does on a caller's behalf**: a third-party class is checked only for network references (N3),
  not for device data, so a library that `:account` or the glue calls is trusted to the extent N3 lists it;
- **run time**: INTERNET belongs to the whole app process (RG20); the checks run on the APKs built in CI or in the
  container, not on what is installed on a phone.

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
requests (IP address, times, the user agent above, language, consents) is in PRIVACY_DATA_MAP G30 and THREAT_MODEL T14.

### 3. Transport
- **HTTPS only.** `res/xml/network_security_config.xml` (main): cleartext off, system CAs only (user-added CAs not
  trusted), in every build. The development debug variant's copy adds cleartext for exactly `127.0.0.1`, `localhost`
  and `10.0.2.2` (the emulator's host) for a local development server.
- **Address.** The release address is a build setting of the `:account` module,
  `-Psimcompanion.accountBaseUrl=https://host[:port]`, checked at configuration time (an HTTPS origin or empty) and
  compiled into `:account` (a generated `internal` constant), so the app cannot build an endpoint for any other server.
  **It is empty by default**: with no address the screens say so and nothing is sent anywhere. Today's domain (D24) is
  not compiled in: its server and DNS do not exist and are owner actions, and the domain can change. A staging server
  is a build with this setting, not a screen setting.
- **Development server** (debug builds only): a "Development server" switch on the account screen, off by default,
  set by the person at the phone, changeable only while signed out and once the sign-in state is known; HTTP or HTTPS
  to `127.0.0.1`, `localhost` or `10.0.2.2` only (the phone itself through `adb reverse`, or the emulator's host); a
  banner shows it is in use. It is not a launch extra: the gateway's MainActivity is exported, and an extra could
  point a typed password at another host. The stored session is sealed together with its server's origin; a client
  for another origin deletes the record without sending its token (§5).
- `HttpURLConnection` from the platform (no new HTTP library): no redirects followed (a 3xx is a server error), no
  cache, a non-JSON answer (a captive portal) is a server error, answers capped at 256 KiB. The transport sends only
  the requests in the account API's table (method, path, whether a bearer token goes with it, the body's field names,
  string values of at most 1,024 characters); routes without a body in the contract (legal, `/me`, sign-out, sign-out
  everywhere, ending a session, cancelling deletion) send none.
- **Every POST is streamed with a fixed length** (`setFixedLengthStreamingMode`). On the JDK a buffered POST is sent
  again once when the connection closes before an answer, and a fixed-length stream is not; the JDK then also loses a
  401 answer's body (the transport reads it as "unauthenticated") and adds a form Content-Type to a POST without a
  body. Host tests pin all three on the JDK. **How Android's own `HttpURLConnection` behaves here is UNKNOWN until a
  phone run**; the buffered mode exists only for host tests.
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
  refresh and one retry; a second 401 ends the session, unless another session has started meanwhile (a generation
  counter). Only a refused refresh (`refresh_invalid`: expired, revoked, or a replay that the server treats as theft
  and answers by revoking the session) deletes the tokens and the key and shows "the server ended this session". Any
  other refresh failure keeps the tokens and reports the error: a network failure or timeout, a 401 without that code,
  403, 404, 408, 422, 429 or a server error (host tests for each). The access token's lifetime counts from when its
  request was sent.
- **Sealing failures.** If a new refresh token cannot be sealed (a key store or file failure) after a sign-in or a
  refresh, the server session it belongs to is signed out with its new access token, the stored record is deleted and
  the phone is signed out (after a refresh the old token is already rotated away, so the screen says the session
  ended). When the stored record becomes unreadable while signed in, the screen is told.
- **Origin.** The stored record holds the origin of the server that issued it (format v2). A client for another
  origin deletes the record without sending the token; a record without an origin (v1) does not open.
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
  `HttpURLConnection` with explicit timeouts, no redirects and `Connection: close` asked on every request is enough
  and adds nothing to the APK.
- **Android `HttpEngine` (Cronet in the platform)**: API 34+ (minSdk is 33) and not JVM-testable.
- **Account code in `main` behind a flag**: rejected; the dex check can prove absence, not the state of a flag.
- **`AccountManager` / `EncryptedSharedPreferences`**: the former exposes accounts to other apps' account UI, the
  latter is deprecated; the Keystore pattern is already reviewed in this repository.
- **Code-based verification instead of links**: the contract sends web links (`https://<domain>/my/verify#t=…`); the
  app takes a pasted link until app links exist (needs the domain, D24).

## Open items (owner / coordinator)
1. **Release gate.** When a store build may carry INTERNET and sign-in (with billing, Phase F) is an owner decision;
   until then N4 and P1 fail a development release APK with it.
2. **Production address.** The value of `simcompanion.accountBaseUrl` once the server and domain exist (owner
   actions, D24 (4)).
3. **Unlocked-device requirement on the refresh key** (`setUnlockedDeviceRequired`): considered and left out until
   tried on phones with and without a secure lock screen.
4. **Referral code at sign-up** (contract field `referral_code`): not offered in the app; product decision with the
   reseller flow (D24 (7)).
5. **Contract gaps** for WS-ADMIN are listed in `docs/workstreams/WS-ACCOUNT.md` §6 (a lost refresh answer ends the
   session; `Retry-After` and per-operation statuses not in the OpenAPI document; no app link for emailed links).

## Overlaps
- Audio r2 U2 (now on `main`) gave the **lab** manifest INTERNET and `scripts/check-lab-isolation.sh` a rule that no
  development variant declares it. This ADR gives the development debug variant INTERNET. Resolved in the WS-ACCOUNT
  merge of `main` (a750b78), at the coordinator's request: the lab check compares an exact permission list per variant
  instead (P1) and gained A1; `check-network-isolation.sh` checks the lab APK with its own rules (NL).

## Verification (status words)
IMPLEMENTED. AUTOMATED_TEST_VERIFIED on the host only: `:account:test` (JVM, fake HTTP server on 127.0.0.1),
`:app:testDevelopmentDebugUnitTest` (Robolectric glue tests, Keystore faked), `scripts/check-network-isolation.sh` on
the built development debug, development release and lab debug APKs and its `--self-test`,
`scripts/check-lab-isolation.sh` and its `--self-test`. BUILD_VERIFIED for those three APKs in this container.
**Not run:** anything on a phone or emulator, any real account server (the contract server was not run here), TLS
against a real certificate. Commands and outputs: `docs/workstreams/WS-ACCOUNT.md`.
