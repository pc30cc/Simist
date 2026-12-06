# Environment report (WP-A01)

Inspected: 2026-12-03 (UTC), session start. All values are real command output from this
session, not assumptions. Re-run `scripts/doctor.sh` at the start of every session: this host
is an **ephemeral cloud container** and its tools/SDKs may differ next time.

## Host

| Item | Observed |
|------|----------|
| Kind | Claude Code cloud session (managed remote container), not the owner's computer |
| OS | Ubuntu 24.04.5 LTS, Linux 6.18.44 x86_64 |
| CPU / RAM / disk | 4 vCPU / 15 GiB / ~61 GiB free of per-session allowance |
| Claude Code | 2.1.336 |
| Working folder | `/home/user` was empty; project created at `/home/user/sim-companion` |
| Git | new repository initialised here (`main`), **no remote**; nothing pushed |
| USB / devices | `/dev/bus/usb` absent; no `adb`; no Xcode/`xcrun` → **no phone access** |

Isolation: the folder contained no other project. No WebYar/Respok or other repository,
DNS, database or account was accessed.

## Tools found / installed

| Tool | Version | Source |
|------|---------|--------|
| git | 2.43.0 | preinstalled |
| JDK | OpenJDK 21.0.13.1 | preinstalled |
| Gradle (system) | 8.14.3 | preinstalled; project uses wrapper 9.9.3 instead |
| Gradle wrapper | 9.9.3, `distributionSha256Sum` pinned | services.gradle.org (sha256 file fetched from the same official host) |
| Go | 1.24.7 | preinstalled (not used yet — backend is Phase F) |
| Node | 22.23.5 | preinstalled (not used yet — web/admin is Phase F) |
| Python | 3.13.18 | preinstalled (vector generator) |
| Docker CLI | 29.9.3; **daemon not running** | not needed yet |
| Swift | 6.4.3-RELEASE (ubuntu24.04 x86_64) | installed to `/root/swift-6.4.3` (user dir); GPG signature verified: "Good signature from Swift 6.x Release Signing Key", fingerprint `52BB 7E3D E28A 71BE 22EC 05FF EF80 A866 B47A 981F` |
| Android cmdline-tools | 24.0 (`commandlinetools-linux-17093898_latest.zip`, sha256 `c71a5ad0…20da9d3`) | unpacked to `/root/android-sdk/cmdline-tools/latest`; **no SDK packages installed** (see blocker B-1) |
| protoc | 4.36.2 (Maven artifact, resolved by Gradle protobuf plugin) | repo1.maven.org |

Note: running `sdkmanager --version` printed that sdkmanager is deprecated in favour of
an "Android CLI", which it unpacked automatically and which states it collects usage
metrics (opt-out `--no-metrics`). No further Android CLI command was run.

## Network (agent proxy, limited policy)

Allowed by default: package registries (Maven Central, Gradle plugin portal, npm, PyPI,
crates, Go proxy), developer.android.com, developer.apple.com, github.com (git/releases).

Initially refused (HTTP 403 from the egress proxy) and then added to the owner's
**Default** environment allow-list through approved environment changes in this session:
`dl.google.com` (Android SDK + Google Maven), `download.swift.org`, `downloads.gradle.org`,
`support.google.com` (Play policy, S12), `itellapp.com` (public competitor setup page, S04).

Still refused when checked: `protobuf.dev`, `noiseprotocol.org`, `docs.rs`,
`search.maven.org`, `swiftpackageindex.com` (research agents used official mirrors/APIs instead).

## Blockers found

