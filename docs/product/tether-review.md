# Review: Tether (open-source project with the same product shape)

- **Source:** `github.com/amirwmr/tether` (source X13). Commit `d1f97d3fc73b1910890a1073060bf06e0a85a5e8`
  ("Release 1.3.3", 2026-12-01). Shallow, read-only clone made on 2026-12-04.
- **Licence:** MIT ("Copyright (c) 2026 The Tether authors"). NOTICE lists the build-time
  dependencies, among them libadb-android (Apache-2.0), spake2-android (LGPL-3.0), Concentus (BSD-3) and
  libopus 1.5.2 (BSD-3, vendored on iOS).
- **Method:** we read the documentation: README, docs/ARCHITECTURE, SECURITY, protocol/PROTOCOL
  (outline and handshake), docs/devices/*, FAQ, SETUP and ROADMAP. We also searched the helper sources for
  API names, to see which mechanism is used.
- **What we did not do:** build or run it, install it on any device, or copy any of its code into this
  repository.
- **Status of what follows:** everything below is the project's own statement, marked **[3P]**.
  None of it is evidence about our product or our test devices.

The owner pointed us to this project (2026-12-04) "to review and take inspiration".

## 1. What it is

Tether is the same product idea as SIM Companion:
- An Android phone that holds the SIMs is the gateway, and it becomes the **default phone app**.
- An iPhone is the companion. It shows calls, texts, contacts and history over **Bluetooth LE**.
- There is no server and no account.

There is also an Android client app, so a second Android phone can replace the iPhone.

Other points:
- **Languages:** English, Persian (right to left) and Turkish. There is a Persian install guide.
- **Phone tools:** USSD carrier codes and network switches.
- **Distribution:**
  - GitHub releases only.
  - The iPhone build is an **unsigned IPA**. Users sideload it with their own Apple ID, and a free Apple ID
    needs a re-sign every 7 days.
  - Nothing is in the App Store, Google Play, Bazaar or Myket. **[3P]**

**What this means for us:**
- Tether is a free, MIT-licensed competitor that targets the same users as our Bazaar/Myket flavours.
- That is a product risk: see RISKS R18. It is not a technical blocker.

## 2. Claims, mapped to our work packages

| Area (our WP) | What Tether says it does [3P] | Their own verification scope [3P] | What we take from it |
|---|---|---|---|
| Local transport (B03) | One BLE **L2CAP CoC** channel is the primary transport. The fallback is the same byte stream over two GATT characteristics. The Android phone is the peripheral and the iPhone is the central. No Bluetooth bonding: security is end-to-end at the application layer. While no session runs, the Android phone "pulses" an LE link now and then so a waiting iPhone app can connect. A GATT "wake" notification comes before urgent traffic. iOS uses state restoration. When the phones are also paired over classic Bluetooth (for tethering), iOS can reach the phone over classic and L2CAP cannot open. | Tested on one pair (Galaxy A54 + one iPhone). Older Android versions are "expected, not tried". | Design input for WP-B03: **L2CAP primary + GATT fallback**, no reliance on bonding, a wake notification, and testing with classic tethering on. All of it needs our own device tests. |
| Pairing and session security (B02) | The QR code holds a long-term **P-256** public key and a one-time token valid for 5 minutes. It is also a URL, so the Camera app opens it. The handshake is **their own construction**: three ECDH (ephemeral-ephemeral, ephemeral-static and static-ephemeral) plus the token as a PSK, then HKDF-SHA256, then AES-256-GCM records with per-direction counters. | Crypto/framing vectors that both sides reproduce. No external audit is mentioned. | **We do not adopt it.** Spec §11 and CLAUDE.md forbid a custom handshake. Its shape (static keys known from a QR code, plus a one-time PSK) is what Noise `XKpsk3` / `KK` give through a reviewed library (ADR-0005 candidate A). The QR content and the 5-minute single use match our candidate sketch. That is weak support for the sketch, not evidence. |
| Call control (C02) | The app holds the **default dialer role** and implements an `InCallService`, plus call screening. It has a **self-managed test line** (`ConnectionService`) for loopback calls. The iPhone uses **CallKit**. | Daily use by the author. | Same as our route R7: the dialer role is the documented way to see and control calls. Their test line confirms that loopback is a test tool, and they state themselves that loopback results do not carry over to real calls. |
| Cellular audio (C03, ADR-0006) | A **shell-uid helper** (uid 2000) is started with `app_process`. The app pairs with the phone's **own Wireless debugging** through libadb-android (SPAKE2 pairing). On Android 8–10 it can use `adb tcpip` instead. The app talks to the helper over `127.0.0.1` with a mutual HMAC challenge and a fresh secret and port on every launch. In a call the helper uses `AudioManager#getCallDownlinkExtractionAudioRecord` and `#getCallUplinkInjectionAudioTrack`, which are the **call-audio interception API** (our route R3), and checks `isPstnCallAudioInterceptable`. Fallbacks are `VOICE_DOWNLINK` capture, an `AudioTrack` with preferred device `TYPE_TELEPHONY` (incall-music → Telephony Tx), and a dynamic `AudioPolicy` mix. To keep the gateway's own microphone out of the call, it tries `MODE_CALL_REDIRECT`. On Samsung it uses the vendor parameter `l_voice_tx_control_mode`. | **One phone:** Galaxy A54 (SM-A546E), Android 17, Exynos 1380. On it, `dumpsys package com.android.shell` showed `CALL_AUDIO_INTERCEPTION`, `CAPTURE_AUDIO_OUTPUT` and `MODIFY_PHONE_STATE` granted, and `isPstnCallAudioInterceptable()` was **true**. In the author's real calls (2026-11-23/24) the far end heard the iPhone when the Samsung tx key was on. Problems they report: `MODE_CALL_REDIRECT` **silenced the downlink** on real calls, and the `VOICE_UPLINK` self-check is unreliable. Android ≤ 10 has no call audio; 11–12 is "best effort". | This is a second public report for our route **R9**, after the iTell vendor claim (S04). This time it comes with source code and per-device measurement notes. It raises the priority of LAB-001, but **it does not change any capability flag**. Their device is not ours: our gateway test phone is another Samsung model with a different SoC platform. LAB-001 H1–H4 must be run on our phone with D04. |
| Helper operations (LAB-001 H5/H6) | Requirements: Developer options, plus Wireless debugging (which needs Wi-Fi) or USB debugging kept on. The helper stops on reboot. It also stops when debugging stops, which Android does when Wi-Fi is lost and USB debugging is off. On Samsung, unplugging USB restarts adbd and kills the helper. Some banking apps refuse to run while USB debugging is on. `adb tcpip` listens on **every interface** (their SECURITY.md warns about this). | Observed by the author on the A54. | Ready-made test cases for LAB-001 H5 (persistence and revocation) and H6 (attack surface). It also confirms our rule that the **TCP mode is forbidden** in the lab. Store eligibility is still unanswered: Tether avoids the stores. |
| Media budgets (E-MEDIA) | Opus at 16 kHz with 20 ms frames: Concentus on Android, libopus on iOS. A 40 ms inject buffer. BLE 2M PHY with a 15 ms connection interval. 5–10 hold-ups of 60–77 ms per call. Downlink playout about 45 ms. 0.3–1.1 % concealed frames. | A 20 s test call on one link. | Order-of-magnitude budgets for planning our E-MEDIA measurements. **They are not targets and not evidence.** |

## 3. Practices worth emulating (ideas, not code)

- Per-device notes with measured tables, the date, the build and how each figure was obtained. This is close to
  our evidence records, so keep doing it.
- Debug hooks that only adb can reach (they need the `DUMP` permission). Synthetic test numbers come from a fixed range.
  A "test client can never place a real call" rule.
- A loopback-only helper socket with mutual authentication and fresh secrets on every launch. This is relevant if
  LAB-001 ever reaches a self-ADB stage, which needs its own security review.
- A privacy check script for the repository and a guardrail script. Our equivalents: the no-secrets rule and
  `scripts/doctor.sh`. A repository privacy scan is a reasonable addition to the backlog.
- A user-visible problem report that excludes phone numbers, keys and message text.

## 4. What we will not take

- **Code.** The project licence is still undecided (D11). The spec also forbids copying competitor code, and
  this rule applies to open-source code too until an owner decision. Reusing MIT code would need attribution
  and a licence decision.
- **Their custom handshake.** See §2.
- **Sideload-only distribution** as our plan of record. Distribution is an owner decision (D04/D05 and the
  store matrix).
- **Programmatic enabling of debugging,** and the adb TCP mode.

## 5. Open questions this review creates for us

1. Does our gateway phone's shell uid hold `CALL_AUDIO_INTERCEPTION` and `CAPTURE_AUDIO_OUTPUT`? This is LAB-001 H1, a
   read-only `dumpsys` check. It is **not run yet**, because LAB-001 needs D04.
2. On our phone, is `isPstnCallAudioInterceptable()` true during a consenting test call? (LAB-001 H2)
3. Do Google Play, Bazaar and Myket accept an app that pairs with the device's own Wireless debugging and starts a
   shell-uid helper? Desk research is still open.
4. Can an app keep the gateway's own microphone out of the uplink without OEM parameters? Tether found
   `MODE_CALL_REDIRECT` breaks the downlink on one Samsung build.
