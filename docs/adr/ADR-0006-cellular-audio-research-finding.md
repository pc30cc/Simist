# ADR-0006 — Cellular call audio: research finding and scope consequence

Status: ACCEPTED as a research record. Revision 2, 2026-12-03 (revision 1 of the same day
conflated capture and injection; see "Corrections"). The scope decision is OPEN (D04).

## Conclusion

**No supported production path for genuine bidirectional cellular media has yet been
established for this implementation.** Every route found for capturing call audio or
injecting audio into a cellular call needs a privilege that an ordinary store-installed app
does not receive. This is a documentation finding. It has not been tested on a device, and
it is not a proof that no route exists.

## Four separate problems

| # | Problem | Needed by the product? |
|---|---|---|
| P1 | Capture the **cellular downlink** (what the remote party says) on the Android phone | yes: it is played on the iPhone |
| P2 | Capture the **cellular uplink** (what the Android phone sends) | no: it is only a verification aid |
| P3 | **Inject** the iPhone microphone signal into the Android **cellular uplink** | yes: the remote party must hear the iPhone user |
| P4 | **Transport** application audio between the two phones over the local link | yes |

A route that solves one problem says nothing about the others. In particular, the
documentation of CAPTURE_AUDIO_OUTPUT is about **capture** (P1, P2). It is not evidence for or
against **injection** (P3).

## Evidence by candidate route

Labels:
- **[DOC]** official reference or guide page.
- **[AOSP]** AOSP source on `main`. This is not proof of behaviour on OEM builds.
- **[INF]** our inference.

The source ids are defined in `docs/SOURCES.md`.

