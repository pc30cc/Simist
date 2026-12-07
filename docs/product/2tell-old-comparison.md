# Comparison: the owner's earlier project (2tell-old) and SIM Companion

- **Source:** the owner's repository `pc30cc/2tell-old`, commit `b5998b5` (2026-12-04, its only commit), read-only
  clone. Compared on 2026-12-04 against SIM Companion `a0786ed`.
- **Why:** the owner asked whether that version is better and, where it is, to use the parts that work better (D18).
- **Method:** code read in both repositories. 2tell-old was also diffed against Tether `d1f97d3` (Release 1.3.3) after
  normalising the names. Its Swift core was built and tested on Linux in a scratch copy: 208 XCTest and 35 Swift
  Testing tests passed. Its Android tests were not run (they need JDK 17). Nothing was installed on a phone. Items
  marked [doc] come only from its documentation.

## 1. Provenance and licence
- **It is Tether 1.3.3 with a new name.**
  - 871 files against Tether's 873; 91 differ, and every difference is branding: names, icons, colours, URLs and
    translated names.
  - One functional addition: the updater reports "no public release" on a 404.
  - The wire identity is still Tether's: BLE UUIDs, the `tether1:` pairing prefix and the handshake labels. A 2tell
    app and a Tether app therefore claim the same BLE service.
- **Licence:** MIT, "Copyright (c) 2026 The Tether authors". Reused code keeps that notice, in THIRD_PARTY_NOTICES
  and on the apps' licences screen (DECISIONS policy; D18).
- **Libraries used only for self-pairing Wireless debugging:** libadb-android (Apache-2.0), spake2-android
  (LGPL-3.0), Conscrypt, Bouncy Castle. We do not take them.
- **Libraries reused with media:** Concentus 1.0.2 and libopus 1.5.2, both BSD-3; libopus's `COPYING` must be kept.
- **2tell's NOTICE is out of date:** it lists Conscrypt 2.5.3 and Bouncy Castle 1.81, but the build uses 2.10.0 and
  1.87, and org.json is missing.

## 2. Area by area

