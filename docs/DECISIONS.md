# Decision register

| Id | Title | Status | Date | Reversibility |
|----|-------|--------|------|---------------|
| ADR-0001 | Monorepo, native stack, host-testable cores | ACCEPTED | 2026-12-03 | high |
| ADR-0002 | Toolchain pins and SDK baselines | ACCEPTED (dev) | 2026-12-03 | high |
| ADR-0003 | Placeholder `com.example.*` identifiers until D01 | ACCEPTED | 2026-12-03 | high until store registration |
| ADR-0004 | LF1 fail-closed link framing | ACCEPTED (impl), G1 pending | 2026-12-03 | medium |
| ADR-0005 | Secure session: candidates A (snow + UniFFI) and B (TLS 1.3), 7-item acceptance checklist open | **PROPOSED (candidate only)** | 2026-12-03 | medium |
| ADR-0006 | Cellular audio research finding (rev 2: P1–P4 separated, injection not inferred from capture) | ACCEPTED (record); scope D04 OPEN | 2026-12-03 | n/a |

## Owner decisions (spec §36)

| Id | Decision | Status | Blocking now? |
|----|----------|--------|---------------|
| D01 | Brand/domain/package ids | OPEN | no (placeholders) |
| D02 | Test devices (Android, iPhone, third handset) and access path | OPEN | **yes for G1/G2** |
| D03 | Minimum OS after evidence | OPEN | no |
| D04 | Media architecture / helper / accessory / SMS-control pivot | OPEN | yes for full-calling scope (after E-MEDIA-0) |
| D05–D10 | Offline period, merchant identity, prices, auth, hosting, support policy | OPEN | no (Phase F) |
| D11 | Repository visibility / license | OPEN — keep private, no license file | no |
| D12 | Accept Android SDK License in this cloud container (new) | OPEN | **yes for Android app build** |
| D13 | Git remote for this repository (new) | OPEN | yes for durability (container is ephemeral) |
