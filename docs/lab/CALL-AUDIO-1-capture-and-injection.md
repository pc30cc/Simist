# CALL-AUDIO-1 — Call-audio capture and iPhone-microphone injection: each leg, what is proven, what blocks it

- **Status:** DOCUMENTED (research record, 2026-12-05, coordinator). Nothing in this file was run on a phone.
- **Owner's request (2026-12-05, item 7):** investigate call-audio capture and the injection of the iPhone microphone
  separately; do not name the missing SIM or third line as the only blocker unless the technical path is already
  proven.
- **Builds on:** ADR-0006 rev 2 (four problems P1–P4, routes R1–R10), LAB-001 (H1–H6, authorized by D04),
  `docs/lab/LAB-001-procedure.md`, EV-LAB-001-H1-android-1, ADR-0008 (L2CAP channels; MEDIA amendment), WS-A/WS-G
  (TEST_RESULTS #148, #155, #156), the L2CAP device run (TR #158–#161).

## Answer in one paragraph
The technical path is **not** proven for either direction. On our gateway phone only the precondition H1 is measured
(the shell uid holds `CALL_AUDIO_INTERCEPTION`, `CAPTURE_AUDIO_OUTPUT` and `MODIFY_PHONE_STATE`; the audio policy lists
the telephony TX/RX devices). Whether the hidden interception API answers on this OEM build (H2), whether it captures
the far party (H3) and whether audio injected through it reaches the far party (H4) are open. H3 and H4 need a live
cellular call, hence a SIM in the gateway and a consenting far end; H2 does not. Independently of every lab result,
the only route found (a helper started as the shell uid over USB debugging, R9) is not a store-app privilege, so a lab
PASS would still leave the product without a supported path (ADR-0006). The missing SIM is therefore one blocker
among four, not the only one.

## The legs, one by one
"Downlink" is what the far party says; "uplink" is what the far party hears.

| Leg | What has to work | Route | Proven (where) | Not proven | Can be measured without a SIM | Needs a live call |
|---|---|---|---|---|---|---|
| D1 Capture on the gateway (P1) | the gateway reads the far party's voice during a cellular call | R9 shell-uid helper + R3 `getCallDownlinkExtractionAudioRecord`; fallback R1 `VOICE_DOWNLINK` | H1 only: grants and the TELEPHONY_RX device in the audio policy (EV-LAB-001-H1-android-1) | the API answers for the shell uid on this build (H2); it returns the far party's audio, not silence (H3) | H2 at idle (see "No-SIM steps", N1) | H3 |
| D2 Downlink to the iPhone (P4) | captured audio crosses the local link to the iPhone | MF1 frames, Opus 16 kHz mono 20 ms, on the L2CAP MEDIA channel of the authenticated session | the L2CAP BULK channel on the phones (TR #161: 20 records byte-equal, 135 kbit/s, echo median 714 ms for records up to 65 536 B); MF1/Opus/jitter buffer host tests (TR #148) | the MEDIA channel on the phones; frame-size latency; behaviour with the iPhone locked during a call | small-record latency over the existing debug BULK user (N2) | the MEDIA channel itself (offered only while a call is ACTIVE, WS-G) |
| D3 Playback on the iPhone | the iPhone plays the downlink in a CallKit call | CallKit + `AVAudioSession` (public API); our engine runs only between CallKit `didActivate` and `didDeactivate` (WS-G) | host tests only (TR #155, #156) | the engine on the phone; locked screen during a call | not without a CallKit call (N3, owner decision) | yes, as part of the media step |
| U1 iPhone microphone | the iPhone captures its user's voice during the CallKit call | same engine, `AVAudioSession` play-and-record (public API) | host tests only | on the phone | not without a CallKit call (N3) | yes, as part of the media step |
| U2 Uplink to the gateway (P4) | the iPhone's frames cross to the gateway | MEDIA channel, as D2 | as D2 | as D2 | N2 | as D2 |
| U3 Injection on the gateway (P3) | the far party hears the iPhone user | R9 + R3 `getCallUplinkInjectionAudioTrack` (system usage `USAGE_CALL_ASSISTANT`, routed to TELEPHONY_TX) | H1 only: grants, TELEPHONY_TX and `incall_music_uplink` in the audio policy | H2; H4 judged on the far end, never on the gateway (its `VOICE_UPLINK` can be blind to injected audio); whether the gateway's own microphone must be kept out (Tether needed a Samsung vendor parameter on another model; we do not write vendor parameters) | H2 at idle (N1) | H4 |
| Product | a store-installed app does D1 and U3 | none found (ADR-0006: R1/R3/R4 are system-only, R5 undocumented, R6 VoIP only, R8 system-only) | — | — | — | — |

## The four blockers, kept apart
1. **Technical, open, independent of the SIM:** H2 on this build; H3; H4 with the gateway's microphone kept out; the
   MEDIA channel's latency and its behaviour with the iPhone locked during a call.
2. **A live cellular call:** H3, H4, the media step with the iPhone and G2-MEDIA need the gateway in a real call: a SIM
   in the gateway and a consenting far end. For H2–H4 only the gateway and the far end take part (the iPhone is not
   used), so the far end can be any line whose user consents, the owner's own included; a third phone is needed only
   for the three-device procedure of G2-MEDIA (spec §19: gateway, iPhone as the handset, far end).
3. **Product:** R9 exists only while a computer-started USB debugging session runs; it ends at reboot or when debugging
   stops, and it is not a privilege a store app receives. Its store eligibility is unknown (LAB-001). A lab PASS is a
   feasibility record, never a product claim (ADR-0006, spec §19); the capability flags stay UNAVAILABLE.
4. **Owner decisions:** D04 covers LAB-001; the media step re-pairs the iPhone with the lab build and back
   (LAB-001-procedure "Call audio on the iPhone"); N3 below needs a decision of its own.

## AOSP facts checked on 2026-12-05 (S36 re-fetched, S42 new)
- `AudioService#isPstnCallAudioInterceptable()` (main, S42) enforces `CALL_AUDIO_INTERCEPTION` and then returns true
  exactly when the device list (`GET_DEVICES_ALL`) holds both `DEVICE_OUT_TELEPHONY_TX` and `DEVICE_IN_TELEPHONY_RX`:
  "if (uplinkDeviceFound && downlinkDeviceFound) { return true; }". **It has no call-state condition.**
- `AudioManager#getCallUplinkInjectionAudioTrack` and `#getCallDownlinkExtractionAudioRecord` (main, S36, same file
  as fetched on 2026-12-03, sha256 prefix 7d3230e01dfd8bb8) throw `IllegalStateException(" not available in mode …")`
  unless the audio mode is `MODE_IN_CALL`, `MODE_CALL_SCREENING` or `MODE_CALL_REDIRECT` (PSTN) or
  `MODE_IN_COMMUNICATION`/`MODE_COMMUNICATION_REDIRECT` (VoIP), and `UnsupportedOperationException(" PSTN Call audio
  not accessible ")` for PSTN when the probe above is false. The track uses
  `setSystemUsage(AudioAttributes.USAGE_CALL_ASSISTANT)` with the call redirection mode; the record uses the internal
  capture preset `VOICE_DOWNLINK`. Formats: PCM 16-bit or float, 8–48 kHz, mono or stereo.
- **Correction for LAB-001-procedure H2:** its expectation "probe with the call idle (expect false/absent)" does not
  follow from AOSP main. On a build that behaves like AOSP the idle probe is true whenever both telephony devices are
  listed; the call-state gate is in the track and record builders. So H2 at idle measures whether the hidden API
  answers for the shell uid on this OEM build and whether the devices are listed outside a call; it says nothing about
  audio. OEM builds may differ: measure, do not assume.
- The shell uid also holds `MODIFY_PHONE_STATE` (H1), so a shell process could switch the audio mode to
  `MODE_IN_CALL` without a call and build the track and record. **Not done here:** it changes the phone's audio state
  outside a call and proves nothing about audio reaching a call.

## No-SIM steps (proposed; each needs the owner's window; nothing run)
- **N1 — H2 at idle.** The lab build (`com.example.simcompanion.gateway.lab`, its own application id) installed by the
  owner on the gateway; `lab-001-run.sh` stops at "H2(idle)" with the helper's one-shot `probe` over USB adb
  (read-only: SDK, uid, audio mode, interceptable flag, telephony devices). It changes no setting, no app data and no
  key of the normal build. Pass: the method answers without `SecurityException`/`NoSuchMethodException`; the value and
  the device list are recorded. A false value with both devices listed would contradict AOSP and is itself a finding.
  The rest of `lab-001-run.sh` (H3, H4) waits for a call.
- **N2 — frame-size latency on the local link.** The existing debug BULK user of the L2CAP run (TR #161) with records
  of an Opus frame's size (about 60–100 B every 20 ms) instead of up to 64 KiB; echo time per record, losses, queue
  depth; the iPhone in front, then (with `bluetooth-central` from ADR-0009, once built) in the background. A debug
  test only; it is not MEDIA and not call audio. Needs a small change to the BULK test's record sizes and pacing.
- **N3 — the iPhone's audio leg without a cellular call (owner decision first).** The iPhone engine starts only inside
  a CallKit call, and the only calls today come from the gateway's real cellular calls. A tester-started, debug-only
  CallKit test call carrying a synthetic tone both ways would measure D3, U1 and the MEDIA channel on the phones. It
  is close to the forbidden "fake call" (CLAUDE.md, keepalive tricks): it would be debug builds only, started by a
  person each time, never automatic, never used to keep anything alive, never in a release build, and never reported
  as cellular or G2 evidence. **Not built and not proposed for building until the owner decides.**

## What a live call adds (SIM in the gateway and a consenting far end)
H2 during the call, H3, H4 (far end's detector), H5 (persistence and revocation), then the media step with the iPhone
(LAB-001-procedure), and only with the three-device procedure the G2-MEDIA evidence. Never a recording: detector
scores and RMS only (LAB-001 "Forbidden").

## Sources
- S36: AOSP `platform/frameworks/base` main `media/java/android/media/AudioManager.java` (re-fetched 2026-12-05 from
  android.googlesource.com, `?format=TEXT`; sha256 prefix 7d3230e01dfd8bb8, identical to the 2026-12-03 copy).
- S42: AOSP `platform/frameworks/base` main `services/core/java/com/android/server/audio/AudioService.java` (fetched
  2026-12-05 the same way; sha256 prefix 14a3b75bdf1a58db), `isPstnCallAudioInterceptable()`.
- EV-LAB-001-H1-android-1 (our H1 measurement), ADR-0006 rev 2 (routes, X13 Tether's single-phone report).