| Route | Problem | Exact API | Privilege / condition | Device conditions | Distribution assumption | Status for us |
|---|---|---|---|---|---|---|
| R1 Voice audio sources | P1, P2 | `AudioRecord`/`MediaRecorder` with `AudioSource.VOICE_DOWNLINK` (3), `VOICE_UPLINK` (2), `VOICE_CALL` (4) | `CAPTURE_AUDIO_OUTPUT`: "reserved for use by system components and … not available to third-party applications" [DOC S01]; AOSP protection `signature\|privileged\|role` [AOSP S36] | active call; HAL must route the call stream to capture | system or privileged pre-installed app (S02) | not available to a store app [DOC] |
| R2 Playback capture | (P1) | `AudioPlaybackCaptureConfiguration` + MediaProjection | `RECORD_AUDIO` + user consent; only `USAGE_MEDIA/GAME/UNKNOWN` capturable [DOC S39] | playing app allows capture | store app | does not cover call audio. Telephony audio is mixed from the radio layer, not app playback [DOC S39 / INF] |
| R3 Hidden call-audio interception | P1 and **P3** | `AudioManager#getCallDownlinkExtractionAudioRecord`, `#getCallUplinkInjectionAudioTrack`, `#isPstnCallAudioInterceptable` | `@SystemApi @TestApi @hide`, `CALL_AUDIO_INTERCEPTION` (`signature\|privileged\|role`, "Not for use by third-party applications"); "reserved to system apps with privileged permission" [AOSP S36] | audio mode `MODE_IN_CALL`/`CALL_SCREENING`/`CALL_REDIRECT` for PSTN; `isPstnCallAudioInterceptable()` true. That depends on the device audio configuration, which must expose `TELEPHONY_TX`/`TELEPHONY_RX` [AOSP S36] | system/privileged or role holder; the only role found that grants it is `ROLE_SYSTEM_CALL_STREAMING` (`systemOnly`) [AOSP S38] | the **only injection API found**; not available to a store app [AOSP] |
| R4 Background audio processing | P1, P3 | `Call#enterBackgroundAudioProcessing` / `exitBackgroundAudioProcessing` | `@SystemApi @hide`, "can only be called by the default dialer app" [AOSP S40]; the public `ROLE_DIALER` does not grant `CAPTURE_AUDIO_OUTPUT`/`CALL_AUDIO_INTERCEPTION` [AOSP S38] | carrier call in a dialer that is also a system app | system dialer | not available to a store app |
| R5 Telephony device routing | P3 | `AudioDeviceInfo.TYPE_TELEPHONY` with `AudioTrack#setPreferredDevice`, `AudioManager#setCommunicationDevice` | `MODE_IN_CALL` can only be selected with `MODIFY_PHONE_STATE` [DOC S41]. No document says an app track routed this way reaches the uplink | device must list the type | — | **UNKNOWN**; no documented route; nothing found to build on |
| R6 Call streaming | P1, P3 for **VoIP** | `CallStreamingService`, `CallControl#startCallStreaming` | `@SystemApi`; `BIND_CALL_STREAMING_SERVICE` is `signature`; the role is `systemOnly` [AOSP S38]. `TelecomManager#addCall` rejects SIM-subscription PhoneAccounts [DOC S03] | self-managed VoIP calls | system | does not apply to carrier calls |
| R7 InCallService / dialer role | none (control only) | `InCallService`, `Call.answer/reject/disconnect/playDtmfTone`, `setAudioRoute`, `requestCallEndpointChange`, `setMuted` | `ROLE_DIALER`, or the wearable-companion path with `MANAGE_ONGOING_CALLS` (`signature\|appop`) [DOC S03] | — | store app with a full dialer UI | call **control** and audio **routing** only; exposes no audio stream [DOC S03] |
| R8 Bluetooth hands-free role | P1, P3 | Android `BluetoothHeadsetClient` (`@SystemApi`); iOS: no public HFP hands-free/LE Audio sink API found | system only (Android) [DOC S09 / AOSP] | — | — | not available to apps on either side |
| R9 Shell-uid helper (debugging-assisted) | P1, P2, P3 (hypothesis) | code started as `com.android.shell` uid (adb / Wireless debugging), calling R1/R3 | AOSP Shell manifest requests `CAPTURE_AUDIO_OUTPUT` and `CALL_AUDIO_INTERCEPTION` ("CTS test - CallAudioInterceptionTest") [AOSP S37]. Whether an OEM build grants them, and whether R3 works there, is **unverified** | Developer options + Wireless debugging (or USB debugging); the helper dies on reboot or when debugging stops; device admin/OEM policy can block debugging [INF] | not a store-app privilege: it exists only while a debugging session runs | **lab hypothesis only**; see `docs/lab/LAB-001-debugging-assisted-call-audio.md`; needs D04 |
| R10 Local app-audio transport | P4 | Android `BluetoothDevice/BluetoothAdapter` L2CAP CoC (API 29), sockets; iOS `CBL2CAPChannel`, `NWConnection` | `BLUETOOTH_CONNECT` (runtime) / Bluetooth + local-network permission | — | store app | documented-feasible; latency/quality untested [DOC S20, S21] |

### What the R9 permissions do and do not show
- Shell permissions apply only to a process running as the shell uid. An installed app's own
  process does not get them because Wireless debugging is enabled [INF from S37].
- A `uses-permission` in the AOSP Shell manifest does not prove the following on a given phone:
  - that the permission is granted on that phone's OEM build;
  - that the hidden API is reachable there;
  - that the device's audio configuration exposes `TELEPHONY_TX`/`TELEPHONY_RX`;
  - that injected audio reaches the remote party, rather than being dropped, mixed or
    replaced by the microphone.
- Each of these is an open question for LAB-001.

## Third-party and competitor statements

These are kept separate from our evidence and have not been reproduced by us.

- **S04 (competitor, vendor claim):** setup requires Developer options and Wireless debugging. After
  pairing, the product "starts the call-audio helper", and it re-enables debugging after a
  reboot once Wi-Fi is reached. We do not know its mechanism, privileges or distribution
  status. We will not reverse-engineer it.
- **X09 (scrcpy documentation, third party):** a shell-run server can capture `VOICE_CALL`,
  `VOICE_UPLINK` and `VOICE_DOWNLINK` on Android 11+. It forwards audio to a computer and
  claims nothing about injection. This is consistent with R9 for capture only (P1, P2). It
  says nothing about P3.
