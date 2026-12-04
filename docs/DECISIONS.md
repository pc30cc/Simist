# Decision register

| Id | Title | Status | Date | Reversibility |
|----|-------|--------|------|---------------|
| ADR-0001 | Monorepo, native stack, host-testable cores | ACCEPTED | 2026-12-03 | high |
| ADR-0002 | Toolchain pins and SDK baselines | ACCEPTED (dev) | 2026-12-03 | high |
| ADR-0003 | Placeholder `com.example.*` identifiers until D01 | ACCEPTED | 2026-12-03 | high until store registration |
| ADR-0004 | LF1 fail-closed link framing | ACCEPTED (impl), G1 pending | 2026-12-03 | medium |
| ADR-0005 | Secure session: candidate A, `snow` (Noise XKpsk3 / KK) + UniFFI; candidate B (TLS 1.3) not chosen | **ACCEPTED (design), owner 2026-12-04**; checklist items 1, 2, 5, 6 open (owner's conditions, D15); G1 not passed | 2026-12-03 / 2026-12-04 | medium |
| ADR-0006 | Cellular audio research finding (rev 2: P1–P4 separated, injection not inferred from capture) | ACCEPTED (record); scope D04 OPEN | 2026-12-03 | n/a |
| ADR-0007 | Pairing bootstrap PB1: gateway-shown QR (`SCPB:` + base32 of attempt id, gateway static key, PSK), single-use 120 s window with a five-failure limit, attempt id bound into the PAIRING prologue, six-digit confirmation code | **ACCEPTED (design), owner 2026-12-04** (D15); G1 not passed | 2026-12-04 | high until the first release |

## Owner decisions (spec §36)

| Id | Decision | Status | Blocking now? |
|----|----------|--------|---------------|
| D01 | Brand/domain/package ids | OPEN | no (placeholders) |
| D02 | Test devices (Android, iPhone, third handset) and access path | **PARTLY ANSWERED 2026-12-04**: the owner's Mac is reachable over Desktop Commander, and an Android phone and an iPhone are connected to it. Still open: a test SIM in the gateway phone (the slot reads ABSENT), the third handset / consenting remote line, (an iPhone this Mac's Xcode can deploy to was connected on 2026-12-04: iPhone17,2, TR #79) | **yes for G1/G2** |
| D03 | Minimum OS after evidence | OPEN | no |
| D04 | Media architecture / helper / accessory / SMS-control pivot | **DEVELOPMENT DIRECTION SET 2026-12-04**. The owner: "تو کامل با توجه به اون ریپوی تتر تمام کارهارو انجام بدی" (do all the work following that open-source project's approach). We read this as authorization to develop and test the debugging-assisted shell-uid helper route (ADR-0006 R9, LAB-001) on the owner's test devices, isolated from production flavors as spec §19/§22 require. LAB-001 H1 has run and **passed** on the gateway phone (EV-LAB-001-H1-android-1). Still OPEN: whether a helper-based product is distributed, and through which channels (store eligibility unknown), after H2–H4 and E-MEDIA-0 | production decision: yes, after evidence |
| D05–D10 | Offline period, merchant identity, prices, auth, hosting, support policy | OPEN | no (Phase F) |
| D11 | Repository visibility / license | Visibility: **private** (owner, 2026-12-04; `gh api` reports `"private":true`). Licence: OPEN, no licence file | no |
| D12 | Accept Android SDK License in this cloud container | **ACCEPTED by the owner 2026-12-04**: "Android SDK License Agreement را برای نصب پکیج‌ها در این کانتینر می‌پذیرید" (owner's message). Applied as license hash `24333f8a63b6825ea9c5514f83c2829b004d1fee` in `/root/android-sdk/licenses`. Container packages: platforms;android-37.0, platforms;android-37.2, build-tools;36.0.0, platform-tools. The owner's Mac already had the same hash accepted, and `platforms;android-37.2` was added there (additive) | no |
| D13 | Git remote for this repository | **DONE 2026-12-04**: `origin` = github.com/pc30cc/Simist (private), `main` pushed | no |
| D14 | iOS signing team and the iPhone/Mac pair for device runs | **ANSWERED for install, 2026-12-04**. The owner: install "like my other apps" on this iPhone with this Xcode, and then added their Apple ID to Xcode. The team is the one whose existing development profiles already include this iPhone; it is passed only on the Mac command line and never committed. Xcode-managed signing now works (TEST_RESULTS #55). Installation goes through the lockdown installation service with `scripts/mac/sc-ios-install.c` on the owner's existing libimobiledevice (#58), because `devicectl` needs the developer disk image (#56). **Still open (R19):** on iPhone19,7 the app cannot be launched or debugged from this Mac; it is opened by hand. **2026-12-04 (TR #79):** the owner connected a second iPhone (iPhone17,2); there `devicectl` installs and launches the same signed build. We do not use or search for stored keys | partly: launch/debug need an Apple silicon Mac or a hand tap |
| D15 | Design of the secure session and the pairing (ADR-0005, ADR-0007) | **ACCEPTED as the design for further development, owner 2026-12-04**: `snow`, and pairing by a one-time QR, valid two minutes, at most five attempts, the code confirmed on both phones. The owner's terms: this approves the design choice only; G1 is approved only when every remaining technical condition and test is really complete. Lock the exact `snow` version; finish the audit review, the dependency security items and zeroization. The main secret in the QR must be strong and random; the six-digit code is only for the user's comparison. On the iPhone, that no usable pairing remains after a delete and reinstall must not depend on the Keychain's default behaviour: the app must do it and it must be tested; backup, restore on the same phone and transfer to a new phone are reported separately. The iPhone reinstall test is done in coordination with the owner; while the owner works with the phones by hand, no other test that changes the apps or keys runs | no |

## Policy: open-source code and ideas (2026-12-04)
- Ideas, architecture and published measurements from open-source projects may inform our design.
  Our code is written independently, in our own architecture and protocol (LF1/EV1/NV1, ADR-0005 crypto).
- If code is ever reused, its licence notice is kept, as the licence requires (MIT: copyright and permission
  notice in copies). It goes into a third-party notices file and the app's licences screen. Removing such notices
  is not an option.
- Internal research notes keep their sources (spec §38 source register). The repository is private. Product, UI,
  store listing and marketing never name or compare with another product without hands-on tests and an owner
  decision.
