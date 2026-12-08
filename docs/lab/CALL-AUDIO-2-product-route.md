# CALL-AUDIO-2 — product call-audio route (self-ADB, iTell-style)

- **Status:** DOCUMENTED (design), 2026-12-08. Written for **D39** (owner decision: adopt the iTell-style call-audio
  route in the product). This is the S1 design of workstream **WS-SELFADB**. It specifies what we build; it decides no
  device result. Nothing here is DEVICE_VERIFIED, and nothing here passes G2-MEDIA.
- **Builds on:** `docs/lab/LAB-001-debugging-assisted-call-audio.md` (H1 PASS, H2/H4 PASS feasibility 2026-12-08,
  TR #269), `docs/adr/ADR-0011-commercial-call-audio-route.md` (Revision 1, which moves R9 from lab-only to the
  product route), and the 2026-12-08 iTell analysis note under D39 in `docs/DECISIONS.md`.
- **Does not change:** our LK1 pairing and Noise crypto (unchanged); spec §08 (no call audio on any server); the
  LAB-001 test tooling (stays **USB adb only** — this document is about the **shipped app**, not the lab); G2-MEDIA
  (still BLOCKED; spec §19 three-device procedure still governs any "call audio works" product claim); spec §03
  exclusions except where D39 changes scope; CLAUDE.md rules.

## 1. What this route is, in one paragraph