- **X13 (Tether, open source, MIT; added 2026-12-04):** this is the first public source that names the mechanism
  for R9 + R3:
  - A shell-uid helper, started by `app_process` over the device's own Wireless debugging, calls
    `getCallDownlinkExtractionAudioRecord` and `getCallUplinkInjectionAudioTrack` in a call audio mode.
  - Fallbacks are `VOICE_DOWNLINK` and an `AudioTrack` routed to `TYPE_TELEPHONY`.
  - It reports per-device results for **one** phone (Galaxy A54, Android 17):
    - the shell holds `CALL_AUDIO_INTERCEPTION`, `CAPTURE_AUDIO_OUTPUT` and `MODIFY_PHONE_STATE`;
    - `isPstnCallAudioInterceptable()` is true;
    - the author's real calls carried the iPhone's voice, using a Samsung vendor parameter to keep the
      gateway microphone out;
    - `MODE_CALL_REDIRECT` silenced the downlink on real calls.

  **Own measurement, 2026-12-04 (EV-LAB-001-H1-android-1):** on our gateway test phone (Samsung SM-A185N, Android 17),
  the shell uid holds `CALL_AUDIO_INTERCEPTION`, `CAPTURE_AUDIO_OUTPUT` and `MODIFY_PHONE_STATE`, and the audio
  policy exposes `TELEPHONY_TX`/`TELEPHONY_RX` and `incall_music_uplink`. That is LAB-001 H1 PASS. Whether the
  APIs work in a live call (H2–H4) is still untested.

  This is the strongest third-party indication so far that P1 and P3 **can** be reached through R9 on some OEM
  builds. It does **not** change this ADR's conclusion (no supported production path for a store-installed app),
  the capability flags, or the status of R9 for our devices. Those questions remain LAB-001 hypotheses H1–H4,
  under D04. Review: `docs/product/tether-review.md`.

## Consequences

- The Android evaluator reports each direction separately:
  - **Downlink** (P1) is UNAVAILABLE with `permission_reserved_for_system:CAPTURE_AUDIO_OUTPUT` (S01, S02).
  - **Uplink** (P3) is UNAVAILABLE with `no_public_uplink_injection_api_found` and
    `injection_api_system_only:CALL_AUDIO_INTERCEPTION` (S03, S36). It no longer cites the
    capture permission.
  - A capture grant never upgrades the uplink flag.
  - Tests: `AndroidCapabilityEvaluatorTest`.
- G2-MEDIA is expected to remain BLOCKED/UNSUPPORTED for an ordinary store app. This
  expectation must be confirmed by E-MEDIA-0 on a real device. The full-calling commercial branch
  must not advance (spec §07, §19).
- Playing audio through `AudioTrack` or the speaker is never reported as uplink injection.
  A phone on speaker next to another phone is never media evidence.

## Options for the owner (D04; spec §07 "If G2 is blocked", P13)

1. **SMS + call-control companion.** Answer, reject, end, dial and DTMF, with call audio staying on the
   Android phone. This is an explicit scope change with revised claims, pricing and tests.
2. **LAB-001**: authorized debugging-assisted experiment on owned test devices. It runs in an
   isolated test-only flavor and is research only. It does not imply any product decision.
3. **Hardware accessory** (e.g. a Bluetooth hands-free bridge device). Needs a cost and compatibility study.
4. **OEM/carrier partnership.** Only if a real supported route exists.
5. Stop the full-calling branch.

Recommendation: continue with WP-B (secure local link) and WP-C01/C02 (SMS/control), which
are useful under options 1–4. Run E-MEDIA-0 on the real phone. Decide D04 afterwards.

## Corrections (revision 2)
- Revision 1 justified the uplink flag with `CAPTURE_AUDIO_OUTPUT`. That permission concerns
  capture only, so the injection finding is now cited from the injection API itself (S36).
- Revision 1 said both directions are "documented as unavailable". It is more precise to say: capture
  (P1) is documented as system-only [DOC]. Injection (P3) has no public API among the pages
  checked, and the one hidden API found is system-only [AOSP]. This is absence of evidence plus
  an AOSP restriction, not a public statement that injection is impossible.
