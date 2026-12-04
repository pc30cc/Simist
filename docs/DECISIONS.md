# Decision register

| Id | Title | Status | Date | Reversibility |
|----|-------|--------|------|---------------|
| ADR-0001 | Monorepo, native stack, host-testable cores | ACCEPTED | 2026-12-03 | high |
| ADR-0002 | Toolchain pins and SDK baselines | ACCEPTED (dev) | 2026-12-03 | high |
| ADR-0003 | Placeholder `com.example.*` identifiers until D01 | ACCEPTED | 2026-12-03 | high until store registration |
| ADR-0004 | LF1 fail-closed link framing | ACCEPTED (impl), G1 pending | 2026-12-03 | medium |
| ADR-0005 | Secure session: candidates A (snow + UniFFI) and B (TLS 1.3), 7-item acceptance checklist open | **PROPOSED (candidate only)** | 2026-12-03 | medium |
| ADR-0006 | Cellular audio research finding (rev 2: P1–P4 separated, injection not inferred from capture) | ACCEPTED (record); scope D04 OPEN | 2026-12-03 | n/a |

## Owner decisions (spec §36)

| Id | Decision | Status | Blocking now? |
|----|----------|--------|---------------|
| D01 | Brand/domain/package ids | OPEN | no (placeholders) |
| D02 | Test devices (Android, iPhone, third handset) and access path | **PARTLY ANSWERED 2026-12-04**: the owner's Mac is reachable over Desktop Commander, and an Android phone and an iPhone are connected to it. Still open: a test SIM in the gateway phone (the slot reads ABSENT), the third handset / consenting remote line, and an iPhone this Mac's Xcode can deploy to (D14) | **yes for G1/G2** |
| D03 | Minimum OS after evidence | OPEN | no |
| D04 | Media architecture / helper / accessory / SMS-control pivot | OPEN. New input 2026-12-04: the open-source Tether project reports that a shell-uid helper works on one Samsung Android 17 phone ([3P], docs/product/tether-review.md). LAB-001 H1, a read-only `dumpsys` check, is **not run** without D04 | yes for full-calling scope (after E-MEDIA-0) |
| D05–D10 | Offline period, merchant identity, prices, auth, hosting, support policy | OPEN | no (Phase F) |
| D11 | Repository visibility / license | Visibility: **private** (owner, 2026-12-04; `gh api` reports `"private":true`). Licence: OPEN, no licence file | no |
| D12 | Accept Android SDK License in this cloud container | **ACCEPTED by the owner 2026-12-04**: "Android SDK License Agreement را برای نصب پکیج‌ها در این کانتینر می‌پذیرید" (owner's message). Applied as license hash `24333f8a63b6825ea9c5514f83c2829b004d1fee` in `/root/android-sdk/licenses`. Container packages: platforms;android-37.0, platforms;android-37.2, build-tools;36.0.0, platform-tools. The owner's Mac already had the same hash accepted, and `platforms;android-37.2` was added there (additive) | no |
| D13 | Git remote for this repository | **DONE 2026-12-04**: `origin` = github.com/pc30cc/Simist (private), `main` pushed | no |
| D14 | iOS signing team and the iPhone/Mac pair for device runs (new) | OPEN. Two Apple Developer teams are present on the Mac. The wired iPhone (iPhone19,7, iOS 27.2.1) cannot mount Xcode 26.4's developer disk image. Xcode 27 needs an Apple silicon Mac, and this Mac is Intel | **yes for iOS device runs (DIAG-001 iOS, B03, G1)** |