| Area | 2tell-old | SIM Companion | Stronger | Verdict (D18) |
|---|---|---|---|---|
| BLE transport | L2CAP CoC with GATT fallback, listener reopen ladder, state restoration, wake characteristic, LE "pulse" (`TwoTellLink.swift`, `BlePeripheral.kt`, `LinkPolicy`) | GATT only under the LK1 `LinkDriver`, with device evidence | 2tell on features; ours on structure (pure state machine, injected clock) | ADAPT DESIGN: an L2CAP `UnitTransport`, the PSM sent inside the authenticated session, iOS background mode |
| Framing, versioning | u16 records, JSON `{t,id,re,b}`, 60 fixtures, message→test map | LF1/EV1/NV1, protobuf, reference vectors, differential and mutation tests | ours | KEEP OURS; ADAPT its application message catalogue (sync paging, `sync.ids`, `sms.result`, `call.*`, `ussd.*`, `status`) |
| Handshake, crypto | its own P-256 triple ECDH + token → HKDF → AES-GCM, no audit | Noise XKpsk3/KK through audited `snow`, zeroization | ours | FORBIDDEN (no custom handshake) |
| Pairing, QR | 16-byte token, 5 min, no failure limit, several clients | PB1: 32-byte PSK, 120 s, 5 failures, attempt id in the prologue, atomic consumption | ours (security) | KEEP OURS; ADAPT the UX: countdown, list of paired devices |
| Key storage | Keystore key, **silently falls back to a plaintext key in SharedPreferences**; no data-extraction rules; no install binding on iOS | Keystore AES-GCM record in `no_backup`, data-extraction rules, iOS install binding | ours | KEEP OURS |
| Gateway telephony | default dialer, `InCallService`, screening, blocking, missed calls, SMS, contacts, call log, dual-SIM status, USSD; Robolectric tests | not started (C01/C02) | 2tell (it exists) | ADOPT CODE for the adapters; the USSD screen-automation fallback FORBIDDEN |
| iPhone app | CallKit controller, notifications, contacts mirror, messages UI; pure helpers `MessageText`, `PhoneFormat`, `NumberShape` | pairing, link and diagnostics screens | 2tell | ADAPT DESIGN (CallKit, notifications); ADOPT CODE for the pure helpers |
| Call audio | shell-uid helper started over self-paired Wireless debugging; Opus | ADR-0006, LAB-001 H1 only | 2tell (it exists) | ADOPT CODE into the lab module only; self-pairing debugging DEFERRED; turning debugging on FORBIDDEN |
| UI, languages | Android views built in code; en/fa/tr; translation checker | development UI; en/fa; D17 asks for seven languages and our own look (four since owner decision D34: en, ar, fa, tr) | mixed | KEEP OURS; ADAPT the fa/tr wording; ADOPT the checker |
| Tests, CI | about 800 Kotlin and 490 Swift test functions; CI; coverage floors; privacy and feature checks | fewer tests, deeper verification (vectors, differential, mutation, device evidence); no CI | 2tell on breadth and CI; ours on rigour | KEEP OURS; ADOPT the tooling (CI needs the owner's OK for Actions minutes) |
| Release | GitHub releases, unsigned IPA, AltStore source, APK self-updater | store runbook and store matrix | ours for stores | KEEP OURS |

## 3. What is not taken, and why
- **Its handshake and key handling:** custom crypto; a plaintext-key fallback; no limit on failed pairings; a token
  that survives an iOS reinstall.
- **Turning debugging on by itself:**
  - Wireless debugging whenever Wi-Fi appears (`LinkService.kt`, `Adb.kt`).
  - USB debugging with one tap.
  - `WRITE_SECURE_SETTINGS` and a battery exemption granted to itself over ADB.
  - The `adb tcpip` mode.
- **USSD fallback:** it drives the system dialog with `uiautomator dump` and `input tap`.
- **`ShareProxy.kt`:** an unauthenticated HTTP/SOCKS5 proxy on the tethering interfaces.
- **APK self-updater:** it needs `REQUEST_INSTALL_PACKAGES` and is not store-eligible.
- **SMS read/delete:** done through a `WRITE_SMS` appop granted over ADB. We use the default SMS role instead.

## 4. Its limits (why it is not simply "better")
- **One reference phone:** everything was tested on one Galaxy A54. The iPad and iOS 16 ran only in the simulator;
  the Android client never ran on a second phone [doc].
- **Fragile audio helper:** it stops on reboot, on loss of Wi-Fi and, on Samsung, on a USB unplug. Three real calls
  had no audio, and `MODE_CALL_REDIRECT` silenced the downlink [doc].
- **Churn:** 16 releases in about ten days, including crash fixes. Its CHANGELOG and device notes are Tether's
  history.

## 5. Reuse plan (workstreams)
- **WS-P, application message catalogue (2tell item C):** EV1 messages for SMS, calls, contacts, call log, status,
  USSD and the L2CAP offer. Owns `packages/protocol/**` (except `LINK.md`), `packages/test-vectors/**` and the
  generated code. Must land before the telephony adapters are wired to the link.
- **WS-T, Android gateway telephony (items A and B):** default dialer, `InCallService`, screening, blocking, missed
  calls, SMS, contacts, call log, SIM status, USSD through `sendUssdRequest` only. Owns
  `apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/telephony/**`, its tests and this round's
  manifest entries.
  - Host tests only. Device verification needs a SIM (G2-CONTROL).
- **WS-L, L2CAP and background BLE (item D):**
  - The PSM is sent inside the Noise session, and each channel is bound to the session (spec §10, "BLE L2CAP CoC").
  - No keepalive timers: spec §15 and §20 forbid them, so 2tell's 3-minute wake and 30-second pulse need a check.
  - Needs the Mac and the phones, so it runs in the session that coordinates the device runs.
- **Later:**
  - LAB-001 helper (item E, lab module only).
  - Media (item F, after LAB-001 H2–H4).
  - iPhone CallKit and messages UI (after WS-P and WS-T; the final UI waits for its gates and D17).
  - Tooling (item G).
- **Sequential, one at a time:** device runs (D15); edits to `AndroidManifest.xml`, `settings.gradle.kts`,
  `app/build.gradle.kts`, `docs/STATE.md`, `docs/BACKLOG.md`, `docs/TEST_RESULTS.md`.
  - Each workstream writes its results to `docs/workstreams/<WS>.md` on its own branch; they are merged and moved
    into `TEST_RESULTS.md` by the coordinating session.
