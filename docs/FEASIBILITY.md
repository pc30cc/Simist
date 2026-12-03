# Feasibility matrix (WP-A03)

As of 2026-12-03. **No row is DEVICE_VERIFIED**: no physical device was available.
"Documented" columns come from `docs/SOURCES.md`; they are not proof that our build works.
Configuration for every row: *none tested*.

Legend: **DOC-OK** documented as possible for some app type (conditions listed) ·
**DOC-NO** documented as not available to ordinary store apps · **UNKNOWN** not settled by
sources · **CONDITIONAL** only under listed conditions.

## Android gateway

| Capability | Documented route (ordinary store app) | Permissions / role | Store-policy condition | Doc status | Verified |
|------------|---------------------------------------|--------------------|------------------------|------------|----------|
| local_transport (BLE peripheral) | BluetoothLeAdvertiser + BluetoothGattServer | BLUETOOTH_ADVERTISE, BLUETOOTH_CONNECT | none special | DOC-OK; per-device `isMultipleAdvertisementSupported` must be checked (diagnostics app reads it) | NO |
| secure_pairing | app-level (ADR-0005) | camera (QR) on scanning device | none | depends on ADR-0005 | NO |
| sms_receive | SMS_RECEIVED_ACTION broadcast | RECEIVE_SMS (hard-restricted, installer allowlist) | Play: Permissions Declaration; candidate categories "Connected device companion apps" / "Cross-device synchronization or transfer of SMS or calls" (S12). Android 17 target: OTP SMS delayed 3 h unless exempt (S19) | DOC-OK, CONDITIONAL | NO |
| sms_history_read | SMS content provider | READ_SMS (hard-restricted) | as above | DOC-OK, CONDITIONAL | NO |
| sms_send | SmsManager.createForSubscriptionId + divideMessage/sendMultipartTextMessage, sent/delivery PendingIntents | SEND_SMS (hard-restricted) | as above | DOC-OK, CONDITIONAL | NO |
| call_state_observe (coarse) | TelephonyCallback / TelecomManager.isInCall | READ_PHONE_STATE | — | DOC-OK (coarse only; no per-call id/remote party detail without InCallService) | NO |
| call_state_observe (per call) | InCallService | ROLE_DIALER **or** wearable-companion path (MANAGE_ONGOING_CALLS `signature\|appop` + CDM association with a physical wearable) | becoming default dialer requires a full dialer UI (S03) | CONDITIONAL; wearable path likely **not applicable** to an iPhone peer | NO |
| call_answer / call_reject / call_end | (a) InCallService `Call.answer/reject/disconnect` (role as above); (b) deprecated `TelecomManager.acceptRingingCall/endCall` | (a) ROLE_DIALER; (b) ANSWER_PHONE_CALLS | (b) deprecated since API 29 — behaviour on API 33–37 must be device-tested | CONDITIONAL | NO |
| call_outgoing | TelecomManager.placeCall | CALL_PHONE | emergency/USSD guards required (spec §16) | DOC-OK | NO |
| dtmf | InCallService `Call.playDtmfTone` | ROLE_DIALER (or wearable path) | — | CONDITIONAL (dialer role) | NO |
| dual_sim_select | SubscriptionManager + per-subscription SmsManager / PhoneAccountHandle | READ_PHONE_STATE (+ above) | — | DOC-OK (not yet researched in depth) | NO |
| **cellular_audio_downlink** (P1 capture downlink) | MediaRecorder/AudioRecord VOICE_DOWNLINK / VOICE_CALL | **CAPTURE_AUDIO_OUTPUT — system/pre-installed only** | — | **DOC-NO** (S01, S02) | NO |
| (P2 capture uplink — verification aid only, no product flag) | VOICE_UPLINK | CAPTURE_AUDIO_OUTPUT (system only) | — | DOC-NO (S01) | NO |
| **cellular_audio_uplink** (P3 inject companion mic into uplink) | **no public API found**; the only injection API found is hidden `AudioManager#getCallUplinkInjectionAudioTrack` | `CALL_AUDIO_INTERCEPTION` (`signature\|privileged\|role`, SystemApi) | — | **No public route found; hidden API system-only** (S03, S36). Not derived from CAPTURE_AUDIO_OUTPUT | NO |
| local media transport (P4 app audio between phones) | L2CAP CoC / sockets ↔ CBL2CAPChannel / NWConnection | BLUETOOTH_CONNECT; iOS Bluetooth/local-network permission | — | DOC-OK; latency untested (S20, S21) | NO |
| android_reboot_recovery | BOOT_COMPLETED → connectedDevice FGS allowed (not on Android 15 boot-restricted list) | FGS permissions + BT runtime perms | — | DOC-OK, needs device test | NO |
| local_wifi | ordinary LAN sockets | ACCESS_LOCAL_NETWORK when targeting 37 (S22) | — | DOC-OK (P1) | NO |
| wifi_aware | Wi-Fi Aware APIs | per S08 | — | UNKNOWN (P2) | NO |

