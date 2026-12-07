# SIM-001: real SMS and call control on the gateway phone (G2-CONTROL preparation)

Status: **PROPOSED procedure, not run; replaced by `docs/lab/SIM-CONTROL-1.md`**, which ran on 2026-12-06 with one
SIM in the gateway (TEST_RESULTS #203–#206). Nothing here has run; when it was written the gateway phone had no SIM. The procedure runs only
with the owner at the phones (D19 item 6: a real call or SMS is device work done with the owner). G2-CONTROL is "real
permitted SMS and call-control operations on the target pair" (spec §07). This document says what will be run, in
which order, what counts as a pass and what is never recorded. It does not cover G2-MEDIA (two-way cellular audio:
ADR-0006, LAB-001) or G2-LIFECYCLE (background, lock screen, reboot), which are reported separately.

## 1. Preconditions (owner)
- **SIM:** a SIM the owner chooses, in the SM-A185N gateway phone, with SMS and voice service and credit. No banking,
  OTP or personal accounts tied to it during the tests, if the owner can arrange that.
- **Second line (LINE-B):** a phone with a different SIM, held by the owner or by a consenting participant, to send
  and receive the test SMS and calls. Its number is typed by the owner on the phones and **never written into the
  repository, the logs we keep, or a report**. Reports call the lines LINE-A (gateway) and LINE-B.
- **Message bodies:** synthetic text only, e.g. `SC-TEST 1 hello`, `SC-TEST 2 سلام آزمایش` (Persian, for multipart and
  Unicode), a 3-segment synthetic body. Never a real conversation, OTP or bank message.
- **Never dialled:** emergency numbers and short or premium codes. The emergency check is tested only as a refusal
  on the host and, on the phone, with `isEmergencyNumber` without placing a call.
- **Roles:** the gateway asks for the default dialer role (`ROLE_DIALER`) when a call-control case needs it. The
  owner grants it on the phone's own dialog and can take it back after the run (Settings → Default apps). SMS works
  without the default SMS role (C01 route; mark-read and delete stay unavailable, WS-T Q2).
- **Builds:** apps from a commit that has WS-C (catalogue commands wired to the SIM adapters) merged and its host tests
  green; the build row in TEST_RESULTS names the commit. Phones paired by the owner's QR scan (G1 pairing), not by a
  fixture key.
- **Screens are not locked** by any script (owner's instruction). A lock-screen or background case is a separate,
  announced step the owner performs or allows.

## 2. Cases

### 2.1 SMS (C01), reported on its own
| Id | Case | Pass when |
|---|---|---|
| S1 | iPhone sends `SC-TEST 1 hello` through the gateway to LINE-B | LINE-B receives it once; iPhone shows the send result, then delivery if the network reports it; operation journal shows one SENT; no resend |
| S2 | Persian 3-segment body to LINE-B | LINE-B receives one complete message in order; one result for the operation (segments combined) |
| S3 | LINE-B sends `SC-TEST 3` to LINE-A | iPhone gets the new message event once, with the right SIM; the gateway's own Messages app still shows it (phone stays usable, spec §14) |
| S4 | Send while the link drops (owner turns Bluetooth off on the iPhone right after Send) | at most one SMS reaches LINE-B; after reconnect the iPhone shows the real result or OUTCOME_UNKNOWN, never a silent resend (spec §13) |
| S5 | Send with no service (airplane mode on the gateway, owner's action) | a clear error on the iPhone; nothing queued for later sending without the user |
| S6 | SMS sync paging after S1–S3 | the iPhone's list matches the gateway's provider for the test messages; ids reconcile |

### 2.2 Call control (C02), reported on its own
| Id | Case | Pass when |
|---|---|---|
| C1 | iPhone dials LINE-B through the gateway | LINE-B rings; the iPhone shows DIALING → ACTIVE when answered; end from the iPhone ends it on both phones |
| C2 | LINE-B calls LINE-A | the iPhone shows the incoming call once; answer from the iPhone → ACTIVE on the gateway; end from LINE-B → ENDED on the iPhone |
| C3 | LINE-B calls, rejected from the iPhone | LINE-B hears rejection or voicemail; call log entry on the gateway |
| C4 | Missed call (LINE-B hangs up before answer) | one missed-call event on the iPhone; this also shows that Telecom still delivers to `MissedCallReceiver` now that it requires `MODIFY_PHONE_STATE` of its sender (TR #133) |
| C5 | DTMF from the iPhone during C1 (e.g. to LINE-B's voicemail menu, if it has one) | the gateway sends the tones; nothing else recorded |
| C6 | Hold / end while the link renews | **with the debug lifetime of 60 s** (`-sc_session_max_age_ms 60000`), a call kept 3 minutes: no renewal while the call is active (D19 item 4); end works throughout; a renewal follows after the call ends |
| C7 | Link drops during an active call | the call continues on the gateway (the phone stays usable); after reconnect the iPhone shows the call's real state and can end it |
| C8 | Two SIMs (only if the phone has two active SIMs) | the requested SIM is used or the command is refused; never a silent switch |

What C1–C8 do **not** show: that audio crosses the link. Audio between LINE-B and the gateway phone is the phone's
own call audio. Two-way cellular audio on the iPhone is G2-MEDIA and needs the three-device procedure (spec §19).

### 2.3 Background, lock screen and reboot, reported separately
Only with the owner's go-ahead for each step: S3 and C2 repeated with the gateway app in the background; then with
the gateway's screen locked by the owner; then after a gateway reboot (the link must come back from stored trust).
Each result is recorded per state. A state not run is listed as not run.

## 3. Evidence and privacy
- Kept: the LK1 and telephony log lines of both apps. The gateway's telephony log (`SC-TEL`, `TelephonyLog.kt`)
  accepts by type only opaque ids, numbers, flags and enum names, so it has no field a phone number or message text
  could go into. The iPhone's command and event lines must meet the same rule; this is checked when WS-C and the
  debug command entry land (§4). A leak check counts LINE-B's number and the synthetic bodies in the kept logs. It
  must be 0 before anything leaves the Mac. LINE-B's number is given to the check on the Mac only, never stored.
- Not kept: screenshots of messages or call screens, call audio, the provider's rows, the call log's numbers.
- Each run gets a new TEST_RESULTS row and an `evidence/EV-C0x-*.json` record. No earlier record is changed.

## 4. Tools to prepare before the SIM arrives (coordinator)
1. WS-C merged: catalogue commands for SMS send, sync, call dial/answer/reject/end/DTMF on the gateway, holding the
   link "in use" (`beginUse`/`endUse`) for pending commands and active calls, with host tests.
2. A debug command entry on the iPhone (launch arguments in DEBUG builds only, like the link tests) to send S1–S2
   and C1 without the final UI (D17 waits for G1).
3. `scripts/mac/sim-control-run.sh` (cases above, waits for the owner at each manual step, never sends a key event
   or locks a screen) and `sim-control-report.py` (per-case expectations from the logs, leak check).
4. A log-redaction test on the host: telephony log lines built from synthetic numbers and bodies contain neither.

## 5. Open before the run
- Store policy for SMS and call-log permissions (WS-T Q1) does not block a development run, but must be settled
  before any store build.
- The default SMS role (WS-T Q2): not requested in SIM-001.
