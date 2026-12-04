# Risk register

Owner = accountable role. L/I = likelihood/impact (H/M/L). Updated 2026-12-04.

| Id | Risk | Owner | L | I | Trigger | Mitigation | Next action |
|----|------|-------|---|---|---------|------------|-------------|
| R01 | Cellular downlink capture (P1) and uplink injection (P3) unavailable to the chosen app model; no supported production path established | tech lead | **H** (capture documented system-only S01/S02; injection: no public API, hidden API system-only S36) | H | no permitted reproducible media path | block full-call commercialization; present D04 options (ADR-0006 rev 2); LAB-001 only if authorized | E-MEDIA-0 on real device; owner decision D04 |
| R02 | iOS cannot deliver promised incoming behaviour in target states | iOS | M | H | lifecycle matrix failures; force-quit not relaunched (S05) | per-state claims; evaluate AccessorySetupKit eligibility; no keepalive tricks | WP-C04 on device |
| R03 | Store rejects permissions/helper/payment model | product | M | H | policy conflict | Play declaration for listed categories (S12); research Bazaar/Myket SMS policy | STORE_MATRIX research before C01 distribution |
| R04 | SMS/call duplicate after crash/reconnect | Android | M | H | repeated side effect | journal + OUTCOME_UNKNOWN (spec §13), QA-005..011 | WP-D01 |
| R05 | Privacy leak via diagnostics/storage/SDK | security | M | H | canary found in sink | allowlisted logs, no content SDKs, canary tests | design-in from B03 |
| R06 | Compatibility fragmentation / support burden | product | H | M | setup failures | free compatibility check, small declared support set | after G1 |
| R07 | Offline license promise conflicts with expiry/revocation | product | M | M | — | Phase F ADR | deferred |
| R08 | Pricing/settlement arithmetic loses money | finance | M | M | — | integer minor units, tests | deferred |
| R09 | OS update breaks calls/restoration | QA | M | H | regression | versioned compatibility, retest | after G2 |
| R10 | Signing key/provider/admin compromise | security | L | H | exposure | owner-held keys, runbooks | deferred |
| R11 | Call control needs ROLE_DIALER (full dialer UI obligation) or a wearable-only companion path that may not apply to an iPhone peer (S03) | Android | H | M | role/permission tests fail | evaluate deprecated ANSWER_PHONE_CALLS path on API 33–37; consider full dialer scope; document honestly | WP-C02 research spike |
| R12 | Android 17 OTP-SMS 3 h withholding when targeting API 37 (S19); exemption criteria for "connected device companion apps" unknown | Android | H (Play will require 37) | H for OTP use | targetSdk 37 | stay on 36 for now; research exemption mechanism before raising target | research spike before WP-C01 completes |
| R13 | Hard-restricted SMS permissions require installer allowlisting/declarations; sideload/Bazaar behaviour unknown | Android | M | H | install-time denial | test on sideload + each store | WP-C01 |
| R14 | Work lives only in an ephemeral container (no git remote) | tech lead | **L (closed 2026-12-04)** | H | container reclaimed | private remote `pc30cc/Simist`, `main` pushed (D13) | push at every session end |
| R15 | Device access is partial: the Mac and phones are reachable (2026-12-04), but the gateway phone has no SIM, there is no third handset, and the iPhone cannot be deployed to from this Mac (R19) | tech lead | H | H | — | DIAG-001 Android done; precise procedures | owner: test SIM, third line, D14 |
| R16 | Crypto dependency (snow/UniFFI/JNA) adds native code, CI complexity, pre-1.0 churn | security | M | M | build/interop failures | ADR-0005 acceptance checks; pin versions; RustSec monitoring | WP-B02 spike |
| R17 | Android CLI (bundled with cmdline-tools 24) collects usage metrics by default | tech lead | M | L | CLI use | use `--no-metrics` if the CLI is used; prefer Gradle-managed SDK | note in toolchain docs |
| R18 | A free, MIT-licensed open-source app (Tether, X13) already offers the same product shape to the same Persian-speaking users. It is sideloaded rather than store-distributed | product | H (exists) | M-H | users choose the free app | differentiate on store distribution, setup without Developer options where possible, support, reliability evidence; compare openly only after hands-on tests | owner awareness; product positioning before Phase F |
| R19 | The owner's Mac is Intel. Xcode 27 runs only on Apple silicon (X14), and Xcode 26.4 cannot deploy to the connected iPhone19,7 (developer disk image variant missing). From April 2027, App Store uploads need the iOS 27 SDK and therefore Xcode 27 | iOS | **H** (observed) | H | DIAG-001 iOS BLOCKED (TEST_RESULTS #39) | an Apple silicon Mac or a hosted macOS arm64 builder; meanwhile, an older iPhone model that Xcode 26.4 supports for device runs | owner decision D14 |
