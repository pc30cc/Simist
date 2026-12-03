# ADR-0001 — Independent monorepo, native Kotlin/Swift, host-testable cores

Status: ACCEPTED (2026-12-03) · Reversibility: high

## Context
Spec §05/§06 mandate native Kotlin/Swift, separated layers, shared protocol contracts and
test vectors rather than a shared native runtime. The first host has no Android SDK, no
Xcode and no devices.

## Decision
- One repository `sim-companion` with `apps/android`, `apps/ios`, `packages/protocol`,
  `packages/test-vectors`, `scripts`, `docs`, `evidence`.
- Android Gradle build split into pure-JVM `:protocol` and `:core` (no Android types) and
  `:app`. iOS split into SwiftPM `SimCompanionKit` (`SimCompanionProtocol`,
  `SimCompanionCore`, Linux-testable) and the Xcode app (`App/`, `project.yml`).
- Cross-language agreement is enforced by a third, independent Python reference
  implementation that generates vectors, plus parity tests against `constants.json`.

## Alternatives rejected
- Kotlin Multiplatform / Rust shared core for everything: not justified by measured
  maintenance benefit (spec §08). A narrowly scoped Rust crypto core is evaluated separately
  in ADR-0005.
- Generating an `.xcodeproj` by hand: brittle; XcodeGen spec is reviewable text.
