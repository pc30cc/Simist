# ADR-0006 — Cellular call audio access: research finding and scope consequence

Status: ACCEPTED as a research record (2026-12-03). The scope decision itself is OPEN (D04).

## Finding (documentation, not yet device-tested)
- Capturing VOICE_CALL / VOICE_DOWNLINK / VOICE_UPLINK requires CAPTURE_AUDIO_OUTPUT,
  "reserved for use by system components and … not available to third-party applications"
  (S01); only privileged pre-installed apps can capture a voice call (S02).
- No public API was found for injecting audio into the cellular uplink; InCallService and
  the default-dialer role expose call control and audio *routing*, not audio streams (S03);
  apps cannot take the HFP hands-free role via public APIs (S09).
- The competitor publicly describes a Wireless-debugging-based "call-audio helper" (S04).
  That is a vendor claim; distribution eligibility, privileges and safety of such a route
  are unknown to us and must not be reverse-engineered.

## Consequence
- `cellular_audio_downlink` and `cellular_audio_uplink` are reported UNAVAILABLE by the
  Android capability evaluator for ordinary builds, with source ids S01/S02/S03.
- G2-MEDIA is expected to be BLOCKED/UNSUPPORTED for an ordinary store app. The full-calling
  commercial branch must not advance (spec §07, §19).

## Options for the owner (spec §07 "If G2 is blocked", P13)
1. **SMS + call-control companion** (answer/reject/end/dial/DTMF, call audio stays on the
   Android phone) — explicit scope change with revised claims/pricing/tests.
2. **Authorized debugging-assisted lab experiment** on owned test devices, isolated from
   production flavors, to measure what a Wireless-debugging/ADB-shell-privileged helper can
   do and what it costs (setup, reboot/Wi-Fi dependency, revocation, attack surface, store
   eligibility). Research only; no production decision implied.
3. **Hardware accessory** route (e.g. a Bluetooth hands-free bridge device) — cost/compat study.
4. **OEM/carrier partnership** — only if a real supported route exists.
5. Stop the full-calling branch.

Recommendation: proceed now with WP-B (secure local link) and WP-C01/C02 (SMS/control), which
are valuable under options 1–4, and decide D04 after E-MEDIA-0 on a real device.
