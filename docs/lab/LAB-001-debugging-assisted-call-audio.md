# LAB-001 — Debugging-assisted call-audio investigation (proposal)

Status: **STARTED 2026-12-04** under the owner's development direction recorded as D04 (DECISIONS.md).
- **H1: PASS** on the gateway test phone (`evidence/EV-LAB-001-H1-android-1.json`).
- **H2: PASS, H4: PASS (by ear at line C), H3: UNKNOWN in the report** — 2026-12-08, lab build 37c46a84, two live
  consenting calls with the owner (`evidence/EV-LAB-001-H2H4-android-1`, TEST_RESULTS #269). H2: the interception API
  answers for the shell uid during the call (mode 2, interceptable true). H4: both inject methods routed to the call
  and the owner heard the synthetic phrase at line C as two bursts; a silent-C control captured only digital silence.
  H3: all four capture methods matched 12/12 segments with the helper's present flag set, but the scores themselves
  were lost to a report-tool defect (fixed, TR #270), so the report scores H3 UNKNOWN pending a re-run that keeps them.
- **H5/H6:** not run.

This remains research under spec §19 item 4. The 2026-12-08 run is a **feasibility** record for this one phone,
build and carrier, over USB adb; it does not establish a production path and is **not G2-MEDIA evidence**. Whether to
adopt this route (R9) in the product — the iTell-style on-device Wireless-debugging self-pairing, no cable — is an
owner decision (ADR-0011); see DECISIONS.md D39.

## Question
On a specific, owned Android test phone, can code running with the **shell uid** (started by
the tester through adb over USB or Wireless debugging) do the following?
- (P1) capture the cellular downlink;
- (P3) inject audio into the cellular uplink;
- in each case, at what cost in setup, persistence, security and distribution eligibility?

ADR-0006 route R9. Even a full PASS here would **not** establish a supported production path.

## What is not assumed
- Enabling Developer options or Wireless debugging gives **no** privilege to an installed app's
  own process. Only processes started as the shell uid get shell permissions, and only those
  the device's build actually grants.
- The AOSP Shell manifest (S37) listing `CAPTURE_AUDIO_OUTPUT` / `CALL_AUDIO_INTERCEPTION` does
  not show that a given OEM build grants them or that the device's audio configuration exposes
  the telephony TX/RX paths.
- User consent does not make an unavailable OS privilege grantable (spec §19).
- Competitor statements (S04) are not evidence about this mechanism or this device.

## Isolation
- A separate Gradle module/flavor `lab` with its own application-id suffix `.lab`, debug signing
  only. It is never part of the `development`/`production` flavors, never uploaded to a store,
  and never installed on a non-test device.
- Code that runs as the shell uid lives only in the lab module.
- A build check must fail if a production variant contains any lab class or any hidden-API
  reference (to be written before the first lab build).
- First iterations start the helper from the **tester's computer** (`adb shell ...`). An app
  pairing with its own device's Wireless debugging ("self-ADB") is a separate, later question.
  It is only considered if H1–H4 pass, and needs its own security review.

## Forbidden in this lab
- Exploits.
- Root.
- Disabling OS protections.
- Turning on Developer options or debugging programmatically.
- Exposing an adb endpoint beyond the local test network.
- Leaving debugging on outside test sessions.
- Recording real conversations or third parties.
- Storing call audio.
- Shipping any of this in another flavor.

## Hypotheses and procedures (3 devices per spec §19: A gateway, B iPhone, C remote line)

| Id | Hypothesis | Procedure (summary) | Evidence kept |
|---|---|---|---|
| H1 | Shell uid on A holds `CAPTURE_AUDIO_OUTPUT` and `CALL_AUDIO_INTERCEPTION` | `adb shell dumpsys package com.android.shell` → granted state of both permissions | permission lines + build fingerprint |
| H2 | During an active test call A↔C, `AudioManager#isPstnCallAudioInterceptable()` is true for the shell-uid helper | helper logs the result; repeat with the call idle (expect an exception or false) | boolean + audio mode |
| H3 | Shell-uid `VOICE_DOWNLINK` capture (or `getCallDownlinkExtractionAudioRecord`) returns C's synthetic phrase, not silence | C plays a known synthetic phrase; the helper computes a detector score in memory and discards the samples | detector score, RMS, no audio |
| H4 | `getCallUplinkInjectionAudioTrack` delivers a synthetic phrase to C | helper injects phrase P2 while A's microphone is acoustically isolated (method documented); C runs the detector | detector score on C, isolation method |
| H5 | Persistence and revocation | measure what stops the helper: reboot, Wi-Fi change, debugging off, screen lock, process kill; time to recover; how the user revokes | event table |
| H6 | Attack surface while enabled | document who can pair or connect to adbd on the test LAN, what the shell uid can access, and the logs produced | threat notes |

Each hypothesis is recorded as PASS, FAIL or UNKNOWN, with device model, Android version,
security patch and build fingerprint. Results apply only to that configuration.

## Prior art (third party, added 2026-12-04; not our evidence)
The open-source Tether project (SOURCES X13; `docs/product/tether-review.md`) documents this exact route on a
Galaxy A54 with Android 17:
- H1 true, H2 true;
- real calls with audio both ways, reported by its author;
- the helper is started by the app itself over self-paired Wireless debugging.

Its reported failure modes are taken over as **H5 test cases**:
- reboot;
- Wi-Fi loss with USB debugging off;
- the Samsung USB-unplug adbd restart;
- `MODE_CALL_REDIRECT` silencing the downlink;
- `VOICE_UPLINK` self-checks being blind to injected audio (so H4 must be judged on line C, as planned).

The gateway test phone available to us is a different Samsung model and SoC (`environment.md`, 2026-12-04), so
none of these results transfer. H1 is a single read-only command; it was run under D04 (2026-12-04) and
passed (status above; `evidence/EV-LAB-001-H1-android-1.json`).

## Distribution questions (desk research, before any decision)
- Store policies (Google Play, Cafe Bazaar, Myket) on apps that require Developer options,
  Wireless debugging or a shell-uid helper: **unknown, to research**.
- OEM, MDM and Advanced-Protection-style controls that disable debugging: **unknown, to research**.

## Owner actions required before start
1. D04 written authorization for LAB-001 (scope, devices, duration).
2. Provide owned test devices A and B and a consenting remote line C.
3. The device owner personally enables Developer options and pairs Wireless debugging on A
   (we never script this step).
