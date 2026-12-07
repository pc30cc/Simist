# WS-ACCOUNT — Customer sign-in in the Android gateway app (D24 item 9)

- **Branch:** `claude/android-signin`, from `origin/main` 0a71c76 (2026-12-06). Not merged; `main` has since moved to
  e5e6cc6 and was not merged in (section 5: a merge needs a decision on the lab check's `INTERNET` rule). Nothing
  installed on a phone. Design: `docs/adr/ADR-0013-android-account-signin.md` (PROPOSED).
- **Contract:** WS-ADMIN's customer API on `origin/claude/admin-panel`, built against commit
  `c7a1fe37f6cf8e5ac2b8623e02be73fc561d0b32` (`services/api/openapi/openapi.yaml`,
  `services/api/internal/server/openapi_customer.go`), as the coordinator asked. `services/`, `apps/admin/` and
  `infrastructure/` were read, never edited.
- **Status words:** IMPLEMENTED; BUILD_VERIFIED (development debug and development release APKs, this container);
  AUTOMATED_TEST_VERIFIED on the host only (JVM and Robolectric tests, the dex check, mutation entries). Nothing is
  DEVICE_VERIFIED; no real account server was used.

## 1. What was built

| Part | Files |
|---|---|
| `:account` module (pure Kotlin/JVM, the only code that may use the network) | `apps/android/account/**`, `include(":account")` in `apps/android/settings.gradle.kts` |
| Android glue, development debug builds only | `apps/android/app/src/developmentDebug/**` (manifest with `INTERNET` and the non-exported `AccountActivity`, network security config with loopback cleartext, `gateway/account/*.kt`, `values/strings_account.xml`, `values-fa/strings_account.xml` marked DRAFT FOR NATIVE REVIEW) |
| Main source set | `AccountEntry.kt` (finds the activity by class name), `MainActivity.kt` (a third tab that only starts it; never selected), `res/xml/network_security_config.xml` (no cleartext, system CAs), `AndroidManifest.xml` (`networkSecurityConfig`), `app/build.gradle.kts` (`developmentDebugImplementation(project(":account"))`, `ACCOUNT_BASE_URL` from `-Psimcompanion.accountBaseUrl`, empty by default) |
| Host tests | `apps/android/account/src/test/**` (49 JUnit 5 tests, fake HTTP server on 127.0.0.1), `apps/android/app/src/testDevelopmentDebug/**/AccountGlueTest.kt` (9 Robolectric tests) |
| Dex check | `scripts/check-network-isolation.sh` (N1–N5, `--self-test`), `scripts/network-isolation-allowlist.txt` |
| CI and scripts | `scripts/test-protocol.sh` (`:account:test`), `.github/workflows/ci.yml` (android job: the check after LAB-001's), `docs/CI.md`, `scripts/mutation-smoke.sh` (NA1–NA13, NI1–NI3, NG1–NG4) |
| Docs (additions only) | ADR-0013, `docs/PRIVACY_DATA_MAP.md` (scope bullet, G26–G30, RG20), `docs/THREAT_MODEL.md` (TB6, T14), `THIRD_PARTY_NOTICES` (kotlinx-serialization 1.13.0 now shipped in development debug builds) |

Commits, in order: a13df2f (`:account` module), 414cf8e (test: a 429 on a GET is not repeated), e50f247 (app glue
and screens), 428fbb8 (dex check, test-protocol, CI, CI.md), 4c95b18 (mutation entries), 86fd6d0 (ADR-0013, privacy
map, threat model, notices), c8e828e (the dex check accepts relative APK paths), e9efd6e (notices correction),
310a092 (hard deadline in a body; tests cannot hang), dea1cad (mutation NA13), 46a8993 (gawk-safe pattern in the dex
check), 7997625 (this record), then a correction of its CI note.

Endpoints used: `GET /v1/public/legal`; `POST /v1/customer/signup`, `/verify`, `/verify/resend`, `/login`,
`/token/refresh`, `/password/reset`, `/password/reset/finish`, `/logout`, `/logout-all`, `/sessions/{id}/revoke`,
`/deletion`, `/deletion/cancel`; `GET /v1/customer/me`. Not used by the app (left to the web customer area):
`/password` (change), `/email`, `/locale`. No `device_pairs` data is sent; `/me`'s `device_pairs` and `purchases` are
not read.

## 2. Commands run and their real results (2026-12-06 and 07 UTC, Linux cloud container, Android SDK at /root/android-sdk, no device)

Gradle commands ran from `apps/android` with `--no-daemon` (and `GRADLE_OPTS=-Dorg.gradle.workers.max=2` or
`--max-workers=2`: the container is shared, load average 12–20 on 4 CPUs during the later runs). JDK 21.0.13, Gradle
9.9.3, AGP 9.5.3, build-tools 36.0.0. Times are wall-clock and include waiting for the CPU.

**Baseline (origin/main 0a71c76, before any change)**
- `./gradlew -q :app:assembleDevelopmentDebug` → exit 0, `real 1m9.723s`; APK 39,421,857 bytes.
- `dexdump -d` over its 18 dex files → 20016 class descriptors. A first scan for network types found only
  `android/net/http/*` classes defined in the APK (D8's API stubs for `HttpEngine` and friends, from the platform
  jar) and a few library classes (the allowlist below); no first-party class referenced a network API.

**The `:account` module**
- `./gradlew -q :account:compileKotlin` → first: `AccountApi.kt:266:1 Syntax error: Unclosed comment.` (and follow-on
  errors); after the fix: no output, exit 0.
- `./gradlew :account:test` → first run: `48 tests completed, 2 failed` (`deletion needs the password … expected:
  <WrongCredentialsOrLocked> but was: <SessionEnded>`; `a wrong password and a locked account get the same answer …
  but was: <Unauthenticated>`: the client mapped a 401 `invalid_credentials` on an authenticated call as a token
  failure). After the mapping fix: `BUILD SUCCESSFUL in 43s`. With the later GET-429 test: 49 tests, 0 failures
  (AccountSessionTest 20, TransportAndRetryTest 15, VerificationAndResetTest 7, EndpointAndStorageTest 6,
  LogPrivacyTest 1).
- CI host job 146288679484 (c8e828e) failed: `:account:test … 49 tests completed, 1 failed`, test name hidden by
  `-q` (the test-report artifact could not be downloaded here: the artifact host is not reachable from this
  container). Locally on the c8e828e code, `./gradlew -q :account:test --rerun-tasks` twice under load: run 1 exit 0,
  run 2 `TransportAndRetryTest > a server that sends one byte at a time is cut off by the hard deadline() FAILED …
  ended after 8439 ms, not after the whole slow body`. A first fix attempt (the deadline also checked after each
  read, the watchdog's `disconnect()` moved to its own thread) did not hold: 5 runs, run 2 failed the same way
  (8436 ms), run 4 failed on a build-script typo of mine (`Unresolved reference 'time'`, fixed before run 5). A
  temporary diagnostic test on that code (25 drip requests, a stack sample from 2 s on; not committed) gave 24 ×
  1203–1353 ms and 1 × 8421 ms; the sample showed the reading thread in `KeepAliveStream.close()` waiting for
  `MeteredStream`'s lock while the JDK's keep-alive cleaner, started by the watchdog's `disconnect()`, read the rest
  of the dripping body under that lock. Fixed in 310a092 (exchange phases: the watchdog acts only before the body,
  the reading thread enforces the deadline in a body, abandoned exchanges are closed off the caller's thread).
  After the fix: the diagnostic with 80 requests → 80 × TIMEOUT, 1204–1422 ms (load average 19.08); then the
  diagnostic was deleted and `./gradlew -q :account:test --rerun-tasks` 5 times → 5 × exit 0, 49 tests, 0 failures,
  38–84 s each (load 12.3–20.0). Slowest test 1.219 s (the drip test).
- The quiet-mode test logging (310a092) printed the failing test and assertion under `-q` in the runs above.

**App glue and the APKs**
- `./gradlew -q :app:assembleDevelopmentDebug` → first: `Configuration with name 'developmentDebugImplementation'
  not found.` Fixed with `configurations.maybeCreate("developmentDebugImplementation")`; then exit 0. APK 42,058,814
  bytes (+2,636,957), 20429 classes. `aapt2 dump permissions` lists `android.permission.INTERNET` for the
  development debug APK.
- `./gradlew :app:testDevelopmentDebugUnitTest --tests '*AccountGlueTest*'` → AccountGlueTest 9 tests, 0 failures
  (16.6 s in the test JVM).
- `./gradlew --max-workers=2 :app:testDevelopmentDebugUnitTest :app:assembleDevelopmentDebug :app:lintDevelopmentDebug`
  (the CI android job's Gradle step) → first run `BUILD SUCCESSFUL in 3m 58s`, 406 tests, 0 failures, 0 errors,
  0 skipped; lint 11 warnings, 3 of them from this branch (`LockedOrientationActivity` and `DiscouragedApi` for a
  portrait `AccountActivity`, `UseKtx` in `AccountGraph.kt`); my first count said 12 because `grep -c '<issue'` also
  matched the report's `<issues>` element. Those 3 were fixed (orientation removed, `prefs.edit {}`);
  the second run (c8e828e code) → `BUILD SUCCESSFUL in 6m 59s`, 406 tests, 0 failures; lint 8 warnings, all in files
  and lines that predate this branch (`OldTargetApi`, `LockedOrientationActivity` and `DiscouragedApi` for
  MainActivity, `PluralsCandidate`, `StaticFieldLeak`, `NotShrinkingResources`, `MissingApplicationIcon`,
  `UseTomlInstead` at build.gradle.kts:131 `junit:junit:4.13.2`).
- `./gradlew --max-workers=2 :account:test :app:assembleDevelopmentRelease :app:assembleDevelopmentDebug` →
  `BUILD SUCCESSFUL in 8m 6s`. Release APK 4,252,715 bytes; `aapt2 dump permissions` on it: no `INTERNET`.
  sha256 at c8e828e: debug `25418475dcd6848bb576e414ceb27031597e529856251a4009ffcbe42cfc40b5`, release
  `55f425552e4b230a1403ee5d16d7e679fcb5aecff018e7af9159b86ed8321a8d` (local, unsigned/debug-signed; not shipped).
- `./gradlew -q :app:dependencies --configuration developmentDebugRuntimeClasspath` shows `project ':account'` and
  `kotlinx-serialization-json:1.13.0`. Per runtime classpath at 46a8993, lines with `project ':account'` (control:
  `project ':core'`): developmentDebug 1 (1), developmentRelease 0 (1), labDebug 0 (1), labRelease 0 (0: no such
  variant resolves `:core` either). An earlier count of mine grepped `project :account` without quotes (Gradle 9
  prints them), which matched nothing; it is not used here.
- `./gradlew -q :app:dependencyInsight --configuration developmentReleaseRuntimeClasspath --dependency
  kotlinx-serialization` → `kotlinx-serialization-core:1.7.3` via `androidx.savedstate:savedstate-android:1.5.0`
  (already shipped before this branch; THIRD_PARTY_NOTICES corrected in e9efd6e).
- At 46a8993 (after the transport fix): `./gradlew --max-workers=2 -q :app:assembleDevelopmentDebug
  :app:assembleDevelopmentRelease` → exit 0 in 109 s. Debug APK 42,058,814 bytes, sha256
  `58b1ea67ce13af72bee4316b9748e54635cbf65fbb8d62d2238c6cdd7b96645c`, `INTERNET` listed; release APK up to date
  (`:account` is not in it), sha256 unchanged `55f425552e4b230a1403ee5d16d7e679fcb5aecff018e7af9159b86ed8321a8d`,
  `INTERNET` not listed.

**Network isolation check (`scripts/check-network-isolation.sh`)**
- With a placeholder allowlist (`NETWORK_ALLOWLIST=…/allow0.txt`) on the debug APK → exit 1, a list of `FAIL N3 …
  the APK defines Landroid/net/http/… (a network package) and it is not in allow0.txt` lines (the D8 stubs), which is
  why `Landroid/net/http/*` and `Landroid/net/ssl/*` are in the allowlist.
- With the committed allowlist, on both APKs (absolute and, after c8e828e, relative paths as CI passes them) →
  `ok [app-development-debug.apk]: N1-N3, N5 (account-module network references: 7, allowlisted third-party: 23,
  INTERNET: 1)`, `ok [app-development-release-unsigned.apk]: not debuggable, no INTERNET, no account client (N4)`,
  `NETWORK ISOLATION: OK (2 APK(s))`, exit 0. Before c8e828e the relative form failed: `! could not unzip …`, exit 1.
  At 46a8993, the CI form on the rebuilt APKs → `scanning app-development-debug.apk (debuggable=1, INTERNET=1, 20431
  classes)`, `ok … (account-module network references: 9, allowlisted third-party: 23, INTERNET: 1)`, release
  `ok … (N4)`, `NETWORK ISOLATION: OK (2 APK(s))`, exit 0 (also with gawk as `awk`).
- `--self-test` → `NETWORK ISOLATION SELF-TEST: OK (14 cases)` (each failing case must fail with its own rule:
  N1 ×5, N2 ×2, N3, N5, N4 ×3, and 2 passing cases). `/nonexistent.apk` → exit 2; a bad argument → usage, exit 2;
  `ANDROID_HOME=/nonexistent` → `BLOCKED: Android SDK not found …`, exit 3.
- CI android job 146288679789 (c8e828e) ran the same step: self-test OK (14 cases), both APKs OK (the same counts),
  but the runner's awk (gawk, by the wording; this container's mawk is silent) printed `awk: warning: escape
  sequence '\.' treated as plain '.'` per case. Fixed in 46a8993 (`[.]`);
  then, with gawk as `awk` (a PATH shim) and with the container's mawk 1.3.4: self-test OK (14 cases), no warning;
  both APKs OK, exit 0.
- `scripts/check-lab-isolation.sh` (unchanged) on the same APKs, at c8e828e and again at 46a8993 → `LAB ISOLATION: OK
  (no lab/helper/app_process/hidden-API symbols in: developmentDebug developmentRelease)`, exit 0.

**Mutation entries (NA1–NA13, NI1–NI3, NG1–NG4)**
`scripts/mutation-smoke.sh` has no option to run a subset: it applies all of its 562 entries, each followed by a
full suite run, which takes many hours here. So a runner (`run-account-mutations.sh`, scratch, not committed) took
the committed `MUTATIONS` array and the three new suite bodies from the script and applied only the WS-ACCOUNT
entries the same way (exact single match, replace, suite must fail, `git checkout` revert checked), in a clean
clone.
- First run, clone at 86fd6d0: baseline `account_suite`, `netiso_suite`, `account_glue_suite` pass; NA1, NA2, NA3
  caught=true reverted=true; NA4 never finished: with the attempt bound removed, the drip test retried forever
  (a stack dump showed it in `readBounded` after more than 10 minutes). The runner was stopped. This led to the
  test timeouts and the clock-linked test sleeper in 310a092 (a lost attempt bound now ends at the budget and fails).
- Second run, a fresh clone at 46a8993 (`git clone --branch claude/android-signin`), finished 00:09 UTC on 2026-12-07:
  `entries in MUTATIONS: 562`; baseline `account_suite: pass`, `netiso_suite: pass`, `account_glue_suite: pass`;
  NA1–NA13 (account_suite), NI1–NI3 (netiso_suite), NG1–NG4 (account_glue_suite): each `caught=true reverted=true`;
  `== exit 0`. The clone's `git status` was clean afterwards. NA4 (attempt bound dropped) is now caught instead of
  hanging; NA13 (the reading thread's deadline check removed) is caught by the drip test.

**Other scripts**
- `scripts/test-protocol.sh` at 46a8993 → exit 0 in 529 s: vector freshness OK (all generated sets up to date);
  `== Kotlin (:protocol, :core, :account)` passed (no failure output; `-q`); Swift package (toolchain found in
  `~/swift-*`): 269 + 151 + 23 + 11 + 26 tests passed; differential `4041 checks, 0 failures`, its self-tests
  `detected`.

**CI runs (GitHub Actions on the branch)**
- 86fd6d0: host 146286472868, android 146286472841, iOS 146286472551: cancelled (superseded by the next push).
- c8e828e (run 47714834839): host 146288679484 failure (the drip test, above); android 146288679789 success;
  iOS 146288679882 success.
- 46a8993 (run 47718106127, the transport fix, NA13 and the gawk fix): host 146299082786 success (its log shows
  `== Kotlin (:protocol, :core, :account)`); android 146299082432 success (`NETWORK ISOLATION SELF-TEST: OK (14
  cases)`, debug APK 20431 classes, account-module references 9, allowlisted third-party 23; release N4 ok;
  `NETWORK ISOLATION: OK (2 APK(s))`; no awk warning); iOS 146299082908 success.
- 7997625 (this record) and the correction after it change only `docs/**`, which the workflow's `paths-ignore`
  skips: no CI run for them (`gh api …/actions/runs?branch=claude/android-signin` lists 46a8993 as the latest run).
  46a8993 is the last commit with code or scripts.

## 3. Not run / not verified
- Nothing on a phone or emulator: the screens were never seen running; Keystore, StrongBox and the no-backup
  directory behaviour on a real phone are not verified (host tests use `FakeAndroidKeyStore`, plain in-memory keys).
- No real account server: WS-ADMIN's Go server was not started here; the client was tested against
  `FakeAccountServer` (a JDK `HttpServer` written from the contract at c7a1fe3, strict field sets). Behaviour of the
  real server (status codes per operation, `Retry-After`, lockout) is taken from the contract and its Go source as
  read, not observed.
- The transport ran only on the JDK's HttpURLConnection (host tests). Android's HttpURLConnection is a different
  implementation; timeouts, the watchdog's close and `Connection: close` there are not verified. Only a body that
  drips is tested; a server that drips its status line or headers (the watchdog's part) is not.
- No TLS against a real certificate (the fake server is plain HTTP on 127.0.0.1; a TLS failure is tested with an
  `https://127.0.0.1` address whose socket answers in plain HTTP: reported as TLS, not repeated).
- `scripts/mutation-smoke.sh` as a whole: not run (562 entries, many hours here; no subset option). Only the new
  entries were run, by a runner that takes the committed `MUTATIONS` array and suite bodies (section 2). A scratch
  check over the whole array at 46a8993 found every entry's target text exactly once in its file (`entries=562
  unique=562 other=0`), so no older entry lost its target to this branch; whether the older entries are still caught
  was not run.
- Lab builds: not checked by the new script (out of scope; see section 5).
- `scripts/test-protocol.sh` end to end ran (section 2); `scripts/doctor.sh` was not run in this workstream.

## 4. Contract gaps (for WS-ADMIN, through the coordinator)
1. **A lost refresh answer ends the session.** Both tokens rotate and a reused refresh token revokes the session.
   If the refresh request reaches the server but its answer is lost (mobile networks), the phone still holds the old
   token, and its next refresh is treated as theft: the person is signed out. The client never repeats a refresh
   POST on its own, but the next refresh after a network loss will hit this. Proposal: a short grace (for example
   accept the just-rotated token once within 30–60 s from the same installation id and answer with the same new
   pair), or an idempotency key on `/token/refresh`.
2. **`Retry-After` is not in the OpenAPI document.** The coordinator's note says 429 `rate_limited` carries it; the
   client honours it (shown, and enforced for emails), but the contract should declare the header.
3. **The resend limits (60 s, 5 per hour per address) are not in the contract.** The answer is a generic 202 by
   design; the client mirrors the numbers. If the server's values change, the client only learns through a 429.
   Proposal: publish them (for example with `GET /v1/public/legal` or a settings endpoint; they are global, so no
   enumeration risk).
4. **Error statuses per operation are not enumerated** in the OpenAPI document (which of 401 `invalid_credentials`,
   401 `unauthenticated`, 403, 404 `token_invalid`, 409, 422 each route returns). The client's mapping follows
   `customer.go` at c7a1fe3 (for example deletion with a wrong password: 401 `invalid_credentials`, read in
   `checkCustomerPassword`); a test against the real server is still needed.
5. **`email` of `/login` has no `maxLength`** (sign-up and resend have 254).
6. **Emailed links are web-only** (`https://<domain>/my/verify#t=…`, `/my/reset#t=…`); the app takes a pasted link.
   App links need the final domain (D24) and a `/.well-known/assetlinks.json` on it.
7. (Not a gap, recorded) Lockout and a wrong password give the same 401 `invalid_credentials` on purpose; the app
   says both.

## 5. Overlaps and merge notes for the coordinator
- **`claude/audio-r2-lab` — now in `main`** (first check: not on the remote, `unknown revision`; checked again
  2026-12-07: `origin/claude/audio-r2-lab` 323c35c, merged into `main` by de38078; `main` is now e5e6cc6). This branch
  was not updated from `main` (see the last point).
  - **The CI will fail after a merge as things stand.** `main`'s `scripts/check-lab-isolation.sh` now runs
    `aapt2 dump permissions` on the development debug and release APKs and prints `FAIL [<variant>]: declares
    android.permission.INTERNET (only the lab flavor may, for its loopback socket)`. This branch's development
    debug APK declares `INTERNET` (`aapt2 dump permissions` above), so the LAB-001 step of the android job fails on
    the merged tree. Established by reading the script and the aapt2 output; the merged tree was not built here.
    `check-lab-isolation.sh` is not edited here. Suggested resolution at merge: the lab check keeps its `INTERNET`
    rule for developmentRelease (and any production flavor) and leaves developmentDebug to
    `check-network-isolation.sh`, which allows `INTERNET` in a debuggable APK only together with the account client
    (N5), only `:account` referencing network APIs (N1, N2), and no `INTERNET` in a non-debuggable APK (N4).
  - **PRIVACY_DATA_MAP will contradict itself after a merge.** `main`'s scope bullet "No IP egress off the phones. No
    development-flavor manifest declares `INTERNET` …" and its audio r2 U2 risk text ("fails if a development APK
    declares it") against this branch's added bullet (the development debug build declares `INTERNET` for sign-in).
    Additions-only here, so the coordinator words the merged text. Ids do not collide (`main` uses up to G25 and
    RG19; this branch adds G26–G30 and RG20).
  - **Textual conflicts:** `git merge-tree --write-tree --name-only origin/main HEAD` → exit 1, `CONFLICT (content):
    Merge conflict in scripts/mutation-smoke.sh` only (3 hunks: the new suite functions and `blocked_reason`, the end
    of the `MUTATIONS` array, the baseline suite list; both sides' lines are needed). `.github/workflows/ci.yml` and
    `docs/PRIVACY_DATA_MAP.md` merge without conflict.
  - A lab APK would fail N1 of `check-network-isolation.sh` (its helper bridge uses `java.net.Socket` over loopback);
    the new check is run on development APKs only.
  - Why `main` was not merged into this branch: it would bring the `INTERNET` rule above into this branch and turn
    its CI red with a check this workstream may not edit.
- **`claude/ws-u-ui-android`** (not in `main`; checked again 2026-12-07 at 13473ec) also creates
  `apps/android/app/src/developmentDebug/AndroidManifest.xml` and edits `MainActivity.kt`, `app/build.gradle.kts` and
  `scripts/mutation-smoke.sh`. `git merge-tree --write-tree --name-only origin/claude/ws-u-ui-android HEAD` →
  `CONFLICT (content)` in `apps/android/app/build.gradle.kts`, `CONFLICT (add/add)` in the developmentDebug
  `AndroidManifest.xml` (both manifests' contents are needed) and `CONFLICT (content)` in `scripts/mutation-smoke.sh`;
  `MainActivity.kt` merges. Mutation targets of this branch in `MainActivity.kt`: none (the account tab is not a
  mutation target; KE11–KE19 and KB43 texts are unchanged).
- `docs/workstreams/README.md` has no WS-ACCOUNT row (shared doc; left to the coordinator).

## 6. Open questions (owner / coordinator)
1. When may a store (release) build carry `INTERNET` and sign-in? Today N4 fails any non-debuggable APK with it.
2. The production `simcompanion.accountBaseUrl` once the server and domain exist (owner actions, D24 (4)).
3. `setUnlockedDeviceRequired` on the refresh key: try on phones with and without a secure lock screen first.
4. Should the app offer the sign-up `referral_code` (reseller flow, D24 (7))? Not offered now.
5. The Persian strings need a native review (marked as draft).
