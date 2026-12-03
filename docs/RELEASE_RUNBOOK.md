# Release runbook

**Not applicable yet.** There are no signed builds, signing identities, store accounts,
CI pipeline or distribution channel. Release builds exit with code 4 (needs owner) in
`scripts/build-android.sh` because no signing configuration exists, and iOS archiving
requires a Mac and an Apple developer team (D01/D03).

To be written in WP-G01: signing key custody, reproducible build checks, artifact manifest,
source-to-build traceability, debug/mock leakage checks, staged rollout.
