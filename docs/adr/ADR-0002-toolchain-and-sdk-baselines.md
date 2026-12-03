# ADR-0002 — Toolchain pins and SDK baselines

Status: ACCEPTED for development (2026-12-03) · Reversibility: high (re-pin)

## Decision
Pins in `docs/toolchain-lock.md`: Gradle 9.9.3, AGP 9.5.3, Kotlin 2.4.21, protobuf 4.36.2,
Swift 6.4.3 (Linux package tests), SwiftPM tools 6.0.
Android: minSdk 33 (spec provisional), targetSdk 36, compileSdk 37. iOS deployment 17.0.

## Rationale
- AGP 9.5 is the newest stable line; it requires Gradle ≥ 9.6 and supports API ≤ 37.
- targetSdk 36 satisfies Play's 2026-08-31 requirement. Targeting 37 now would activate the
  Android 17 OTP-SMS 3-hour withholding for our app unless it qualifies for the
  "connected device companion apps" exemption (S19) — deferred until that is understood
  (RISKS R12). Play will eventually require 37; revisit before the first store release.
- minSdk 33 / iOS 17 remain provisional; change only by ADR after device evidence (D03).

## Consequences
- Android `:app` build is unverified until the SDK license is accepted (B-1).
- App Store uploads need Xcode 26+/iOS 26 SDK regardless of the iOS 17 deployment target.
