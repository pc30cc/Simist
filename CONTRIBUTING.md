# Contributing

Private project; contributions only from people the owner authorizes.

1. Read `CLAUDE.md`, `docs/STATE.md`, `docs/BACKLOG.md` and the relevant spec sections.
2. Run `scripts/doctor.sh` and `scripts/test-protocol.sh` before and after a change.
3. Protocol changes: `constants.json` → `FRAMING.md`/proto → generator → Kotlin + Swift; all
   parity/vector tests must pass. Never hand-edit generated vectors or code.
4. Record real commands/results in `docs/TEST_RESULTS.md`; use the status vocabulary in
   `CLAUDE.md`; never claim an unrun build or device test.
5. Focused commits, no history rewrites or force-pushes. No secrets or personal data.
