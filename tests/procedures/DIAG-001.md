# DIAG-001 — Capability diagnostics on real phones (v1)

First executable device procedure. Read-only: the apps request **no** permissions, send
nothing, and store nothing. It does **not** test G1/G2; it records what each phone reports.

## Prerequisites
- Android phone, Android 13+ (API 33+), owner's test device. Developer options + USB debugging
  only for installing the debug build (turn off afterwards if desired).
- iPhone with iOS 17+, a Mac with Xcode 26+ and XcodeGen, Apple ID for local signing.
- A build of commit ≥ the control-docs commit.

## Steps — Android gateway
1. `scripts/doctor.sh` (records host + adb).
2. `scripts/build-android.sh development debug` → APK under `apps/android/app/build/outputs/apk/development/debug/`.
3. `adb install -r <apk>`; open **2Tell** (the home-screen name since owner decision D36; builds before it show
   "SIM Companion (dev)").
4. Tap **Refresh**. Record each capability row (id, state, findings) and the facts block.
5. Record: model, Android version/security patch, SIM count (do NOT record numbers/IMSI/ICCID).

## Steps — iOS companion
1. On the Mac: `scripts/build-ios.sh simulator debug` (smoke) then open the generated project,
   select your team **locally** (never commit it), run on the iPhone.
2. Record each capability row and the Bluetooth authorization/power line.

## Expected (from documentation, to be confirmed or refuted)
- Android: `cellular_audio_downlink` = UNAVAILABLE with
  `permission_reserved_for_system:CAPTURE_AUDIO_OUTPUT` (S01/S02); `cellular_audio_uplink` =
  UNAVAILABLE with `no_public_uplink_injection_api_found` and
  `injection_api_system_only:CALL_AUDIO_INTERCEPTION` (S03/S36; ADR-0006); flags whose hardware feature is
  missing = UNAVAILABLE with `feature_missing:*`; `local_transport`/`secure_pairing` = UNAVAILABLE if
  `isMultipleAdvertisementSupported` is false; every other Android flag = NOT_IMPLEMENTED
  (this build implements nothing); iOS-only flags = NOT_APPLICABLE. Nothing "working".
  The facts block shows role/permission booleans read without requesting anything.
- iOS: gateway-owned flags NOT_APPLICABLE; lifecycle flags NOT_IMPLEMENTED/UNKNOWN.

## Practical notes from the first run (2026-12-04)
- SIM presence can be recorded without identifiers: `adb shell getprop gsm.sim.state` (e.g. `ABSENT`, `LOADED`).
- The rows can be read without screenshots: tap Refresh, then `uiautomator dump` while scrolling.
  Do not commit the XML.
- On a Mac whose `xcode-select` points at the Command Line Tools, prefix commands with
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
- iOS device runs need an Xcode that has a developer-disk-image variant for the iPhone model. Check first with
  `xcrun devicectl device info ddiServices --device <id>`. Xcode 26.4 fails for iPhone19,7 (TEST_RESULTS
  2026-12-04 #39).

## Recording
Create `evidence/EV-DIAG-001-<platform>-<n>.json` in the spec §30 format with
`environment_kind: physical`, the real commit, build id and configuration. Screenshots only
if they contain no personal data. A mismatch with "Expected" is a finding, not a failure to hide.
