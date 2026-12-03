# Unverified assumptions

| Id | Assumption | Why it matters | How to resolve | Status |
|----|------------|----------------|----------------|--------|
| A01 | Target Android phones support BLE peripheral advertising + GATT server | baseline topology (spec §10) | diagnostics app `bluetooth.multiple_advertisement` + E-BLE-1 | UNKNOWN |
| A02 | iOS app can report a CallKit incoming call from a BLE-delivered event while suspended/locked | incoming-call UX without internet | WP-C04 device test | UNKNOWN |
| A03 | ANSWER_PHONE_CALLS-based answer/end still works on API 33–37 despite deprecation | call control without dialer role | WP-C02 spike on devices | UNKNOWN |
| A04 | Play's "Cross-device synchronization" category would cover an Android→iPhone companion | store distribution | Play declaration review (only at submission) | UNKNOWN |
| A05 | Cafe Bazaar / Myket accept SMS/phone permissions for this use case | Iranian distribution | store policy research | UNKNOWN |
| A06 | Noise XKpsk3 handshake (≈160 B) + LF1 fits comfortably within GATT throughput for pairing in < 15 s median | pairing target (spec §31) | E-BLE-1 measurement | PROPOSED target |
| A07 | 64 KiB logical payload / 256 KiB reassembly budgets are adequate | protocol limits | measure with real message mix | PROPOSED |
| A08 | An Android phone cannot be set up as an AccessorySetupKit accessory | force-quit recovery | AccessorySetupKit docs + test | UNKNOWN |
| A09 | Owner can provide one Android phone with active SIM, one iPhone, and a third consenting handset | all physical gates | owner answer D02 | UNKNOWN |