The gateway app (the Android SIM phone) brings a live cellular call's two audio directions to and from the companion
(the user's iPhone) over the **existing authenticated LK1 link**. The capture of the far party's voice (P1, downlink)
and the injection of the iPhone user's voice (P3, uplink) are done by a **shell-uid helper process**, which holds the
call-audio permissions that LAB-001 H1 proved the shell uid already has on the gateway phone. The gateway app's **own
manifest holds no call-audio permission** — exactly as iTell's SIM-phone app does. The helper is started by the app
over **on-device Wireless debugging (adb)**, which the **user turns on and pairs**, guided by the app, on **their own**
phone. Nothing is flipped in code; nothing leaves the device's local link.

## 2. The honest limits we build and state (D21, D39)

Every one of these is a build requirement, shown in the UI and the help text, not a footnote:

1. The call's audio only works **while the helper is actually serving**. The home card reads "active" only then; at any
   other time it shows a real state (see §7), never a hopeful one.
2. **The user enables it.** The app opens the Developer-options / Wireless-debugging settings page and guides the user;
   the user turns Wireless debugging on and pairs. The app **never** sets the switch itself.
3. It relays the call between the **user's own two phones** over the local authenticated link. **No call audio is ever
   stored**, and none is ever sent to a server (spec §08).
4. It is **not every phone.** Whether capture/injection work depends on the phone's OEM audio HAL and Android version;
   on a phone where it does not work the app shows "not supported on this phone" (see §7), not a silent failure.
5. **Recording the far party is a legal question** that depends on the country and on consent; the onboarding states
   this plainly, and it is an owner + counsel matter (ADR-0011 owner decision 8), not something this design resolves.
6. This is **not** a passed media gate. G2-MEDIA needs the spec §19 three-device procedure; this document makes R9 a
   product route, and nothing more.

## 3. Architecture

```
  far party  ──cellular──▶  [gateway modem / telephony]
                                  │  downlink PCM (P1)      ▲ uplink PCM (P3)
                                  ▼                         │
                        ┌───────────────────────────────────────────┐
   shell uid (2000) ───▶│  product helper  (app_process, nice-name)  │  holds CALL_AUDIO_INTERCEPTION /
                        │  capture + inject engine (from labhelper)   │  CAPTURE_AUDIO_OUTPUT; app does NOT
                        └───────────────────────────────────────────┘
                                  │  local socket (PCM frames, control)   ← on-device only
                                  ▼
                        ┌───────────────────────────────────────────┐
   app uid ───────────▶│  gateway app: Opus encode/decode, MediaSendQueue,  │  no call-audio permission in its
                        │  CallAudioEngine, helper lifecycle service        │  own manifest (iTell parity)
                        └───────────────────────────────────────────┘
                                  │  LK1 MEDIA channel (authenticated, Noise)  ← existing link, unchanged
                                  ▼
                              [companion iPhone: decode, AudioTrack/CallKit audio session]
```

The app reaches the helper **only** through on-device adb, which the app sets up like this (mirrors iTell's
SIM-phone app, our own code):

1. **Enablement** — guide the user to Developer options + Wireless debugging (never silent).
2. **Pairing** — discover the adbd pairing service over **mDNS** (`NsdManager`, `_adb-tls-pairing._tcp`), complete the
   TLS pairing with `adb pairing_auth aes-128-gcm` using a pairing **code/QR**, and store our adb key.
3. **Connect** — open the adbd TLS connect port on **localhost / this device only**, prove we reached the right adbd
   ("adb proof"), and start the helper with `app_process` (CLASSPATH = our helper, a product nice-name).
4. **Serve** — the helper streams PCM frames to/from the app over a **local socket**; the app does Opus and relays over
   the LK1 MEDIA channel, which already carries media to the companion.

## 4. Components (each host-testable part named)

| # | Component | Package (proposed) | Host-testable now | Device only |
|---|---|---|---|---|
| 1 | Enablement guide (opens Settings, reads debugging state) | `gateway/selfadb/enable` | the state machine + copy; the intent builder | the Settings deep link actually opening |
| 2 | mDNS pairing discovery | `gateway/selfadb/discover` | parse `_adb-tls-pairing._tcp` records (pure) | `NsdManager` resolve |
| 3 | ADB pairing client (`aes-128-gcm`) | `gateway/selfadb/pair` | the pairing message codec + SPAKE2/TLS framing vs a local reference | the real pairing to adbd |
| 4 | ADB connect client + "adb proof" | `gateway/selfadb/client` | the adb message framing, CNXN/OPEN/WRTE/OKAY | the live adbd TLS session |
| 5 | Product helper (capture + inject) | `labhelper` → `prodhelper` | the engine logic reuses LAB-001 (`CallAudio`, `ToneDetector`, `Frames`) | capture/inject in a live call |
| 6 | Helper lifecycle + reconnect service | `gateway/selfadb/service` | the lifecycle state machine; death/reconnect/reboot transitions | adbd death, reboot, Wi-Fi loss |
| 7 | Honest status model | `gateway/selfadb/model` | the state machine → the home card (see §7) | — |
| 8 | Flavour packaging + release-clean | `app/build.gradle.kts`, `scripts/check-release-clean.sh` | the whole thing (build + the check) | — |

**S2 placement (2026-12-08):** components 2–4's protocol code is the pure-JVM module `apps/android/selfadb`
(`com.example.simcompanion.selfadb.{crypto,pair,key,tls,client}`), tested on any host and against the real adb;
only the thin Android adapters (NsdManager discovery, the Conscrypt exporter lambda for `SslSocketPairingChannel`,
key storage) live in `:app` under `gateway/selfadb/…`, added with the product flavour in S5.

The product helper is a **rename and hardening** of the existing `apps/android/labhelper` (`HelperMain`, `CallAudio`,
`ToneDetector`, `Frames`, `HelperAuth`, `PeerUid`, `CaptureBacklogGuard`). The lab keeps its copy and its USB-only
entry point; the product gets its own entry point, its own nice-name, and a framed PCM/control protocol to the app (the
lab helper's `probe`/`selftest` commands are **not** shipped).

## 5. Security and privacy — the constraints from ADR-0011, now as requirements

ADR-0011's R9 "forbidden" list was written when R9 was lab-only. D39 moves R9 into the product, so these become
**product requirements** (what the build must do), not prohibitions:

- **First enablement is always the user's**, guided, never programmatic. (Was: "turning on debugging programmatically"
  — still forbidden to do it *in code without the user*; allowed and required to *guide the user to do it*.)
- **The adb endpoint stays local.** localhost / this-device only; never exposed to another host or the wider network.
- **No call audio is stored** anywhere, and **none goes to a server** (spec §08). Live relay between the user's own two
  phones only, over the authenticated Noise link.
- **Disclosure.** The onboarding, the Settings screen and the help/licences page state in plain language what turning on
  Wireless debugging means on the user's phone, and that it is a security-posture change on **their own** device.
- **Reboot re-enable** (`WRITE_SECURE_SETTINGS`, `settings put global adb_wifi_enabled`): **automatic, like iTell**
  (owner decision 2026-12-08, §9 item 1), **disclosed** in onboarding and help, and **reversible** from inside the app
  with a switch. The first enablement stays the user's.
- **Supported-phone honesty.** The supported set is enumerated (spec §30); an unsupported phone gets a clear state.

### Still forbidden (unchanged from ADR-0011 and CLAUDE.md)

Exploits; root; disabling OS protections; exposing adb beyond the local device; accessibility or notification scraping
to capture audio; downloading helper or executable code from outside the store; keepalive tricks (silent audio, fake
calls, PushKit/`voip` without a real VoIP service); private iOS APIs; the USSD system-dialog automation; an
unauthenticated proxy; an APK self-updater (`REQUEST_INSTALL_PACKAGES`); SMS read/delete via a `WRITE_SMS` appop over
adb; any custom cryptographic handshake. Telling users to disable Play Protect: never.

## 6. Build flavour and packaging

- The capability ships in the **product** channel(s) the owner chooses (`direct` first; `googleplay` only once the Play
  SMS/Call-Log declaration and privacy policy are in place — §9). It is **not** in `development`, and **not** in `lab`
  (the lab keeps the USB-only test helper).
- `scripts/check-release-clean.sh` gains a rule so the self-ADB capability is present only in the chosen product
  variants and absent from any variant that must not carry it; `scripts/check-lab-isolation.sh` keeps lab/privileged
  code and `INTERNET` out of `development`/`release` as today. (S5 wires these; the exact variant map is an S5 task.)
- The gateway app's manifest still declares **no** call-audio permission; it declares `WRITE_SECURE_SETTINGS` only in
  the product flavour, and only if the reboot-re-enable option ships (§9).

## 7. Honest status states (the home "call audio" card)

A single state machine drives the card; every state has copy that tells the truth:

| State | When | Card reads (fa, to be finalised in COPY-RULES) |
|---|---|---|
| `NEEDS_SETUP` | Wireless debugging off, or not paired | "برای صدای تماس، اشکال‌زدایی بی‌سیم را روشن کنید" + guide |
| `PAIRING` | pairing in progress | "در حال اتصال روی همین گوشی…" |
| `CONNECTING` | paired, starting the helper | "در حال آماده‌سازی…" |
| `ACTIVE` | helper serving, audio path up | "صدای تماس فعال است" (only here) |
| `DEGRADED` | helper/link reconnecting | "اتصال موقتاً قطع شد، در حال تلاش دوباره" |
| `DISCONNECTED_AFTER_REBOOT` | adb off after a restart, re-enable needed | "بعد از روشن شدن گوشی باید دوباره فعال کنید" |
| `NOT_SUPPORTED` | capture/inject unavailable on this phone | "این گوشی از صدای تماس پشتیبانی نمی‌کند" |

No state ever claims audio is flowing unless the helper confirms it is.

## 8. Testing plan

- **Host (now, every CI run):** the enablement state machine; the mDNS record parser; the pairing codec and the adb
  message framing against a local reference; the helper lifecycle/reconnect/reboot state machine; the status state
  machine; the flavour release-clean check. JVM / Robolectric, in `:app` and `:core`, plus `scripts/mutation-smoke.sh`
  entries for each new invariant.
- **Device (owner only, D19):** the full flow on the owner's phones — enable, pair on-device, start the helper, a live
  call with a consenting line, capture and injection judged by ear, reboot recovery, and a probe of what the phone
  supports. **Feasibility level** until, and only until, the G2-MEDIA three-device procedure (spec §19) is run on a
  fixed product configuration. A PASS on the owner's phone is **not** G2-MEDIA and **not** a sales claim.

## 9. Open owner decisions (carried to STATE / BACKLOG)

1. **Reboot re-enable: RESOLVED (owner, 2026-12-08) — automatic, like iTell.** After a reboot the app re-enables
   Wireless debugging itself via `WRITE_SECURE_SETTINGS` (which the user granted once, over adb, during setup) and
   reconnects, with a clear disclosure in onboarding/help and a switch to turn it off. The app still never performs the
   *first* enablement in code — the user does that. (The build keeps the off switch; the default is now "on/auto".)
2. **Distribution channel per brand:** `direct` APK first; Google Play requires the SMS/Call-Log **permissions
   declaration** + a **privacy policy** + the data-safety form (owner's Play Console). Cafe Bazaar / Myket policy for
   this pattern is UNKNOWN.
3. **Supported-phone list:** which phones we claim to support (enumerated honestly; grows as device runs pass).
4. **Consent / recording law** per target market (owner + counsel; ADR-0011 owner decision 8).
5. **Final app IDs (D01):** still `com.example.simcompanion.*` placeholders until the owner decides.

## 10. Workstream steps (WS-SELFADB, maps to BACKLOG)

- **S1 — design.** This document + ADR-0011 Revision 1. *(this change)*
- **S2 — on-device pairing + ADB client**, host-tested (components 2–4 of §4). *Done on the host — §11.*
- **S3 — product helper + lifecycle service + reconnect across reboot** (components 5–6).
- **S4 — audio path**: wire the helper's PCM frames into the existing Opus / `MediaSendQueue` / `CallAudioEngine` /
  LK1 MEDIA plumbing.
- **S5 — onboarding flow** matching iTell's steps (enablement guide, QR/code pairing, SMS/call-log grants, honest
  states) + flavour packaging + the release-clean rule.
- **S6 — the product UI becomes the default** (D21 lift): the shell is the app, the debug/developer scaffolding is out
  of the shipping variants.
- **S7 — device runs with the owner** (D19); then store-prep up to the owner-only boundary (§9 items 2–5).

## 11. S2 result (2026-12-08) — what is proven and what only the device can prove

**Built** (`apps/android/selfadb`, pure JVM, AUTOMATED_TEST_VERIFIED on the host):

- `crypto/Spake2` — BoringSSL's SPAKE2 (edwards25519, password-scalar hack on) ported to Kotlin over EdDSA-Java's
  ref10 arithmetic; `crypto/HkdfSha256`.
- `pair/` — `PairingSession` (client = Alice, server = Bob; exporter `"adb-label\0"`, 64 bytes, appended to the
  code), `PairingPacket` (6-byte header, 1..16384 payload), `PeerInfo` (8192 bytes), `PairingCipher` (HKDF →
  AES-128-GCM, little-endian counter nonces), `PairingQr` (`WIFI:T:ADB;S:…;P:…;;`, the format AOSP Settings
  `AdbQrCode` parses), `AdbMdns` service types.
- `key/` — `AdbPublicKey` (the 524-byte `android_pubkey` struct + `base64 label` line), `SelfSignedCertificate` (the
  AOSP `x509_generator` certificate, built with a small DER writer: Android has no public certificate builder).
- `tls/` — `AdbTls` (TLS 1.3 only, always present our one key, accept any adbd certificate or one pinned at pairing),
  `SslSocketPairingChannel` (JSSE socket + injected exporter; on Android `SSLSockets.exportKeyingMaterial`).
- `client/` — `AdbMessage` (24-byte header codec), `AdbConnection`/`AdbStream` (CNXN → A_STLS → TLS → device CNXN;
  `exec:` streams with OKAY flow control; legacy AUTH refused as "not paired").

**Proven on the host:**

1. The real platform-tools `adb pair` (BoringSSL SPAKE2 as Alice) **paired with our pairing session** acting as adbd
   ("Successfully paired to 127.0.0.1:… [guid=adb-SCINTEROP-gw01]"); the key line it sent equals its `adbkey.pub`,
   and our encoder rebuilds that line from its private key file byte for byte; a wrong code fails on both sides.
2. The SPAKE2 vector pinned in `Spake2VectorTest` is reproduced by an **independent** Python implementation
   (`scripts/selfadb/spake2_reference.py --check`, plain integers, no shared code).
3. The real `adb connect` + `exec-out`/`shell` work against our test adbd (`FakeAdbd`: STLS, TLS 1.3 with client
   certificate, banner, streams) and an unknown key gets no device — and our `AdbConnection` passes the same flows
   against that fake (plus pinning, AUTH refusal, 300 KB through a `cat` stream).

**Only the device can prove (S7, with the owner):** that Conscrypt's `SSLSockets.exportKeyingMaterial` passes adb's
label with its trailing NUL unchanged; that the gateway reaches its own adbd pairing and connect ports on
`127.0.0.1` (or its own Wi-Fi address) and finds them with `NsdManager`; that Settings' "Pair device with QR code"
accepts our QR; whether adbd presents the **same** certificate on the pairing and connect ports (if yes, pinning it
is the "adb proof"; if not, the proof falls back to the paired-key check plus the local-only address); our client
against the real adbd (the fake is checked against the real adb host, not against adbd).

## Appendix A — iTell's iOS app, read from the device (2026-12-08)

Read from the owner's connected iPhone with `ideviceinstaller list --xml` (the `installation_proxy` service; no
jailbreak, no DDI; the app's own code was **not** touched — an App Store iOS binary is FairPlay-encrypted). Team ID and
device identifiers withheld. These are the app's **own declarations** (what iOS shows the user as permission prompts),
not inference:

- Bundle `com.itellapp.app`, "iTell" **v1.7 (build 15)**; **SignerIdentity "Apple iPhone OS Application Signing" →
  installed from the App Store**; **MinimumOSVersion 18.0**.
- `UIBackgroundModes = [bluetooth-central, voip, audio]`.
- Entitlement keys: `com.apple.developer.calling-app`, `com.apple.developer.messaging-app`,
  `com.apple.developer.networking.HotspotConfiguration`. **No** NetworkExtension/VPN entitlement.
- Usage strings (iTell's own words): local network — "iTell connects directly to your own Android phone over Wi-Fi …
  to keep calls going when Bluetooth is weak"; microphone — "only during calls you make or answer **through your
  Android phone**"; camera — "to scan the pairing code shown on your Android phone".

What this establishes (from the manifest, not guesswork):

1. **The iOS app is the companion to the Android phone.** Its mic/calls are "through your Android phone"; it has no
   mechanism to capture the iPhone's own cellular call (iOS exposes none to any App Store app). This matches our
   architecture and ADR-0006. We are not behind iTell on iOS — iTell's iPhone app is a companion too; the call-audio
   engine is the Android SIM phone (R9), which WS-SELFADB builds.
2. **Transport is BLE (central) primary + local Wi-Fi fallback**, directly to the Android phone — **no VPN tunnel on
   iOS** (unlike iTell's Android companion `com.itellapp.second`, which used VpnService+SOCKS5). This matches our LK1
   BLE link.
3. **The companion role is App-Store-eligible** (this build is store-signed).
4. **It keeps call audio alive with CallKit:** `voip`+`audio` background modes and the iOS 18
   `com.apple.developer.calling-app` capability. This bears directly on **SC1-F7** (CallKit refused our app on this
   iPhone): the path is **viable**; our gap is the correct iOS 18 calling-app capability + provisioning (owner's Apple
   Developer account), not a platform dead end. Needs iOS 18+. It also uses `com.apple.developer.messaging-app` (iOS 18
   default-messaging capability) for its SMS role.

No iTell code, artwork or branding was copied; only its declared capabilities were read.
