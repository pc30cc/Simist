# LAB-001 — Device procedure for H2–H6 (WS-M)

Companion to `docs/lab/LAB-001-debugging-assisted-call-audio.md` (the question, isolation and the hypotheses) and
ADR-0006 R9. Authorized by D04. This file is the step-by-step for the coordinator to run **with the owner** on the
phones; this workstream (WS-M) builds the helper and the lab app side and runs nothing on a device (D15).

A PASS here does **not** establish a supported production path (LAB-001, spec §19).

## Devices (spec §19, 3 devices)
- **A** — the owner's Android gateway test phone, USB-connected to the Mac. Developer options and USB debugging are
  enabled **by the owner, on the phone, by hand** — never scripted (LAB-001 "Owner actions required").
- **B** — the iPhone companion: not used by H2–H6; used by the media step (section "Call audio on the iPhone" below,
  and `docs/lab/G2-MEDIA-procedure.md`).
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
   debugging / `adb tcpip` / self-ADB (LAB-001 "Forbidden"). It prints the token to its terminal only (for the lab
   screen's Connect) and never the phone's serial; the token is also on the helper's command line on A while it runs
   (PRIVACY_DATA_MAP RT4).
3. The person drives the run with `scripts/mac/lab-001-run.sh` (H2–H5; `media` for the media step); summarise with
   `scripts/mac/lab-001-report.py LOG_DIR STAMP`. The scripts run on the Mac's `/bin/bash` 3.2.

## Steps (mapped to the hypotheses)
> **Note 2026-12-05 (CALL-AUDIO-1):** on AOSP main `isPstnCallAudioInterceptable()` has no call-state condition (it
> is true when both telephony devices are listed, S42); the call-state gate is in the track and record builders. The
> idle expectation "false/absent" below therefore does not follow from AOSP: record the idle value as measured; it
> shows whether the hidden API answers for the shell uid on this build, not whether audio flows.

- **H2 — interceptable.** Probe with the call idle and record the value as measured (information only, per the note
  above: AOSP gives no reason to expect false while idle), then during a live A↔C call (expect true). `lab-001-run.sh`
  records both `probe` snapshots; the report judges H2 on the call value only.
- **H3 — downlink capture.** With the call up, C plays the **synthetic phrase** (`SynthPhrase`). The helper captures
  the downlink, computes an in-memory detector score (`ToneDetector`) and **discards the samples**. A score at or above
  `ToneDetector.PRESENT_THRESHOLD` means the far-end phrase was captured, not silence.
- **H4 — uplink injection.** The helper injects the synthetic phrase into the uplink. The far end **C runs its own
  detector**; `VOICE_UPLINK` on A can be blind to injected audio, so H4 is judged on C, never on A (Tether's reported
  failure mode, carried over). The run records C's answer (phrase found yes/no, and C's score if any) in
  `h4-far-end.txt`, and the report judges H4 on it alone. It shows whether A's inject track routed to the call's
  uplink as a note only.
- **H5 — persistence and revocation.** For each disturbance the person causes — screen lock, Wi-Fi off, helper
  process kill, reboot — the script checks whether the **serving** helper started by `lab-helper-start.sh` is still
  running (`pgrep` over USB adb; it records only running / not running) and keeps its `SC.lab` lines since the
  disturbance (`h5-<case>.txt`, `h5-<case>-sc-lab.log`). Before audio r2 U8 it started a new `app_process` probe,
  which answered whatever had happened to the serving helper. Time-to-recover and the user's way to revoke (unplug
  USB / turn debugging off on the phone) are noted by hand.
- **H6 — attack surface.** See the threat notes below; recorded once per device/build.

## Call audio on the iPhone: the media step (M-run; rewritten by audio r2 U8, 2026-12-06)
WS-G wires the lab helper's audio (`LabMediaPort` over the bridge the lab screen connected) to the L2CAP MEDIA channel
of the authenticated session, and the iPhone plays and captures it through CallKit (`MediaCallAudio`). The step is
`scripts/mac/lab-001-run.sh media`; its preconditions, cases M0–M10, word lists, logs and pass rules are those of
`docs/lab/G2-MEDIA-procedure.md`, which also holds the G2-MEDIA run (`g2media`). In short:
1. **Only after H2–H4 have passed on A**, with the owner present (D19 item 6), because it changes pairings. The run
   asks and stops (exit 4) otherwise.
2. **The lab app has its own stored pairing** (its own application id, so its own Keystore record). The owner removes
   the iPhone's pairing with the `.dev` build, pairs it with the lab app by the lab app's QR, and pairs it with `.dev`
   again after the step. **One gateway at a time:** the run force-stops the `.dev` app on A.
3. **Connect the helper** (`lab-helper-start.sh`, then Connect in the lab screen). Since audio r2 U2 (host-tested
   only) Connect runs off the main thread, the lab build may open its loopback socket (INTERNET in the lab manifest
   only), a START that opened no capture fails instead of pretending, and a bridge connected after the call is ACTIVE
   also gets a MEDIA offer.
4. **Real calls with line C's consenting tester, people speaking random words** printed by the run (never the
   synthetic phrase, never a recording). Each case records how many of 5 words were heard each way, the people's
   verdict, and counters from the phones' media lines; the report checks each verdict against its record.
5. **Measure, do not assume:** with B's screen locked during the call (M6), whether iOS keeps the L2CAP channel and
   the GATT link (ADR-0008 decision 7 amendment). Only the owner locks B's screen; scripts never lock a screen.

An M-run is a LAB-001 feasibility record, never a product claim. It is G2-MEDIA evidence only as the `g2media` run,
with every criterion of `G2-MEDIA-procedure.md` met; even then only for the lab configuration, while product G2-MEDIA
stays BLOCKED (`docs/GATES.md`).

## What is kept (evidence); never audio
Kept, sanitized, under `evidence/lab-001/<stamp>/`: the `probe`/`selftest` JSON (SDK, model, uid, audio mode,
interceptable flag, device list, **detector scores and RMS only**; the device an injection track was routed to as
its type only, never its product name, which for a Bluetooth headset is the owner's: the helper writes
`routedType`, and the run rewrites an older helper's `routed` "type:name" through `lab-001-report.py
--helper-json`, audio r2 U8 review), line C's H4 answer, the H5 table and `SC.lab`
lines, device model / Android version / security patch / build fingerprint (scrubbed of number-like tokens; never the
serial since audio r2 U8), the isolation-check result, and for the media step the three scrubbed logs of
`G2-MEDIA-procedure.md`. **Never kept:** any PCM, any recording, any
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
  cannot start the helper, cannot pair with adbd, cannot enable Wireless debugging or `adb tcpip`.
- **Lifetime: UNKNOWN until H5.** `lab-helper-start.sh` starts the helper with `setsid`, in its own session, so it is
  **not** in adbd's process group (this note said so before audio r2 U8, which was wrong). Whether it ends when the USB
  session or debugging ends is measured by H5. Until then the owner stops it by hand (`pkill`) or reboots A after
  each session, and turns debugging off.
- **Residual risk to record.** While USB debugging is on, any process the owner runs as the shell uid on A has the
  shell's own privileges; the lab build must only be on A, only during a test session, and the owner turns debugging
  off afterwards. The helper's logs carry events/states/counts and detector scores only — no audio, no secrets.

## Distribution questions (unchanged, desk research)
Store eligibility of an app that needs Developer options / a shell-uid helper is still **unknown, to research**
(LAB-001). Nothing here decides distribution.
