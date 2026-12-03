# Store matrix (spec §25, §33)

Nothing has been submitted; no listing, declaration or approval exists. Billing is Phase F.

| Store | Permissions status | Billing | Identity | Policy status | Source |
|-------|-------------------|---------|----------|---------------|--------|
| Google Play | SMS/Call-log permissions need the Permissions Declaration Form; candidate exception categories "Connected device companion apps" / "Cross-device synchronization or transfer of SMS or calls"; acceptance UNKNOWN. targetSdk ≥ 36 required since 2026-08-31. | not started | placeholder ids (D01) | DOCUMENTED, not applied | S12, X03 |
| Cafe Bazaar | UNKNOWN (not researched) | Poolakey — Phase F | — | UNVERIFIED | S13–S16 deferred |
| Myket | UNKNOWN | Phase F | — | UNVERIFIED | deferred |
| Direct APK | hard-restricted SMS permissions require installer allowlisting / user steps — UNKNOWN UX | Phase F | — | UNVERIFIED | S19 |
| Apple App Store | Bluetooth usage string present; Xcode 26 / iOS 26 SDK required for uploads | StoreKit pathway — Phase F | — | App Review Guidelines (S11) not yet re-read | X04 |

Build flavors in code: `development` only. `bazaar`, `myket`, `play`, `direct` are DEFERRED
(build script exits 3 for them).
