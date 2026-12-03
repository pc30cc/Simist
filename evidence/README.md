# Evidence

Sanitized execution evidence only. Device evidence uses the spec §30 JSON format (`EV-*.json`).
**No device evidence exists.**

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