| Id | Blocker | Effect | Minimum action |
|----|---------|--------|----------------|
| B-1 | Android SDK package installation requires accepting the **Android SDK License Agreement**; the automatic acceptance was refused by the session's permission policy and is reserved for the owner | `:app` APK cannot be built here; Android build = BLOCKED | Owner explicitly authorizes accepting the Android SDK license in this container (or builds on their own machine) |
| B-2 | No macOS/Xcode | iOS app cannot be compiled/archived; only the Swift package is tested (Linux 6.4.3 and 6.3.3 proxies) | A Mac on macOS Tahoe 26.6+ with Xcode 27.2 (26.0 is the minimum for swift-protobuf 1.42.1; from April 2027 uploads need the iOS 27 SDK) + XcodeGen 2.49.0 |
| B-3 | No physical Android phone, iPhone, or third handset | G1, G2-*, all L4/L5 tests BLOCKED | Owner device inventory + a connection path (e.g. the owner's computer attached to a session) |
| B-4 | No git remote | Work exists only in this ephemeral container | Owner provides a private repository to push to (spec: do not publish without owner decision) |

## Update 2026-12-03 (second session segment)
- Swift 6.3.3-RELEASE (ubuntu24.04 x86_64) installed to `/root/swift-6.3.3` as an Xcode 26.6
  compiler proxy. Its GPG signature was verified: "Good signature", fingerprint
  `52BB 7E3D E28A 71BE 22EC 05FF EF80 A866 B47A 981F`. Tarball sha256
  `da8272a5fddccd65b1529ed0e52e04526e2eadd4237d58d6220efeb973c6cd19`.
- Python `protobuf` 7.36.2 is installed only in `build/differential/venv` (gitignored), with
  `pip --require-hashes`.
- `protobuf.dev` and `android.googlesource.com` were added to the Default environment
  allow-list through an environment change that the owner approved (sources S32, S36–S40).
- Android SDK: `/root/android-sdk` contains only `cmdline-tools/latest`. There is no
  `licenses/` directory and no platforms, so the license has not been accepted (B-1 / D12
  unchanged). `scripts/build-android.sh development debug` → exit 3.
- No machine is attached to the session (`list_computer_folders` empty), so there is no Mac
  and no phone access (B-2, B-3 unchanged).
- The GitHub repository `pc30cc/Simist` (named by the owner as this project's repository)
  is **public**. Nothing has been pushed: pushing would publish the source, and that needs an
  owner decision (D11/D13).

## Update 2026-12-04 — owner's Mac and phones

- **Licence:** the owner accepted the Android SDK License for this container (D12). Installed in
  `/root/android-sdk`: platforms 37.0 and 37.2, build-tools 36.0.0 and platform-tools.
- **Remote:** `origin` = github.com/pc30cc/Simist. It is private; the owner made it private and `gh api` confirms it.
  `main` is pushed (D13). The Mac's own git credentials cannot read this repository (HTTP 403), so the source
  reaches the Mac as a short-lived GitHub tarball (sha256 checked on both sides).
- **Owner's Mac:**
  - **Access:** Desktop Commander remote device. Only this device is used. The Desktop Commander account lists
    other devices too: they are not used.
  - **Hardware and OS:** **Intel x86_64**, macOS 26.7.1, 22 GiB free disk.
  - **Xcode:** Xcode 26.4 (17E192) with Swift 6.3. `xcode-select` points at the Command Line Tools, so scripts run
    with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` (no `sudo`).
  - **Other tools:** XcodeGen 2.46.0; Android Studio's JBR; an Android SDK in the user's Library; adb 1.0.41;
    libimobiledevice 1.4.0_1 and libplist 2.8.0 from the owner's Homebrew (used as is, nothing upgraded).
  - **Xcode account:** the owner added their Apple ID (2026-12-04); Xcode-managed signing works with the owner's
    usual team, passed on the command line only.
  - **Our tools in `~/simist-work/tools`** (sources in `scripts/mac/`): `sc-ios-install` (installs a signed .ipa
    through the lockdown installation service; prints no device identifiers) and `capture-lt1.sh` (time-bounded
    capture of the `SCLinkTest` logcat tag and of the iPhone app's `LT1`/`DIAG1` lines only).
  - **Workspace:** `~/simist-work` only (source tarball, logs). The other folders in the home directory are not
    touched.
  - **Restriction:** Desktop Commander blocks `sudo`.
- **Gateway test phone** (connected to the Mac by USB, adb authorized by the owner):
  - Samsung SM-A185N, Android 17 / API 37, security patch 2026-10-05, SoC `s5e8365`;
  - single-SIM configuration, **SIM slot reads ABSENT** (no SIM inserted); since 2026-12-06 one SIM of carrier 1
    (SIM-CONTROL-1, TEST_RESULTS #203);
  - no Wi-Fi Aware;
  - BLE multiple advertisement supported.
- **iPhones:** an iPhone19,7 on iOS 27.2.1 is connected by cable (paired, Developer Mode enabled), and a second one
  is visible over the local network; only the cabled one is used. Xcode 26.4 **cannot mount its developer disk
  image** (missing variant for that hardware), so `devicectl` can neither install nor launch, and there is no
  debugger or screenshot. Xcode 27 needs Apple silicon. Signed builds install with `sc-ios-install` (lockdown
  installation service); the app is then opened by hand on the phone. The device log is read with
  `idevicesyslog`, filtered to our own lines (R19, D14).
- **Not recorded:** serial numbers, UDIDs and personal device names.
