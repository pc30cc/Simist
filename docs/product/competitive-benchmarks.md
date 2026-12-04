# Competitive benchmarks

No hands-on comparison has been performed. Public facts only, each with date and method.

| Competitor | Version | Date | Method | Observation |
|------------|---------|------|--------|-------------|
| iTell | n/a (public website) | 2026-12-03 | read official setup page (S04) | Setup requires Developer options + Wireless debugging + Wi-Fi; a "call-audio helper" is started after pairing; vendor says it re-enables after restart when on Wi-Fi. Not independently verified. |
| Tether (open source, MIT) | 1.3.3 (commit d1f97d3) | 2026-12-04 | read its public repository documentation (X13); not built or run | The same product shape: Android SIM phone as the default dialer, iPhone over BLE, no server. Call audio comes from a shell-uid helper over self-paired Wireless debugging (the interception API). The author tested one Samsung A54 on Android 17. Distribution is GitHub only, with a sideloaded unsigned IPA. Free, and it targets Persian-speaking users. See docs/product/tether-review.md. Not independently verified. |

"Better than iTell" is a measurable goal (spec §02), not a claim. Do not publish comparisons
without authorized hands-on tests recorded here.