## iOS companion

| Capability | Documented route | Doc status | Verified |
|------------|------------------|------------|----------|
| BLE central + background | CoreBluetooth `bluetooth-central` background mode, state restoration | DOC-OK with lifecycle limits (S05) | NO |
| ios_suspended_delivery | relaunch/wake on pending BLE event | DOC-OK if a BLE event is pending (S05) | NO |
| ios_locked_delivery | same, after first unlock only | CONDITIONAL: not before first unlock after reboot (S05) | NO |
| ios_force_quit_recovery | none by default; iOS 26+ exception only for AccessorySetupKit-set-up accessories | **UNKNOWN** whether an Android phone can be such an accessory (S05) | NO |
| CallKit incoming presentation from a BLE event | `CXProvider.reportNewIncomingCall` — docs show push as an example trigger | UNKNOWN for BLE-triggered reporting; must not rely on internet push (E07) | NO |
| microphone / playback (companion side of audio) | AVAudioSession / AVAudioEngine | DOC-OK — but useless for G2-MEDIA without the Android side | NO |
| local network | NWConnection + local-network permission | DOC-OK with prompt caveats (S22) | NO |
| wifi_aware | iOS 26+, iPhone 12+ | DOC-OK on Apple side; Android interop UNKNOWN (S07) | NO |

## Gate implications (evidence-based, preliminary)

1. **G2-MEDIA is the decisive blocker. No supported production path for genuine
   bidirectional cellular media has yet been established for this implementation.**
   The four problems are separated in ADR-0006 (P1 downlink capture, P2 uplink capture,
   P3 uplink injection, P4 app-audio transport):
   - Capture (P1, P2) is documented as system-only (CAPTURE_AUDIO_OUTPUT, S01/S02).
   - For injection (P3), no public API was found. The only API found (hidden, AOSP) needs
     CALL_AUDIO_INTERCEPTION, which is system-only (S36).
   - Transport (P4) is ordinary app networking.

   These are documentation findings, not device-tested results.
2. The competitor publicly describes a route based on **Wireless debugging + a helper**
   (S04, vendor claim, kept separate from our evidence). A debugging-assisted route is
   proposed only as the isolated laboratory investigation `docs/lab/LAB-001-…` (spec §19
   item 4). It does not assume that enabling debugging gives an app any privilege.
   **Not started; requires owner authorization** (decision D04).
3. **G2-CONTROL** (SMS + call control) looks documented-feasible but CONDITIONAL on Play's
   restricted-permission declaration (store distribution) and, for full call control/DTMF,
   on holding ROLE_DIALER (which carries the obligation to ship a complete dialer UI).
   Cafe Bazaar/Myket policies for these permissions are not yet researched.
4. **G2-LIFECYCLE**: iOS force-quit recovery is not available by default; locked/suspended
   delivery depends on pending BLE events after first unlock. Claims must be per state.
5. Commercial full-calling work stays forbidden (spec §07) until G2-MEDIA passes on the
   approved mechanism. See ADR-0006 and docs/RISKS.md R01.

## Next experiments (need hardware)
- E-DIAG-1: install both diagnostics apps; record capability output (procedure
  `tests/procedures/DIAG-001.md`).
- E-BLE-1 (WP-B03): Android peripheral advertising + iOS central discovery on the real pair.
- E-SMS-1 / E-CALL-1 (WP-C01/C02): permission/role routes on a consenting test line.
- E-MEDIA-0 (WP-C03): in a test-only build, as an ordinary app, record the documented denial of
  VOICE_DOWNLINK capture (P1) and confirm that no public injection path (P3) exists on that device. This turns the
  documentation findings into a device record. No real conversations are recorded.
- LAB-001 (only after D04): shell-uid hypotheses H1–H6, see `docs/lab/`.
