# Evidence

Sanitized execution evidence only, in the spec §30 JSON format (`EV-*.json`).
**Currently empty: no device evidence exists.** Host test runs are recorded in
`docs/TEST_RESULTS.md`.

Rules: real commit/build ids and timestamps only; synthetic or consenting test data only;
no phone numbers, IMSI/ICCID/IMEI, message bodies, OTPs, contacts or call audio;
simulator/mock/loopback runs are labelled with their real `environment_kind` and never
count toward G1/G2.
