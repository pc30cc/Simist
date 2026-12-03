# Privacy data map (spec §23 fields)

Current build (diagnostics shells, commit 75dbbac): **no data is stored, transmitted or
logged by the apps beyond what the OS shows on screen.** The Android manifest declares no
permissions; the iOS app reads Bluetooth authorization state without prompting.

| data_class | purpose | origin | storage | key_owner | transit_path | retention | backup_eligibility | access_roles | consent | deletion_method | diagnostics_risk |
|------------|---------|--------|---------|-----------|--------------|-----------|--------------------|--------------|---------|-----------------|------------------|
| Platform facts (OS version, SDK level, feature flags, BT adapter presence/state, role/permission grant booleans) | capability diagnostics | OS APIs on each phone | memory only (UI state) | n/a | none | until screen closes | n/a | device user | implicit (opening the app) | close app | low — no identifiers read |
| Capability assessments | show honest capability state | computed | memory only | n/a | none | session | n/a | device user | — | close app | low |

## Planned data classes (not implemented; design constraints only)
| data_class | constraint |
|------------|-----------|
| Pairing keys / peer identity | Keystore/Keychain, non-exportable where possible, excluded from backup, deleted on unpair |
| SMS bodies, phone numbers, call metadata | local only on the two paired phones; never cloud; bounded retention; no logging |
| Call audio | never recorded or stored (spec §03 exclusion) |
| Command journal | local, opaque IDs, retention horizon per spec §13 |
| Diagnostics bundle | opt-in, previewable, redacted; never auto-sent |
| Entitlements/accounts | Phase F only |
