# WS-ACCOUNT — Customer sign-in in the Android gateway app (D24 item 9)

- **Branch:** `claude/android-signin`, from `origin/main` 0a71c76 (2026-12-06). `origin/main` a750b78 was merged in
  by 7133d24 (2026-12-07, review round 1, a normal merge at the coordinator's request; section 7). Not merged into
  `main`: that waits for the owner (ADR-0013). Nothing installed on a phone. Design:
  `docs/adr/ADR-0013-android-account-signin.md` (PROPOSED).
- **Contract:** WS-ADMIN's customer API on `origin/claude/admin-panel`, built against commit
  `c7a1fe37f6cf8e5ac2b8623e02be73fc561d0b32` (`services/api/openapi/openapi.yaml`,
  `services/api/internal/server/openapi_customer.go`), as the coordinator asked. `services/`, `apps/admin/` and
  `infrastructure/` were read, never edited.
- **Status words:** IMPLEMENTED; BUILD_VERIFIED (development debug, development release and lab debug APKs, this
  container);
  AUTOMATED_TEST_VERIFIED on the host only (JVM and Robolectric tests, the dex check, mutation entries). Nothing is
  DEVICE_VERIFIED; no real account server was used.

## 1. What was built

| Part | Files |
|---|---|
| `:account` module (pure Kotlin/JVM, the only code that may use the network) | `apps/android/account/**`, `include(":account")` in `apps/android/settings.gradle.kts` |
| Android glue, development debug builds only | `apps/android/app/src/developmentDebug/**` (manifest with `INTERNET` and the non-exported `AccountActivity`, network security config with loopback cleartext, `gateway/account/*.kt`, `values/strings_account.xml`, `values-fa/strings_account.xml` marked DRAFT FOR NATIVE REVIEW) |
| Main source set | `AccountEntry.kt` (finds the activity by class name), `MainActivity.kt` (a third tab that only starts it; never selected), `res/xml/network_security_config.xml` (no cleartext, system CAs), `AndroidManifest.xml` (`networkSecurityConfig`), `app/build.gradle.kts` (`developmentDebugImplementation(project(":account"))`; since round 1 the server address is the `:account` property `-Psimcompanion.accountBaseUrl`, compiled into `:account`, empty by default) |
| Host tests | `apps/android/account/src/test/**` (72 JUnit 5 tests at aeabe72, fake HTTP server on 127.0.0.1), `apps/android/app/src/testDevelopmentDebug/**/AccountGlueTest.kt` (11 Robolectric tests) |
| Dex and permission checks | `scripts/check-network-isolation.sh` (N1–N10 and NL since round 1, `--self-test` 88 cases), `scripts/network-isolation-allowlist.txt` (37 exact classes), `scripts/check-lab-isolation.sh` (rewritten in the merge at the coordinator's request: P1, P2, L1, L2, A1, `--self-test` 30 cases) |
| CI and scripts | `scripts/test-protocol.sh` (`:account:test`), `.github/workflows/ci.yml` (android job: both checks' self-tests, the lab check, then the network check on the three APKs), `docs/CI.md`, `scripts/mutation-smoke.sh` (NA1–NA25, NI1–NI25, NG1–NG6) |
| Docs | ADR-0013, `docs/PRIVACY_DATA_MAP.md` (G27–G31, renumbered after `main`'s G26; RG20; the egress bullet rewritten per variant in the merge at the coordinator's request; an RG17 sub-bullet), `docs/THREAT_MODEL.md` (TB6, T14), `THIRD_PARTY_NOTICES` (kotlinx-serialization 1.13.0 now shipped in development debug builds), `docs/workstreams/README.md` (the WS-ACCOUNT row) |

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
  was not run. Round 1 (section 7): the same holds after the merge (`entries=732 ids=732 ok=732 other=0`); only the
  new or changed entries were run.
- In round 1, `:app:lintDevelopmentDebug` ran; lint of the lab and release variants did not. The release APK gets N4,
  N8, N9 and N10 only: it has no `INTERNET` and no account client, so N1–N3, N6 and N7 are not applied to it by design.
- Lab builds: checked by both scripts since round 1 (NL, P1, A1); nothing of the lab ran on a phone here.
- How Android's `HttpURLConnection` handles a fixed-length streamed POST (no resend, a 401 body, the Content-Type of a
  POST without a body) is UNKNOWN until a phone run (review round 1, MINOR 8); the JDK behaviour is pinned by tests.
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
- **Resolved in review round 1 (section 7):** `origin/main` a750b78 is merged in (7133d24); the lab check's blanket
  `INTERNET` rule is replaced by an exact permission list per variant, the PRIVACY_DATA_MAP egress bullet is rewritten
  per variant, `mutation-smoke.sh` keeps both sides, and the lab APK is checked by `check-network-isolation.sh` (NL).
  The notes below are the state before that merge, kept as written.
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
- `docs/workstreams/README.md` had no WS-ACCOUNT row; added in the merge (7133d24) at the coordinator's request.

## 6. Open questions (owner / coordinator)
1. When may a store (release) build carry `INTERNET` and sign-in? Today N4 and P1 fail a development release APK with
   it.
2. The production `simcompanion.accountBaseUrl` once the server and domain exist (owner actions, D24 (4)).
3. `setUnlockedDeviceRequired` on the refresh key: try on phones with and without a secure lock screen first.
4. Should the app offer the sign-up `referral_code` (reseller flow, D24 (7))? Not offered now.
5. The Persian strings need a native review (marked as draft).

## 7. Review round 1 (coordinator review of 05a31ee, 2026-12-07)

Every finding was fixed on this branch; `origin/main` (a750b78) was merged in with a normal merge commit. Nothing was
pushed to `main`, nothing force-pushed.

**Commits:** efb18e1 (client and glue fixes), 7133d24 (merge of `origin/main` a750b78, with the lab check rewrite, the
PRIVACY_DATA_MAP egress bullet and the README row), eac9d20 (network isolation rules N6–N10, NL, exact allowlist, lab APK
in CI), 63dd2ac (mutation entries), aeabe72 (ADR-0013, THREAT_MODEL, PRIVACY_DATA_MAP RG20, CI.md), then this record.

| Finding | What changed | Where it is tested |
|---|---|---|
| MAJOR 1 (telephony, link or pairing code could send data through `:account`) | (i) N6: no class outside the account and glue packages references or names an account or glue class (only `AccountEntry`'s exact activity name); (ii) N7: the glue references, of first-party code, only `:account`, itself, `R` and `BuildConfig`, and no telephony, provider, Bluetooth, `android.os.Build`, location, media, database, `Intent`, content resolver, clipboard, package manager, reflection, system-service call or such strings; N2 also refuses reflection and Android or first-party names in `:account`; (iii) `HttpTransport`, `HttpRequest`, `UrlConnectionTransport`, `AccountRoutes`, `RetryPolicy`, `AccountApi` and `ServiceEndpoint.release`/`parse` are `internal`; the transport sends only the account API's table (method, path, bearer, body fields, value length); the release address is compiled into `:account` from `-Psimcompanion.accountBaseUrl`, and the only other endpoint the app can make is a development server on 127.0.0.1, localhost or 10.0.2.2; (iv) self-test cases for each rule, including the three plants; (v) ADR-0013 §1 and T14 say what the checks enforce and list what they cannot see | `--self-test` (88 cases), the three APKs, plants below, NI1–NI25 |
| MAJOR 2 (a refresh ends the session only on `refresh_invalid`) | `AccountSession.grant`: only `SessionEnded` ends it | AccountSessionTest: 403, 404, 408, 401 without a body, 401 `unauthenticated` and 422, 429, closed port, timeout, network/server failure |
| MINOR 3 | NA14–NA17 add Network, RateLimited, Refused or Unauthenticated to the session-ending branch | mutation run below |
| MINOR 4 | N8 reads the network security config the manifest names with `aapt2 dump xmltree` | self-test, plants below |
| MINOR 5 | N9: dexdump exit status per dex, class count against `class_defs_size`, no other code files in the APK; exit 3 when dexdump is missing | self-test (fake dexdump), plants below |
| MINOR 6 | The stored session (format v2) holds its server's origin; a client for another origin deletes it unsent; the development server cannot change while signed in or before the state is known | AccountSessionTest (2 origin tests), EndpointAndStorageTest (v1 rejected), `theDevelopmentServerCannotBeChangedWhileSignedIn`, NA20, NG5 |
| MINOR 7 | A seal failure after a refresh or a sign-in signs the new server session out with its access token, deletes the record and signs the phone out | 2 AccountSessionTest cases, NA21 |
| MINOR 8 (unverified) | Every POST uses `setFixedLengthStreamingMode` (`PostMode.FIXED_LENGTH`); the JDK facts are pinned by host tests; **Android's behaviour is UNKNOWN until a phone run**. Contract gap 1 (grace or idempotency key) stays a server question (section 4) | TransportAndRetryTest (POST sent once in either mode; the 401 body lost when streamed), NA19 |
| MINOR 9 | N10 (variant from the file name, checked against package and debuggable flag), NL and N1 for the lab APK, N1 gains DownloadManager, MediaPlayer/MediaExtractor/MediaMetadataRetriever/AsyncPlayer, `android.net.Network` and others, the allowlist takes exact descriptors only (27 D8 stubs listed), ADR-0013 lists the limits | self-test, the three APKs |
| NIT 10–14 | notice when the record becomes unreadable; generation check on the second 401; a sign-up refused for old legal versions reloads them and asks again; no body where the contract has none; the access token's lifetime counts from the request start | NA25, NA22, NG6, NA24, NA23 and their tests |
| Merge | `scripts/check-lab-isolation.sh` rewritten (P1 exact permissions per variant, P2, L1, L2, A1, positive controls, `--self-test`); PRIVACY_DATA_MAP egress bullet rewritten per variant (App Group sentence kept), RG17 gains a sub-bullet; `scripts/mutation-smoke.sh` both sides kept; README row | below |

**Commands and real results (2026-12-07 UTC, this container, no device).** Gradle with `--no-daemon --max-workers=2`
from `apps/android`, `ANDROID_HOME=/root/android-sdk`; the container was shared (load average about 12 on 4 CPUs).
- Merged-tree APKs before the merge commit (7133d24's tree): the old `check-network-isolation.sh` passed the two
  development APKs (debug 20468 classes, 9 account references, 23 allowlisted; release 2985 classes) and failed the
  lab APK (N5, and N1 on `gateway/lab/HelperBridge` and `lab/helper/HelperMain$Server`, the loopback helper socket):
  the reason for the lab rules (NL). `aapt2 dump permissions` gave the three lists now pinned in P1.
- New `check-network-isolation.sh` with a one-line placeholder allowlist on the three APKs → exit 1, `FAIL N3` for
  exactly the 37 classes now listed (27 D8 stubs in `android.net.http`/`.ssl`/`.nsd`, each `PUBLIC SYNTHETIC` with
  only `<clinit>`, checked in the dex; 10 library classes); no N1, N2, N6 or N7 failure.
- Verification run at aeabe72 (`r1/verify.sh`, scratch), each a fresh execution (test results rewritten during the
  run):
  - `:account:test` → exit 0, 72 tests, 0 failures, 0 errors, 0 skipped (5 classes);
  - `:app:testDevelopmentDebugUnitTest` → exit 0, 428 tests, 0 failures (41 classes; AccountGlueTest 11);
  - `:app:testLabDebugUnitTest` → exit 0, 431 tests, 0 failures (43 classes);
  - `:app:assembleDevelopmentDebug :app:assembleDevelopmentRelease :app:assembleLabDebug` → exit 0; sha256 debug
    `ba6afc125b20242c7a21b8c0b4d4b8f80c7f63b93a9f4204a6aa26e5dc0c42e7`, release
    `cf8bc9b510efbc6838d83bffb76e54bf11717b9723db1887ac4b7f908e5be155`, lab
    `39bd010841cde4d3c104d6ba410a9338028f6525e96945fa15f6f0123cad21c3` (local, not shipped);
  - `:app:lintDevelopmentDebug` → exit 0;
  - `scripts/check-network-isolation.sh --self-test` → `NETWORK ISOLATION SELF-TEST: OK (88 cases)`, exit 0;
  - `scripts/check-network-isolation.sh` on the three APKs → debug `ok … N1-N3, N6, N7, N5 (network references:
    account 9, lab 0, allowlisted third-party 23; INTERNET: 1)` and N8 ok; release `no INTERNET, no account client
    (N4)` and N8 ok (`res/8G.xml`: the release build shortens resource paths, so N8 resolves the file through the
    resource table); lab `ok … N1-N3, N6, N7, NL (account 0, lab 9, allowlisted third-party 23; INTERNET: 1)` and N8
    ok; `NETWORK ISOLATION: OK (3 APK(s))`, exit 0 (again after the lab check rebuilt the APKs: the same);
  - `scripts/check-lab-isolation.sh --self-test` → `LAB ISOLATION SELF-TEST: OK (30 cases)`;
  - `scripts/check-lab-isolation.sh` → P1/P2 ok for the three variants (17, 16 and 17 permission lines), L1/L2 ok
    for both development variants, L1 and L2 controls found in labDebug, A1 ok for developmentRelease and labDebug,
    A1 control found in developmentDebug, `LAB ISOLATION: OK`, exit 0, 46 s;
  - `scripts/test-protocol.sh` → exit 0 in 195 s: vectors up to date; the media playout trace step (from `main`)
    printed its gate decision `GATE: FAIL (13 bounds): U7 is not started`, which is that step's report, not a
    failure of the script; `== Kotlin (:protocol, :core, :account)` passed; Swift 270 + 251 + 76 + 11 + 27 tests
    passed; differential `4101 checks, 0 failures`, its three self-tests `detected`;
  - a scratch check over `MUTATIONS` after bash unescaping → `entries=732 ids=732 ok=732 other=0` (every ID unique,
    every target exactly once in its file, by line and by occurrence).
- Mutation entries, from a fresh clone at 63dd2ac (`run-account-mutations.sh CLONE SDK '^(NA10|NA1[4-9]|NA2[0-5]|NI[0-9]+|NG[456])$'`,
  scratch; the same mechanics as `mutation-smoke.sh`): baseline `account_suite`, `netiso_suite`,
  `account_glue_suite` pass; NA10, NA14–NA25, NI1–NI25, NG4–NG6 each `caught=true reverted=true`; `== exit 0`.
  The clone was deleted afterwards.
- MINOR 5 plants on the development debug APK, with a fake SDK whose `dexdump` wraps the real one: exits 1 after
  `classes3.dex` → `FAIL N9 … dexdump exited 1 on classes3.dex`, `NETWORK ISOLATION: FAIL`, exit 1; drops the last
  class of `classes2.dex` and exits 0 → `FAIL N9 … dexdump listed 110 of 111 classes in classes2.dex`, exit 1; an SDK
  without `dexdump` → `BLOCKED: no build-tools dexdump/aapt2 …`, exit 3; the same fake SDK without a plant → OK,
  exit 0.
- The reviewer's plants, retried in a fresh scratch clone at aeabe72 (`r1/plants.sh`, scratch: each plant applied,
  the APK built with `./gradlew --no-daemon --max-workers=2 -q`, `scripts/check-network-isolation.sh` run on it, the
  plant reverted and the clone checked clean; 2026-12-07 02:21–02:27 UTC). The clone was deleted afterwards.
  - control (no plant): development debug and lab debug built, exit 0; check exit 0, `NETWORK ISOLATION: OK (2 APK(s))`.
  - MAJOR 1 (a) as planted by the reviewer (a developmentDebug class in `gateway/telephony/sms` building an
    `HttpRequest` and sending `{"sms":…}` through `UrlConnectionTransport`): `:app:assembleDevelopmentDebug` exit 1,
    `Cannot access 'class UrlConnectionTransport : HttpTransport': it is internal in file` (and the same for
    `HttpRequest` and `HttpMethod`).
  - MAJOR 1 (a) through the public API instead (`gateway/telephony/sms/SmsUpload` passing an SMS body to
    `AccountClient.session.signIn`): build exit 0; check exit 1, three `FAIL N6 … SmsUpload; (outside the account and glue
    packages) references Lcom/example/simcompanion/account/…` (`AccountClient`, `AccountSession`, `Outcome`).
  - MAJOR 1 (b) (`gateway/link/AccountHook` in the main source set calling
    `Class.forName("com.example.simcompanion.account.UrlConnectionTransport")`): build exit 0; check exit 1,
    `FAIL N6 … AccountHook; (outside the account and glue packages) names the account client:
    "com.example.simcompanion.account.UrlConnectionTransport"`.
  - MAJOR 1 (c) (`TelephonyManager.simOperatorName` and `Build.MODEL` added to the User-Agent in `AccountGraph`):
    build exit 0; check exit 1, `FAIL N7 … AccountGraph; references Landroid/telephony/`, `… references
    ;.getSystemService:`, `… references Landroid/os/Build;`.
  - MINOR 4, development debug: `<certificates src="user"/>` added → `FAIL N8 … certificates src=user`; a fourth
    cleartext domain `api.example.com` → `FAIL N8 … cleartext domains '10.0.2.2 127.0.0.1 api.example.com
    localhost', expected '10.0.2.2 127.0.0.1 localhost'`; `debug-overrides` with user CAs → `FAIL N8 … element
    debug-overrides …`, `… element trust-anchors under debug-overrides`, `… certificates src=user`. Each check exit 1.
  - MINOR 4, lab debug (the main config's base-config set to `cleartextTrafficPermitted="true"`): build exit 0;
    check exit 1, `FAIL N8 [app-lab-debug.apk …]: … base-config cleartextTrafficPermitted=true`.
  - MINOR 5: the fake-dexdump runs above (exit 1, exit 1, exit 3, control exit 0).

**Not run in round 1:** anything on a phone or a Mac; a real account server or TLS; `scripts/mutation-smoke.sh` as a
whole (732 entries; only the entries above were run, the rest target-checked); lint of the lab and release variants;
`scripts/doctor.sh`. Android's handling of a fixed-length streamed POST stays UNKNOWN (MINOR 8).

**CI:** pushed 05a31ee..3fe7550 to `claude/android-signin` (nothing pushed to `main`, no force-push). Run
47735826795 (push, head 3fe7550) → success: job 146355539177 host tests → success; job 146355539395 Android → success
(its log: `LAB ISOLATION SELF-TEST: OK (30 cases)`, `LAB ISOLATION: OK …`, `NETWORK ISOLATION SELF-TEST: OK (88
cases)`, the three APKs ok as above, `res/8G.xml` for release, `NETWORK ISOLATION: OK (3 APK(s))`); job
146355539468 iOS → success. This record's own CI note is a docs-only commit, which the workflow skips
(`paths-ignore`).
