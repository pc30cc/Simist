# LAB-001 — Device procedure for H2–H6 (WS-M)

Companion to `docs/lab/LAB-001-debugging-assisted-call-audio.md` (the question, isolation and the hypotheses) and
ADR-0006 R9. Authorized by D04. This file is the step-by-step for the coordinator to run **with the owner** on the
phones; this workstream (WS-M) builds the helper and the lab app side and runs nothing on a device (D15).

A PASS here does **not** establish a supported production path (LAB-001, spec §19).

## Devices (spec §19, 3 devices)
- **A** — the owner's Android gateway test phone, USB-connected to the Mac. Developer options and USB debugging are
  enabled **by the owner, on the phone, by hand** — never scripted (LAB-001 "Owner actions required").
- **B** — the iPhone companion: not used by H2–H6; used by the media step after WS-G (section "Call audio on the
  iPhone" below).
- **C** — a **consenting** remote line. Its user agrees, out loud at the start, that a synthetic test phrase (not a
  real conversation) will be played and detected. No third party is ever recorded.

## What is installed / started
1. The owner installs the **lab** debug APK on A: application id `com.example.simcompanion.gateway.lab`
   (the `.lab` flavor; debug signing only; it sits beside the normal `.dev` build). This workstream does not sign or
   upload it; the coordinator builds `:app:assembleLabDebug`.
2. The tester's computer starts the shell-uid helper over **USB adb only**:
   `scripts/mac/lab-helper-start.sh`. It mints a one-shot token, resolves the lab app's uid, and runs
   `adb shell CLASSPATH=<lab apk> app_process / com.example.simcompanion.lab.helper.HelperMain serve <port> <token> <uid>`.
   It refuses if there is no USB device, and it changes no setting. It never turns debugging on, never uses Wireless
   debugging / `adb tcpip` / self-ADB (LAB-001 "Forbidden").
3. The person drives the run with `scripts/mac/lab-001-run.sh`; summarise with `scripts/mac/lab-001-report.py LOG_DIR STAMP`.

## Steps (mapped to the hypotheses)
> **Note 2026-12-05 (CALL-AUDIO-1):** on AOSP main `isPstnCallAudioInterceptable()` has no call-state condition (it
> is true when both telephony devices are listed, S42); the call-state gate is in the track and record builders. The
> idle expectation "false/absent" below therefore does not follow from AOSP: record the idle value as measured; it
> shows whether the hidden API answers for the shell uid on this build, not whether audio flows.

- **H2 — interceptable.** Probe with the call idle (expect false/absent), then during a live A↔C call (expect true).
  `lab-001-run.sh` records both `probe` snapshots.
- **H3 — downlink capture.** With the call up, C plays the **synthetic phrase** (`SynthPhrase`). The helper captures
  the downlink, computes an in-memory detector score (`ToneDetector`) and **discards the samples**. A score at or above
  `ToneDetector.PRESENT_THRESHOLD` means the far-end phrase was captured, not silence.
- **H4 — uplink injection.** The helper injects the synthetic phrase into the uplink. The far end **C runs its own
  detector**; `VOICE_UPLINK` on A can be blind to injected audio, so H4 is judged on C, never on A (Tether's reported
  failure mode, carried over). The report shows whether A's inject track routed to the call's uplink, but C's score is
  the verdict.
- **H5 — persistence and revocation.** For each disturbance the person causes — screen lock, helper process kill,
  Wi-Fi off, reboot — the script re-probes and records whether the helper still responds. Time-to-recover and the
  user's way to revoke (unplug USB / turn debugging off on the phone) are noted by hand.
- **H6 — attack surface.** See the threat notes below; recorded once per device/build.

## Call audio on the iPhone (after WS-G; coordinator, 2026-12-04)
WS-G wires the lab helper's audio (`LabMediaPort` over the bridge the lab screen connected) to the L2CAP MEDIA channel
of the authenticated session, and the iPhone plays and captures it through CallKit (`MediaCallAudio`). Only after
H2–H4 have passed on A, and only with the owner present (D19 item 6), because it changes pairings:
1. **The lab app has its own stored pairing** (its own application id, so its own Keystore record). The iPhone pairs
   with it by the QR shown on the lab app, scanned by the owner. The iPhone keeps one pairing (one Keychain record),
   so the owner first removes its pairing with the `.dev` build in the iPhone app; after the step the owner pairs the
   iPhone with the `.dev` build again the same way.
2. **One gateway at a time**: force-stop the `.dev` app on A before the step, so only the lab app serves the link
   (both builds use the same GATT service).
3. **Connect the helper before the call** (lab screen, Connect): the gateway offers the MEDIA channel when a call reaches
   ACTIVE; a helper connected later is used only at the next call state change (WS-G open question 4).
4. A↔C call with C's consent, the synthetic phrase only. Verdicts as in H3/H4, with B in the path: C's detector for
   B's uplink, B's own capture for the downlink. **Never a recording; counts and detector scores only.**
5. Measure, do not assume: with B's screen locked during the call, whether iOS keeps the L2CAP channel and the GATT
   link (ADR-0008 decision 7 amendment). Only the owner locks B's screen; scripts never lock a screen.
This is G2-MEDIA evidence only with the spec §19 three-device procedure; a lab run on the owner's phones is a
feasibility record (LAB-001), never a product claim.

## What is kept (evidence); never audio
Kept, sanitized, under `evidence/lab-001/<stamp>/`: the `probe`/`selftest` JSON (SDK, model, uid, audio mode,
interceptable flag, device list, **detector scores and RMS only**), the H5 event table, device model / Android version
/ security patch / build fingerprint, and the isolation-check result. **Never kept:** any PCM, any recording, any
real number or conversation. H3/H4 use the in-memory detector score; samples are discarded (LAB-001 "Forbidden":
no audio is written to any file, log or network other than the authenticated link. Since WS-G the lab build runs
the authenticated link, so in the media step below the call's audio leaves A only as MEDIA records of the session with
the paired iPhone; in H2–H6 it stays in memory on the phone).

## H6 — threat notes for the helper socket design (WS-M)
The helper is a process running as the **shell uid** that opens a control/audio socket. The design limits who can
reach it:

- **Loopback only.** The helper binds `127.0.0.1` and never a routable address (`HelperMain.serveForever`). Nothing
  off the phone can connect; there is no network endpoint, unlike 2tell's optional `ShareProxy` (not taken).
- **Peer-uid gate.** Before anything is sent, the helper looks up the connecting socket's owner in `/proc/net/tcp*`
  (`PeerUid`) and drops the connection unless it is owned by the **lab app's uid** passed on the command line. Any
  other local app (even another of the owner's apps) is refused before the challenge.
- **Mutual challenge-response.** In addition, both ends must prove they hold the one-shot launch token (`HelperAuth`,
  HMAC-SHA256, label-bound per direction). The token is minted per launch by the tester's computer and **never
  crosses the socket**. A process that squats the port but lacks the token is sent nothing and gets no audio.
- **No self-ADB, no debugging toggles.** The app only connects to a helper the tester's computer started over USB; it
  cannot start the helper, cannot pair with adbd, cannot enable Wireless debugging or `adb tcpip`. When the USB
  session / debugging ends, the helper ends with it (it stays in adbd's process group), so the capability is not
  persistent and is revoked by unplugging or turning debugging off.
- **Residual risk to record.** While USB debugging is on, any process the owner runs as the shell uid on A has the
  shell's own privileges; the lab build must only be on A, only during a test session, and the owner turns debugging
  off afterwards. The helper's logs carry events/states/counts and detector scores only — no audio, no secrets.

## Distribution questions (unchanged, desk research)
Store eligibility of an app that needs Developer options / a shell-uid helper is still **unknown, to research**
(LAB-001). Nothing here decides distribution.
