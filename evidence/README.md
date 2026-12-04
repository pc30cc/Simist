# Evidence

Sanitized execution evidence only. Device evidence uses the spec §30 JSON format (`EV-*.json`).
Device records so far:
- `EV-DIAG-001-android-1.json` (DEVICE_VERIFIED, diagnostics build only);
- `EV-DIAG-001-ios-1.json` (BLOCKED: no install possible then);
- `EV-DIAG-001-ios-2.json` (FAIL: stale Bluetooth state on the Diagnostics screen; fixed);
- `EV-DIAG-001-ios-3.json` (PASS with the fixed build: all 23 rows as expected, diagnostics build only);
- `EV-LAB-001-H1-android-1.json` (DEVICE_VERIFIED: shell-uid permission grants only);
- `EV-B03-LT1-1.json`, `EV-B03-LT1-2.json` (LT1 BLE link test PASS, transport only; the second also records the
  gateway freeze defect and its fix). Each has a folder with the hashed, sanitized log excerpts;
- `EV-B03-LT1-3.json` (LT1 soak: 40/40 cycles on fresh connections with the gateway off screen, including
  screen off and behind the lock screen; transport and process lifecycle only);
- `EV-B03-LT1-4.json` (LT1 soak: 40/40 cycles with iPhone17,2, the app installed and launched from the Mac;
  transport only).

None of these is G1/G2 evidence.

`host/<date>-<commit>/` holds machine-readable **host** (Linux container) results produced by
`scripts/host-evidence.sh` and `scripts/mutation-smoke.sh`:
- Kotlin JUnit XML;
- Swift xunit XML;
- the differential report;
- the mutation result;
- `summary.json`.

These are L2 evidence only. They never count toward G1/G2. Commands and interpretation are in
`docs/TEST_RESULTS.md`.

Rules: real commit/build ids and timestamps only; synthetic or consenting test data only;
no phone numbers, IMSI/ICCID/IMEI, message bodies, OTPs, contacts or call audio;
simulator/mock/loopback runs are labelled with their real `environment_kind` and never
count toward G1/G2.
