# Continuous integration (GitHub Actions)

Owner decision D19 item 2 (2026-12-04): automatic builds and tests on GitHub Actions, within the existing quota and
at no extra cost; not included: paid runs, store publication, release signing keys. Later the same day the owner
made the repository **public** ("ریپو پابلیک کردم").

## What runs (`.github/workflows/ci.yml`)
| Job | Runner | Time limit | What it does |
|---|---|---|---|
| `host` | `ubuntu-24.04` (x64, standard) | 30 min | `scripts/test-protocol.sh` (vector freshness, Kotlin `:protocol` `:core`, Swift 6.3.3 package tests on Linux, Swift codegen check, differential test with the official Python runtime); `scripts/test-secure-session.sh` (`cargo test --locked --release`, `cargo deny --locked check`); `scripts/generate-secure-bindings.sh --check`; `:securesession:test`; the SIM-CONTROL reports' `--self-test` (`sim-control-report.py`, `sim-control-preflight-report.py`, synthetic lines) and `scripts/check-sim-control-cases.sh` (the run scripts' case lists under zsh, installed with apt; and `sim-control-run.sh`'s line tag: only its `line_hash` function, in `zsh -f` under `umask 022` with a temporary HOME and the fictional number +1 202 555 0123, checked to be an HMAC-SHA256 tag under a key file of mode 600, never the plain sha256 prefix, printing nothing of the number or the key; and `scripts/check-line-tag-withheld.sh`, on the tree and on a temporary repository with fictional values); the ADR-0009 run report's `--self-test` (`scripts/mac/lk1-background-report.py`, report version 2 and the iPhone capture filter `lt1-ios-filter.awk`, synthetic lines) and `scripts/mac/zsh-self-test.zsh` (the run scripts' zsh behaviours: MINUTES checks, the capture's filter guard, `lk1-background-run.sh`'s capture check; copies of the scripts in a temporary directory with stubs for `pkill`, `pgrep`, `idevicesyslog`, `adb` and `sleep`, nothing reaches a phone); BAT-1: `scripts/mac/lk1-battery-report.py --self-test` (synthetic records and lines; the shared fixtures `tests/fixtures/battery-history/`), `zsh -n scripts/mac/lk1-battery-readback.sh`, `bash -n scripts/mac/check-release-clean.sh`; ADR-0014 S1: `scripts/brand/validate.py --all` (the brand files, the placeholder against today's ids) and `--self-test` (synthetic bad brands, `tests/fixtures/brands/`); `scripts/test-protocol.sh` also runs `:synthrun:test` |
| `android` | `ubuntu-24.04` | 30 min | Android SDK `platforms;android-37.2`, `build-tools;36.0.0`; `:app:testDevelopmentDebugUnitTest :app:assembleDevelopmentDebug :app:lintDevelopmentDebug`; prints the APK's sha256; `scripts/check-lab-isolation.sh`; BAT-1 `scripts/mac/check-release-clean.sh` (builds developmentRelease and developmentDebug: no battery-run history, series extra or exact-alarm permission in the release APK, the debug APK as positive control). The APK is built **without** the Rust `.so` (that library is built on the Mac by `scripts/mac/build-secure-android.sh`) and is not uploaded |
| `ios-simulator` | `macos-26` (arm64, standard) | 45 min | `scripts/mac/build-secure-xcframework.sh --test` (Rust for macOS, iOS device and iOS simulator arm64; the Swift binding's tests); `swift test` of `apps/ios` on macOS; `scripts/build-ios.sh simulator debug` (unsigned Debug build) with the runner's default Xcode (26.6 on image 20261130; the project pins 27.2 and needs 26.0 or later, so the script warns and the result is recorded with the version) |

- Triggers: a push to `main` or to a workstream branch `claude/**`, a pull request, or a manual run; commits that change
  only `docs/`, `evidence/` or Markdown files do not start a run. A newer push to the same branch cancels the older
  run.
- Permissions: `contents: read` only; the checkout does not keep its token (`persist-credentials: false`); no secrets
  are used, so a pull request from a fork gets nothing it could leak.
- Pinned inputs: every action by commit SHA (checkout v7.0.1, setup-java v6.3.0, upload-artifact v7.0.2); Swift 6.3.3
  and cargo-deny 0.22.3 by sha256; Rust 1.97.0 (`docs/toolchain-lock.md`); JDK 21 (Temurin); Gradle through the
  committed wrapper; Gradle caches by `setup-java` (`cache: gradle`).
- Artifacts: test results and lint/test reports only (`host-test-reports`, `android-reports`, `ios-build-info`),
  **kept 7 days**. No APK, IPA, xcframework, key or log of a device run is uploaded.
- Never in CI: signing identities, release or store builds, store uploads, release keys, anything on a phone. CI
  results are host and build evidence only; they are never device or G1/G2 device evidence.

## No UI screenshots in CI (owner decision D28, 2026-12-07)
CI takes **no UI screenshots**. The owner answered the D17 plan's question 12 on 2026-12-07 (D28): «عکس صفحه در ci
گرفته نشه», "do not take screenshots in CI" (the last two words were typed on an English keyboard layout as
`'vtji kai`). The optional U12 workflow `ui-screenshots.yml` (manual start, iOS simulator pictures of the sample phone)
was therefore removed from claude/ws-u-ui before that branch is merged, so it never reaches the default branch and
cannot be dispatched. `ci.yml` is the only workflow, and none of its steps takes a screenshot.
- `scripts/ci/ios-ui-screenshots.sh` stays in the repository as a **local Mac tool only**: nothing in CI calls it. A
  person may run it on their own Mac with Xcode after `scripts/build-ios.sh simulator debug`; it makes its own iPhone
  simulator, captures the sample phone (made-up data, no command path, the sample banner on every screen) in the four
  languages of owner decision D34 (en, ar, fa, tr) at the default text size and at AX5, writes `<lang>-default.png` / `<lang>-ax5.png` and `MANIFEST.txt`
  into the folder given (default `build/ui-screenshots`, not tracked) and deletes the simulator. It uploads nothing.
- Its pictures are review material only: never evidence of function, never DEVICE_VERIFIED (the simulator has no
  Bluetooth link, no Android phone and no SIM). The non-English text in them is a draft that needs native review,
  except Persian, which the owner accepted as is on 2026-12-07 (D28) and checks in use (`docs/l10n/REVIEW.md`).

## Quota and cost (GitHub docs, read 2026-12-04 from the `github/docs` sources)
- Standard GitHub-hosted runners are **free in public repositories** (`content/billing/concepts/product-billing/
  github-actions.md`: "Public repositories: This usage remains free"). Since the repository is public, these jobs use
  no paid minutes.
- For the record, if the repository becomes private again: GitHub Free includes **$12 of compute per month** and 500 MB
  of artifact storage (`data/reusables/billing/actions-included-quotas.md`); a Linux 2-core minute costs $0.006 and a
  macOS standard minute $0.062 (`data/reusables/billing/actions-standard-runner-prices.md`), each job rounded up to
  whole minutes; with no payment method on file, usage is blocked once the included amount is used; with one,
  further use is billed unless an Actions budget stops it. A private repository would then need the macOS job
  restricted (manual or twice a month) to stay inside $12.
- Limits: a job on a GitHub-hosted runner may run at most 6 hours (`content/actions/reference/limits.md`); the jobs
  here stop much earlier (30/30/45 min). Artifact retention can be 1 to 90 days (upload-artifact README); 7 is used.
- From this cloud session the Actions API (`/actions/...`) and the account's billing pages are not reachable through
  the session's proxy; run results are read through the commit check-runs API (`repos/pc30cc/Simist/commits/<sha>/
  check-runs`), which gives each job's conclusion and start/end times but not its log.

## Runs (TEST_RESULTS rows, host G)
- Run 1 on 2628440 (TR #127): host and android success; ios-simulator failed at the x86_64 link of a generic simulator
  build (the xcframework has one simulator slice). Fixed in c500018 (`build-ios.sh` builds `ARCHS=$(uname -m)`).
- Run 2 on c500018 (TR #128): all three jobs success (host 8 min 24 s, android 2 min 31 s, ios-simulator 8 min 15 s).
- Run 3 on 6347b04 (TR #132): all three jobs success (host 5 min 37 s, android 2 min 6 s, ios-simulator 8 min 3 s);
  the iOS app's key-lifetime and replay-probe changes compile.
- Run on the WS-L branch, 8955d95 (Actions 47402290032; TR #139): all three jobs success; the ios-simulator job
  compiles `L2CAPChannelTransport.swift`.
- Run 5 on cdc69ec (Actions 47402412280; TR #136): all three jobs success.
- Run on e13811f (Actions 47403962016, scripts only): all three jobs success (host 6 min 52 s, android 2 min 14 s,
  ios-simulator 8 min 49 s).
- Run on ab6f0c7 (Actions 47405816466; TR #141): android and ios-simulator success (the iOS transport's flushed close
  compiles); host **cancelled** by the next push, as configured.
- Run on 158231c (Actions 47407121923; TR #141): all three jobs success (host 8 min 27 s, android 2 min 22 s,
  ios-simulator 7 min 24 s): ab6f0c7 and the WS-L merge together.
- Run on d53cd60 (Actions 47414424457; TR #144): all three jobs success (host 7 min 58 s, android 2 min 50 s,
  ios-simulator 6 min 3 s): the WS-C merge (85cdcfd) and the log-privacy test fix (ab60fd9). The WS-C branch's own
  run on 5fa6819 had failed on that flaky test (#142).
- Run on c3b0da4 (Actions 47416731428): android and ios-simulator success; host **failure** before any test ran:
  Maven Central answered HTTP 429 to Gradle (infrastructure, not code). Not re-run: the next push covered it.
- Run on 8872a74 (Actions 47419199812; TR #145): all three jobs success, the WS-I merge (CallKit, notifications,
  phone and messages screens compiled by the simulator build).
- Logs: once the repository was public, the job logs could be read with `gh api repos/pc30cc/Simist/actions/jobs/<id>/logs`
  from this session; results are recorded from those logs and the check-runs API.

## Admin panel workflow (`.github/workflows/admin.yml`, WS-ADMIN, D24)
Runs only when `apps/admin/**`, `services/**`, `infrastructure/**`, `scripts/admin-e2e.sh` or the workflow itself
change; `ci.yml` ignores those paths, so admin-only commits do not start the mobile jobs and mobile-only commits do
not start the admin jobs (a commit touching both starts both). `contents: read`, no secrets, nothing uploaded.
| Job | Runner | Time limit | What it does |
|---|---|---|---|
| `api` | `ubuntu-24.04` + PostgreSQL 18.7 service | 15 min | `go vet`, `gofmt -l`, `go test -race` with `REQUIRE_DB=1` (integration tests on the service database, OpenAPI freshness), static build |
| `web` | `ubuntu-24.04` | 15 min | Node 26.14.0 LTS by sha256; `npm ci`, `npm audit --omit=dev --audit-level=high`, ESLint, `tsc`, unit tests, `next build`; `docker compose config` with `.env.example` |
| `e2e` | `ubuntu-24.04` + PostgreSQL 18.7 service | 20 min | Playwright Chromium against the local stack through `scripts/admin-e2e.sh` (synthetic seed) |
| `images` | `ubuntu-24.04` | 15 min | `docker build` of the API and web images (not pushed); checks the non-root users |
Go comes from `GOTOOLCHAIN=go1.27.4` (downloaded and verified by the go command against sum.golang.org).
First run on d250878 (branch `claude/admin-panel`): api success 1 min 34 s, web success 34 s, e2e success 1 min 53 s
(check-runs API). That commit also edited `ci.yml`, so the mobile jobs ran once as well.
