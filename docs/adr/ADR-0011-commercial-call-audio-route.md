# ADR-0011 — Call audio for a commercial product: route assessment and staged plan

- **Status:** PROPOSED (2026-12-06), **with Revision 1 (2026-12-08, owner decision D39): R9 is adopted as the
  product call-audio route for the gateway app — see "Revision 1" at the end of this file. The body below is the
  original D23 research; where it says R9 stays lab-only or forbids shipping it in a flavour, Revision 1 governs.**
  Written for D23 by a research workflow; nothing in the original body was decided until the owner
  answers the questions under "Owner decisions". ADR-0006 rev 2 stays the research record this ADR builds on.
- **Question.** The owner states the product is commercial (D23, 2026-12-06): it must be distributable and supportable
  at scale, not just work on the owner's phones. Which route can bring a cellular call's audio to the iPhone and the
  iPhone user's voice into the call (P1 capture the downlink, P3 inject into the uplink; ADR-0006) in a product that
  is store-eligible, works on many phone models, has a bearable setup, and keeps its claims honest?
- **Decides (once accepted):** what ships first; which call-audio route is pursued in parallel; which device evidence
  decides that route; what stays lab-only or forbidden.
- **Does not change:** ADR-0006's conclusion and the capability evaluator's flags; G2-MEDIA (BLOCKED) and its
  acceptance procedure (spec §19); spec §03 exclusions and §08 backend limits; LAB-001's isolation and forbidden list;
  ADR-0009 (background modes, no keepalive); ADR-0010 and its amendment 1; the rules in CLAUDE.md. **No acceptance
  criterion is loosened.**
- **Method and limits.** Five research angles (Android platform APIs, the user-started shell helper, a hardware
  accessory, network routes, store eligibility). Each report was checked by a separate verification pass that
  re-fetched its primary sources on 2026-12-06; only verified findings are used here, with the verifiers'
  corrections applied. Three quotes were fetched again while writing (developer verification page, Android 17 QPR2
  release notes, Play answer 9888170). Hosts that could not be reached from the research sessions: source.android.com,
  www.bluetooth.com, 3gpp.org, etsi.org, eur-lex.europa.eu, fcc.gov, ofcom.org.uk, gsma.com, apple.com,
  support.apple.com, apps.apple.com, play.google.com, mfi.apple.com, docs.samsungknox.com, samsung.com, nvd.nist.gov,
  blog.google, and the SIP vendor's site. Claims that rest on them are marked UNVERIFIED or UNKNOWN. **No device test
  was run for this ADR.** Nothing here is DEVICE_VERIFIED, and no lab result is presented as a product result.
- **Labels.** **[DOC]** official documentation or policy page. **[AOSP]** AOSP source on the named release branch
  (not proof of OEM builds). **[SPEC]** a standard. **[VENDOR]** chip or stack vendor documentation. **[3P]** third
  party, never evidence. **[INF]** our inference. **[R]** this repository. Source ids S43–S71 and X16–X24 are new in
  `docs/SOURCES.md`; every one was fetched (or found unreachable) on 2026-12-06.

## Answer in short
- On Android 16, Android 17 (including QPR2, the newest public code, head commit 2026-11-02) and Android 18 Beta 1
  there is still **no store-reachable API** for P1 or P3. Every platform route needs `CAPTURE_AUDIO_OUTPUT` or
  `CALL_AUDIO_INTERCEPTION`, both `signature|privileged|role`, and the only roles that grant them are system-only
  [AOSP S43, S44, S46].
- Two routes could bring the far party's voice to the iPhone and the iPhone user's voice into the call without that
  privilege (neither is proven on a device):
  - **R11, a Bluetooth hands-free accessory**: a small device that the Android phone treats like a car kit or headset,
    which talks to the iPhone over Bluetooth LE. It relies on HFP gateway behaviour implemented in AOSP and used by car
    kits and headsets, not on an Android API contract (HFP is a CDD "SHOULD"). On the iPhone it meets the same open
    question as ADR-0010: whether CallKit starts in the background without the `voip` mode.
  - **R12, network redirection to a VoIP service**: the carrier forwards or conferences the call to an internet
    number that rings the iPhone through CallKit; P1 and P3 are bypassed, not solved. This contradicts spec §03 (no
    cloud relay of audio, no SIP termination or virtual numbers, and no conference calling for a bridge) and §08 (the
    backend is not a calling server and never receives call audio or caller/callee numbers from local history). R11
    does not.
- **R9 (shell-uid helper over Wireless debugging)** is the fastest lab demo, but it fails D23's bar: not reliable
  across phones, a heavy and repeated setup, and a high, unresolved store risk. It stays lab-only (LAB-001).
- **Recommendation:** ship first an honest SMS and call-control companion whose call voice stays on the Android phone,
  and evaluate R11 in parallel on a bench with a phone matrix. That evidence decides whether to build hardware.
  G2-MEDIA stays open; no full-calling claim until it passes.

## What changed since ADR-0006 revision 2 (2026-12-03, additions of 2026-12-04)
1. **D23 (2026-12-06):** the product is commercial. R9 is no longer assumed to be a product path; the routes are
   assessed again with costs (DECISIONS D23).
2. **The platform finding holds on the current OS, with firmer evidence:**
   - The three interception methods are in `core/api/system-current.txt` only and absent from the public
     `core/api/current.txt` on android17-qpr2-release [AOSP S44].
   - R5's entry gate is an AOSP permission check, not only a documentation sentence: `AudioService.setModeInt` refuses
     `MODE_IN_CALL`, `MODE_CALL_REDIRECT` and `MODE_COMMUNICATION_REDIRECT` without `MODIFY_PHONE_STATE`, and
     `createAudioModeSession` is `@EnforcePermission(MODIFY_PHONE_STATE)` [AOSP S45]. Whether an app track routed to
     `TYPE_TELEPHONY` would reach the uplink is still UNKNOWN, but the mode it needs is closed.
   - New in Android 17: `LocalVoicemailService` is `@SystemApi`, "A pre-loaded application can provide an
     implementation", needs `CALL_AUDIO_INTERCEPTION`, and runs only for a call that rang unanswered or was rejected
     [AOSP S47]. R4's new `enterBackgroundAudioProcessing(useCase)` needs `CAPTURE_AUDIO_OUTPUT` and
     `MODIFY_AUDIO_ROUTING` and stays "default dialer app" only [AOSP S47].
   - Android 18 Beta 1 adds no telecom, media or companion call-audio API; its one audio-related change tightens the
     holders of the system audio-intelligence roles [DOC S48].
3. **New distribution barriers for anything installed outside Google Play:**
   - Enhanced Confirmation Mode ("restricted settings") guards `ROLE_DIALER`, `ROLE_SMS`, the SMS permissions,
     accessibility, notification access and device admin for apps installed from a local or downloaded file, unless
     pre-installed or allowlisted [AOSP S49]. A sideloaded gateway cannot take the dialer or SMS role until the user
     clears "Allow restricted settings" in App info [DOC S49].
   - Android developer verification, milestone table: "September 30, 2026 Protections begin for all users who install
     apps from participating stores in Brazil, Indonesia, Singapore, and Thailand on certified devices running Android 8
     (API level 26) or higher."; "2027 and beyond Verification capability will be expanded globally for all apps on
     certified Android devices in 2027." [DOC S50]. The page also lists "limited distribution accounts" for up to 50
     devices, for "students, teachers, and hobbyists" [DOC S50]. [INF] A commercial APK outside Play will need a
     verified developer identity; limited distribution is not a commercial channel.
   - Advanced Protection Mode (Android 16+) blocks sideloading and calls from unknown numbers [DOC S51]; on
     android17-qpr2-release it also has a flagged feature that disables debugging ("debugging features such as adb are
     disabled"), shipping status UNKNOWN [AOSP S51].
4. **R9's lifetime is now documented from AOSP** (adb Wi-Fi 2.0 in Android 17, the Android 16 vs 17-QPR2 behaviour on
   Wi-Fi loss, the 7-day key expiry, the process-group kill when adbd stops) [AOSP S59; DOC S59]. Details under R9.
5. **Play policy text applies to R9 more directly than ADR-0006 recorded** (Elevated Privilege Abuse; Spyware
   "Regardless of user consent or disclosure"; "circumvent security protections") [DOC S52].
6. **Network routes were researched** for the first time (R12) [DOC/AOSP S60–S64], including the Android 17 QPR2
   restriction on call-forwarding codes for all apps [DOC S60].
7. **The hardware accessory route was researched** for the first time (R11) [AOSP S66, S67; DOC S68, S69; VENDOR S70,
   S71].
8. **Store findings that affect every route:** the iPhone app has no privacy manifest while it uses `UserDefaults`,
   which blocks App Store Connect acceptance [DOC S65; R]; a READ_CONTACTS declaration becomes mandatory for apps
   targeting API 37 [DOC S54]; each foreground-service type needs a Play declaration with a video [DOC S55].
9. **Repository:** H1 PASS on our gateway phone (already in ADR-0006). Since 2026-12-06 the gateway phone has a SIM,
   and SIM-CONTROL-1 ran once: partial control evidence for one phone, one SIM and one carrier, no call audio
   (`docs/lab/SIM-CONTROL-1.md`, TEST_RESULTS #203–#206) [R]. LAB-001 H2–H4 stay open: the technical path is unproven
   in both directions, H3 and H4 need a live consenting call with the owner (the SIM is now in place), and the media
   step needs a QR re-pairing of the lab build; `docs/lab/CALL-AUDIO-1-capture-and-injection.md` keeps the four
   blockers apart [R].

## Routes for a commercial product
ADR-0006 routes R1–R10 keep their numbers. New here: **R11** hardware hands-free accessory (ADR-0006 option 3),
**R12** network redirection to VoIP, **R13** OEM, preload or partner build (ADR-0006 option 4), and **S0**, the
SMS and call-control companion with no call audio (ADR-0006 option 1, built on R7).

| Route | P1 | P3 | Google Play | Apple App Store | Reliability at scale | User setup | Unit / running cost | Time to market [INF] | Evidence still needed |
|---|---|---|---|---|---|---|---|---|---|
| R1–R8 + `LocalVoicemailService` (platform APIs in a store app; R7 gives call control only, see S0) | no | no | **ineligible** for call audio: permissions not grantable to a store app; no declaration exception; accessibility capture of remote call audio is banned [AOSP S43, S46; DOC S52] | not the gate (capture and injection happen on Android) | n/a | n/a | 0 | not available with current APIs | each new Android release (18 stable and later) |
| R9 shell-uid helper (Wireless debugging) | lab hypothesis | lab hypothesis | **UNKNOWN, high risk**: Elevated Privilege Abuse, "circumvent security protections", Spyware consent text [DOC S52]; no precedent found | probably eligible on public APIs; review needs both phones, a SIM and the debugging setup; UNKNOWN [DOC S64] | **not reliable at scale**: OEM audio HAL per device; helper dies when adbd stops; Wi-Fi, reboot, 7-day expiry, managed devices, Advanced Protection [AOSP S58, S59, S51] | high: Developer options, Wireless debugging, pairing code, often USB debugging and the timeout toggle; repeated after reboots and key expiry [AOSP S59; INF] | no hardware; high engineering and support cost, UNKNOWN | lab demo fastest; store launch UNKNOWN and can be blocked; any Mainline update can break it | LAB-001 H2–H6; a matrix of 6–8 OEM/SoC models; persistence matrix |
| R11 HFP accessory bridge | yes, through HFP SCO (standard gateway path) | yes, through HFP SCO | audio path needs no restricted permission; `BLUETOOTH_CONNECT`, companion pairing, `connectedDevice` FGS declaration with an in-app setup video [AOSP S66; DOC S55, S68] | BLE-only accessory needs no MFi per QA1657 (2012; current terms to confirm); AccessorySetupKit; hardware for the reviewer; background audio start needs CallKit, and whether that works without the `voip` mode is UNKNOWN (ADR-0010; declaring `voip` is not allowed under spec §15 and ADR-0009) [DOC S65, S69] | strong baseline (car kits, headsets) but HFP is a CDD SHOULD; one active HFP device; watch-type devices skipped; coexistence untested [AOSP S66, S67] | buy, power and place a device within Bluetooth range of both phones; pair it to both (Location Services on during Android pairing); no developer options [DOC S68, S69] | BOM about $7–15, retail $30–60 [INF; prices UNVERIFIED]; SIG product qualification $6k–12k per qualification depending on membership level, membership dues UNKNOWN (X16, UNVERIFIED); radio certification UNKNOWN; warranty, stock, support UNKNOWN | bench proof 2–4 weeks; product hardware 4–9 months | EVAL-ACC-0 (below) |
| R12 network redirection + VoIP | not needed on the gateway (the call leaves the carrier network) | not needed on the gateway | an app without the call-screening or dialer role sets forwarding up only through a prefilled `ACTION_DIAL` and, on QPR2+, a system confirmation [DOC S60; AOSP S61]; Play acceptance of the role or CALL_PHONE uses UNKNOWN | standard VoIP app: PushKit must report to CallKit; 1.1.6, 3.2.2(v), 5.1.1(i), 5.2.2 [DOC S63, S64] | OEM-independent; **carrier-dependent** (forwarding allowed, original number passed, roaming blocks, VoLTE reject behaviour UNKNOWN); deflect and transfer almost never enabled [AOSP S62] | account, a number per user, 2–3 forwarding codes each confirmed on the phone, voicemail moved | US list-price example: a number, emergency calling and 300 inbound minutes ≈ $4.45 per user-month, about $5.65 in the research report's example with the leg to the app (X19, UNVERIFIED); backend, outgoing minutes, forwarded-leg charges UNKNOWN | months; **blocked by spec §03, §07, §08** until the owner changes scope | T-FWD, T-REJ, T-CONF, T-iOS, T-CLI per carrier; counsel per market |
| R13 OEM, preload or partner build | yes if the device HAL exposes TELEPHONY_TX/RX | same | not through Play (privileged or OEM-signed app) | n/a | per OEM, model and region agreement [AOSP S45, S46] | none on covered devices | UNKNOWN (partner terms unreachable, X20) | UNKNOWN, long | an OEM inquiry by the owner; `isPstnCallAudioInterceptable()` on a partner build |
| S0 SMS + call-control companion (R7), voice stays on Android | none | none | SMS and Call Log through a declaration exception (acceptance UNKNOWN) or the default-handler roles [DOC S53]; READ_CONTACTS declaration at API 37 [DOC S54] | privacy manifest missing today (blocks upload); CallKit without `voip` UNKNOWN [DOC S65; R] | partial device evidence on one phone, SIM and carrier [R] | pairing by QR, roles and permissions; no developer options | $25 once (Play), $99 a year (Apple), store commission on sales [DOC S56, S64] | shortest | G2-CONTROL, G2-LIFECYCLE, store pre-review |

**Baseline, not a route of ours:** the user can move the line to the iPhone itself (eSIM or a SIM in the iPhone). A
third-party app cannot install a line: `CTCellularPlanProvisioning` needs a carrier-only entitlement [DOC S63].
Apple's eSIM transfer facts were not reachable: UNKNOWN.

## Notes per route

### R1–R8 and LocalVoicemailService: system-only, unchanged
- `CAPTURE_AUDIO_OUTPUT` and `CALL_AUDIO_INTERCEPTION` are `signature|privileged|role`, both "Not for use by
  third-party applications", identical on android16-qpr2, android17, android17-qpr2 and `main` [AOSP S43].
- `getCallDownlinkExtractionAudioRecord`, `getCallUplinkInjectionAudioTrack` and `isPstnCallAudioInterceptable` are
  `@SystemApi @RequiresPermission(CALL_AUDIO_INTERCEPTION)`, "reserved to system apps with privileged permission"
  [AOSP S44]. `isPstnCallAudioInterceptable()` is true only if the device exposes both `DEVICE_OUT_TELEPHONY_TX` and
  `DEVICE_IN_TELEPHONY_RX`: a per-device audio-HAL property [AOSP S45].
- The only role that grants `CALL_AUDIO_INTERCEPTION` is `SYSTEM_CALL_STREAMING`; the only roles that grant
  `CAPTURE_AUDIO_OUTPUT` are `SYSTEM_AUDIO_INTELLIGENCE` and `SYSTEM_AMBIENT_AUDIO_INTELLIGENCE`; all are
  `systemOnly="true"`, their default holders ship empty, and a `systemOnly` role needs `FLAG_SYSTEM` [AOSP S46].
- The companion wearable roles grant call **control** (the `MANAGE_ONGOING_CALLS` app-op), never call audio
  [AOSP S46; DOC S03]. The call-streaming stack is for VoIP: `TelecomManager.addCall` rejects SIM-subscription
  accounts [AOSP S47].
- Google Play: "The Accessibility API is prohibited from being used to bypass Android security and privacy controls,
  record remote call audio, or power autonomous decision-making agents." [DOC S52].

### R9: shell-uid helper (lab only)
- **Privilege source.** The AOSP Shell manifest requests `CAPTURE_AUDIO_OUTPUT`, `CALL_AUDIO_INTERCEPTION`,
  `MODIFY_PHONE_STATE`, `MODIFY_AUDIO_ROUTING` and `CAPTURE_VOICE_COMMUNICATION_OUTPUT` on 16, 16-QPR2, 17, 17-QPR2 and
  `main`, with comments tying them to test suites ("Permissions required for GTS test - GtsDialerAudioTestCases",
  "Permission required for CTS test - CallAudioInterceptionTest") [AOSP S58]. The CTS test accepts true or false from
  `isPstnCallAudioInterceptable()` [AOSP S58]. [INF] Telephony devices that pass CTS very likely grant these to the
  shell; whether the API works is per device; these are test grants that Google can change.
- **Lifetime.** When adbd stops, init kills its whole process group, so a helper forked under adbd dies [AOSP S59;
  INF]. Android 16 turns Wireless debugging off on Wi-Fi off, disconnect, a BSSID change or an untrusted network, and
  trusts networks per BSSID; adbd keeps running while USB debugging is also on [AOSP S59]. Android 17 QPR2 stops only
  the TLS service on Wi-Fi loss, restarts it on a trusted network (BSSID or SSID) and restores the state at boot
  [AOSP S59]. Pairing keys expire after 7 days by default; the user can turn that off ("Disable adb authorization
  timeout") [AOSP S59]. [INF] The helper never survives a reboot without a new adb connection on trusted Wi-Fi.
- **Controls that turn it off:** a device owner's `DISALLOW_DEBUGGING_FEATURES` [DOC S51]; Advanced Protection's
  flagged debugging feature [AOSP S51]; OEM controls such as Samsung Auto Blocker, which reportedly blocks USB commands
  (its effect on Wireless debugging UNKNOWN; X20, UNVERIFIED); press reports of a
  proposal to restrict on-device loopback adb (X23, [3P], no matching public code as of 2026-08-20 [AOSP S59]).
- **Android 17 for any helper design:** background audio needs a visible activity or a foreground service, for all
  apps whatever their target; cross-profile loopback is blocked by default [DOC S57]. How this treats a uid-2000
  helper is UNKNOWN.
- **Store.** Play Malware policy: "your app must not contain code that gains elevated privileges or breaks the Android
  security sandbox. This includes code that … circumvents the Android permissions model"; Spyware: "Regardless of user
  consent or disclosure, data collection and sharing must be related to policy-compliant functionality", with the
  example "Recording audio or recording calls made to the phone"; Device and Network Abuse bans apps that "circumvent
  security protections", that "attempt to bypass system power management", and code downloaded from outside Play
  [DOC S52]. Off Play: ECM, developer verification and Advanced Protection (above).
- **Security.** adbd listens on every trusted Wi-Fi network; it received two security fixes in 2026 (commits
  842d331f9e5f and f487f473c82d) [AOSP S59]; the bulletin rating is UNVERIFIED (X22). [INF] Our app's adb key equals
  shell access on the user's phone.
- **Verdict [INF].** Does not meet D23 ("distributable and supportable at scale"). As a product it would also need
  debugging left on all the time on customers' phones, which LAB-001 forbids outside test sessions. It stays a lab
  route under D04 and LAB-001.

### R11: Bluetooth hands-free accessory bridge
**Architecture [INF].** The Android gateway connects over classic HFP (SCO/eSCO) to the accessory, which acts as the
hands-free unit, like a car kit. The accessory connects to the iPhone over BLE (L2CAP CoC or GATT) and carries the
voice in both directions, encoded (for example Opus) on our own authenticated channel. The existing Android-to-iPhone
link stays for SMS, contacts and control. The gateway's own microphone and speaker are not used while the call audio
is on Bluetooth, so R9's acoustic isolation problem does not arise (still to be verified per spec §19).

- **Android side [AOSP S66].** Telecom routes call audio to the preferred communication device, otherwise to the
  "most recently active BT route", and skips watches ("Route to earpiece, wired, or speaker route if there are not
  bluetooth routes or if there are only wearables available"). The Bluetooth stack accepts SCO only from the active
  device during a call or in-band ringing; a dial request from the hands-free device makes it active and starts
  `ACTION_CALL_PRIVILEGED`. The gateway handles hands-free AT commands (answer, hang up, dial, DTMF, CHLD, CLCC, …).
  [INF] Call control works with the stock dialer; our Android app does not need `ROLE_DIALER` for control done
  through the accessory. Design rule [INF]: the accessory must present itself as a hands-free device, never as a
  watch.
- **Limits [AOSP S67; DOC S68].** HFP is a SHOULD in the CDD ("SHOULD implement relevant Bluetooth profiles such as
  A2DP, AVRCP, OBEX, HFP"), not a guarantee; no app can take the hands-free role, only external hardware can; only one
  HFP device is active for audio, so a car or earbuds on the gateway phone take the call audio; LE Audio depends on
  the hardware and can fall back to HFP. The codec is negotiated per device and readable through
  `BluetoothHeadset.getCodecType()`.
- **SMS option [AOSP S66].** The Android MAP server can also send SMS for a MAP client, behind a system
  message-access consent. [INF] An accessory acting as MAP client could reduce our dependence on the Play SMS
  exception, but it would then hold SMS content; OEM enablement of MAP is UNKNOWN.
- **Apple side [DOC S69].** "Bluetooth low energy accessories do not interface with the External Accessory framework and
  are not required to be MFi compliant." (QA1657, 2012); MFi is needed for classic Bluetooth or External Accessory data.
  The current accessories page names MFi for "accessories leveraging the iPod Accessory Protocol over Bluetooth Classic
  or accessories using HomeKit over Bluetooth Low Energy" and states no exemption for plain BLE; with mfi.apple.com
  unreachable, the 2012 note must be confirmed against Apple's current terms before any hardware commitment [DOC S69;
  INF]. Accessory Design Guidelines R32 Update 1 (2026-10-30): connection interval at least 15 ms and a multiple of 15
  ms, supervision timeout 6–18 s, Resolvable Private Address support, pairing only after an Insufficient Authentication
  error. AccessorySetupKit (iOS 18+) sets up the accessory, and from iOS 26 only AccessorySetupKit apps are relaunched
  after a force quit (S05). Answering in the background needs a system-activated audio session: an app cannot start a
  non-mixable session from the background [DOC S65], so CallKit is needed (ADR-0010 amendment 1; open) [INF].
  `CXError.Code.missingVoIPBackgroundMode` exists [DOC S65]: if device tests show CallKit needs the `voip` mode, R11
  meets the same wall as ADR-0010, because declaring `voip` without a VoIP service breaks spec §15 and ADR-0009 decision
  1 and meets App Review 2.5.4 [DOC S64]. Whether review would accept `voip` for call audio carried over a local
  Bluetooth link is UNKNOWN; only an owner change to the spec could open that question.
- **Chips and stacks [VENDOR S70, S71].** ESP-IDF's Bluedroid supports LE L2CAP CoC (`BT_BLE_L2CAP_COC_ENABLED`,
  release/v5.5 and later), which fits ADR-0008; its hands-free example uses a PCM path (CVSD only) or an HCI path
  (mSBC in software); hands-free unit and gateway roles cannot run at the same time; Apache-2.0. BTstack is
  qualified for HFP 1.9, LC3, MAP and more, and needs a quoted licence for commercial use. LC3 is reportedly licensed
  only within SIG profiles (X17, UNVERIFIED), so Opus on our own channel is preferred [INF].
- **Play [DOC S55, S68].** The `connectedDevice` declaration video "must show the in-app setup and subsequent device
  interaction, not system settings". Companion device pairing "requires Location Services to be enabled"; bonding
  within 10 minutes of association can skip the pairing confirmation.
- **Security [INF].** The accessory sees all call audio and caller ID and can dial (and, with MAP, read and send SMS).
  It needs signed updates, secure boot, a Noise session to the iPhone keyed at the factory or by a QR (a new ADR next
  to ADR-0005/0007), no audio storage, and new rows in the threat model and privacy map. A headless device pairing by
  "Just Works" has no man-in-the-middle protection unless an out-of-band step or a button is added.
- **Legal [INF; X16, X18 UNVERIFIED].** Bluetooth SIG qualification before using the Bluetooth name (product
  qualification fee $6k–12k by membership level, dues UNKNOWN); radio approval per
  market; EU radio cybersecurity rules (Delegated Regulation 2022/30, EN 18031) reportedly apply since 1 August 2025;
  RoHS and WEEE; avoid a battery or plan its transport tests. Emergency calls: the accessory can dial, so an explicit
  policy is needed and test runs never dial emergency numbers.

### R12: network redirection to a VoIP service
- **The gateway cannot convert the call itself.** Handover re-dials and then drops the cellular call; `addCall`
  refuses SIM accounts; SIM authentication (`getIccAuthentication`) needs carrier privileges [AOSP S47, S62; DOC S60].
  Only the network can move the call: forwarding, reject then forward-on-busy, a conference bridge, or
  deflect/transfer.
- **Forwarding setup on Android 17 QPR2 [DOC S60].** "The sendUssdRequest() API is no longer accessible for
  call-forwarding codes using only the CALL_PHONE permission"; "users manually dialing call-forwarding codes in the
  system dialer will now see a new OS-level confirmation dialog"; apps should "use the ACTION_DIAL intent to pre-fill
  the dialer". The Android Developers Blog (2026-12-03): "While QPR2 introduces no target-SDK behavior changes, it does
  ship a few runtime updates that apply to all apps (self-broadcast delivery, call-forwarding USSD requests, …)".
  `TelephonyManager` keeps forwarding codes through `sendUssdRequest` for apps with carrier privileges, system apps,
  the call-screening or device-policy role holder, or a fully managed device [DOC S60]. In AOSP the restriction
  covers activation and registration only, behind a feature flag, and the default dialer also gets the dialog
  [AOSP S60, S61]. Since android14-release, `ACTION_CALL` with a forwarding code from a non-dialer app opens the
  system dialer instead (OEM builds: device test needed) [AOSP S61]. `setCallForwarding` is `@SystemApi` and needs
  `MODIFY_PHONE_STATE` [AOSP S61].
- **Per-call redirection [AOSP S62].** A circuit-switched reject goes out as "release held or UDUB" (user determined
  user busy); an IMS reject sends
  `CODE_USER_DECLINE`, whose SIP response the OEM IMS stack chooses, so forward-on-busy after a reject is UNKNOWN on
  VoLTE. Deflect is enabled in 0 and IMS transfer in 1 of the 401 carrier configs bundled with AOSP (production carrier
  configs are not all in AOSP). Forwarding on no reply waits for a network timer, reportedly 5–30 s (X21, UNVERIFIED).
- **iPhone side [DOC S63, S64].** PushKit: "if you fail to report a call to CallKit, the system will terminate your
  app"; App Review 1.1.6 (no anonymous or prank calls), 3.2.2(v) (no arbitrary restriction "by location or carrier"),
  5.1.1(i) (privacy policy), 5.2.2 (third-party service terms). The default dialer role is testable only with an EU
  developer account and a device in the EU.
- **Spec conflict [R].** Spec §03 excludes "Cloud relay of SMS, contacts, call metadata, or audio" and "WAN remote
  calling, SIP termination, virtual-number service, or carrier bypass", and a conference bridge also meets the
  exclusion of "Conference calling and multi-active-call audio mixing"; §08 says the backend "is not a calling server"
  and "must never receive" call audio or "caller/callee phone numbers from local history". R12 needs an owner scope
  change and a spec amendment before any work, like D04.
- **Other costs [INF].** We may become a VoIP or number provider (emergency, lawful-intercept, caller-ID and consumer
  duties per market: UNKNOWN); asking users to forward their calls to a third-party number matches the pattern the
  QPR2 dialog was added against, so expect review questions and user distrust; the VoIP app must not carry emergency
  calls.

### R13: OEM, preload or partner build
A privileged or OEM-signed app could hold `CALL_AUDIO_INTERCEPTION` and use R3, on devices whose HAL exposes
TELEPHONY_TX/RX [AOSP S45, S46]. Enterprise programs of one OEM were seen only in search summaries (X20): they need a
partner agreement and device management or a preload, per OEM, model and region. Cost and eligibility are UNKNOWN; a
consumer-scale product through this route is unlikely [INF]. Contacting an OEM is an owner action.

### S0: SMS and call-control companion, voice on the Android phone
- R7 gives call control and audio routing only; it never yields the call audio [AOSP S46; DOC S03].
- Google Play [DOC S53]: SMS and Call Log permissions need the default-handler role or a declaration exception; the
  exception rows "Connected device companion apps" and "Cross-device synchronization or transfer of SMS or calls" are
  unchanged; the invalid uses include "Remote control of user phone or other devices" and "Call recorder"; the
  declaration needs a video and "may require up to several weeks to process". Acceptance for this app is UNKNOWN.
- Other Play items: READ_CONTACTS declaration for apps targeting API 37, mandatory 2027-01-27 [DOC S54]; a
  declaration with a video for each foreground-service type: `connectedDevice` for the link, and probably also
  `remoteMessaging` ("Relay text communication to another device") for the SMS relay [DOC S55; INF]; Android 17 delays
  WebOTP-format messages for all apps and standard OTP messages for apps targeting API 37 unless exempt (exemption
  criteria UNKNOWN) [DOC S57]; the trader-status declaration in Play Console from November 2026 [DOC S53]; account
  deletion in the app and on the web if accounts are offered (D24) [DOC S56].
- Apple: a privacy manifest is required ("apps that don't describe their use of required reason API in their privacy
  manifest file aren't accepted"), and the app has none [DOC S65; R]; `CXError.Code.missingVoIPBackgroundMode` exists,
  so a CallKit ring without the `voip` mode is UNKNOWN until device tests (ADR-0010) [DOC S65].
- Off Play: ECM, developer verification and Advanced Protection apply (above) [AOSP S49; DOC S50, S51], and Play
  Protect's enhanced fraud protection reportedly blocks sideloaded installs of apps that ask for SMS and similar
  permissions in many markets (X24, [3P], UNVERIFIED; scope UNKNOWN). **Google Play is the Android channel with the
  fewest setup barriers for S0** [INF]; whether it serves the target markets and their payments is the owner's call.

## Cross-cutting: security, privacy and law
- Relaying the subscriber's own call to their own device without recording is closer to a headset than to
  interception, but consent and interception law differ by country: counsel per target market before launch [INF; not
  legal advice].
- No route may store call audio; the backend never receives call audio or numbers (spec §08) except under a scope
  change for R12.
- Emergency calls must never be degraded or carried by a VoIP leg; test runs never dial emergency numbers [INF].
- Every new device or service in the audio path (an accessory, a VoIP provider) gets threat-model and privacy-map rows
  before code merges.

## Recommendation (PROPOSED)
**Stage 1: ship first, honestly. S0, the SMS and call-control companion.**
- Scope: SMS, calls answered, rejected, ended and dialled from the iPhone, DTMF, the ring on the iPhone; **the call's
  voice stays on the Android phone**, and every text says so (ADR-0010 "The honest limit").
- This is a scope decision (D04, spec §03: "revised claims, pricing, tests, and store description"), not a silent
  rebrand. The gates for that scope still apply unchanged: G2-CONTROL, G2-LIFECYCLE, G3 and G4 before Phase F.
- Before any store submission: the iPhone privacy manifest; Play declarations (SMS/Call Log, READ_CONTACTS at API 37,
  foreground-service types) with their videos; Google Play as the primary Android channel (owner decision 4); the Play
  trader-status declaration; account deletion if D24 accounts ship.

**Stage 2, in parallel: evaluate R11, the hands-free accessory (EVAL-ACC-0).** It is the only route found where both
capture (P1) and injection (P3) use standard Bluetooth HFP behaviour, implemented in AOSP and relied on by car kits and
headsets, without an app privilege; it keeps both apps on public APIs, keeps call audio off any server (spec §08
holds), and needs no developer options. It is not an Android API contract (HFP is a CDD "SHOULD"), and it shares the
iPhone's open CallKit question with ADR-0010 (background start without the `voip` mode). Both are measured, not
assumed.
- Step A, bench proof (about 2–4 weeks [INF]): ESP32 development board, Bluedroid hands-free example with the HCI
  path and mSBC, LE L2CAP CoC to the iPhone, a lab build of both apps. No product hardware is bought or ordered.
- Step B, phone matrix: at least 10 Android phones from at least 4 OEMs on Android 13–17.
- The iPhone media pipeline (CallKit activation, audio session, Opus over the MEDIA channel) is shared with any route
  that brings audio to the iPhone, so that work continues (D23 item 3).

**In parallel, lab only: LAB-001 H2–H6** on the owner's devices under D04, as research. A PASS there is never a
product result and never G2-MEDIA evidence (spec §07: "unapproved privileges").

**Not pursued now:** R12 (needs a spec scope change; documented here so the owner can choose it knowingly), R13
(only if the owner contacts an OEM and a real supported route with terms appears), R1–R8 (closed).

**The device evidence that decides R11 (EVAL-ACC-0; proposals, owner to confirm):**
1. Per matrix phone: the HFP link comes up; incoming and outgoing calls route to the accessory automatically and back
   to the phone; the negotiated codec is logged; in-band ringing works.
2. Call control from the accessory with the stock dialer, with the phone locked (never emergency numbers).
3. SCO/eSCO plus BLE to the iPhone during a 30-minute call without dropouts.
4. Mouth-to-ear latency in both directions, measured.
5. Speech quality scored (PESQ, POLQA or ViSQOL); echo with and without noise reduction.
6. Recovery: gateway reboot, Bluetooth toggled, accessory power loss, Android 16/17 bond-loss and re-pair dialogs, a
   car or earbuds taking over.
7. iPhone: BLE while locked or in the background; AccessorySetupKit relaunch after a force quit; audio-session start
   through CallKit in the background **without** the `voip` mode (ADR-0010 device tests; if `voip` is required, R11
   stops at this item unless the owner changes spec §15).
8. Accessory power and heat; store dry runs (App Store review with hardware, Play video); Apple's current MFi terms
   for a BLE-only accessory confirmed (owner contact, since QA1657 dates from 2012).

**Proposed go rule [INF].** Build product hardware only if, on the matrix, the passing phones cover the OEMs that
matter in the target markets (owner's judgement), all eight items pass on them, and the owner accepts the cost. The
supported-phone list is then exactly the passing set (spec §30: "explicitly enumerate the configurations actually
supported"). Even then, G2-MEDIA is passed only by the full spec §19 three-device procedure on the product
configuration. If EVAL-ACC-0 fails, the options are R13 (if any), R12
(scope change), or stopping the full-calling branch with S0 as the product.

## Owner decisions needed
1. **Scope of the first release (D04):** ship S0 first, with revised claims, pricing, tests and store descriptions
   (spec §03)? Yes or no.
2. **Money for EVAL-ACC-0:** development boards (small [INF]) and access to at least 10 Android test phones (buy,
   borrow or rent a device lab: cost UNKNOWN), plus engineering time.
3. **Hardware business:** will the company make and sell a physical accessory (stock, warranty, returns, customs,
   certification per market)? Which markets first? Later costs: Bluetooth SIG product qualification ($6k–12k per
   qualification by membership level, membership dues UNKNOWN; X16, UNVERIFIED), radio certification per market
   (UNKNOWN), a BTstack licence by quote (or Bluedroid at no cost).
4. **Distribution:** Google Play as the primary Android channel? Developer verification started on 2026-09-30 in four
   countries and expands "globally for all apps on certified Android devices in 2027" [DOC S50], so Cafe Bazaar, Myket
   or a direct APK will most likely need a verified developer identity too [INF]; a sideloaded gateway also meets the
   restricted-settings step (ECM) [AOSP S49] and possibly Play Protect's blocking of sideloaded SMS apps (X24,
   UNVERIFIED). Whether Google Play serves the target markets and their payments is the owner's knowledge, not
   checked here. The Apple Developer Program account and Play trader status are also the owner's.
5. **OEM contact:** whether to approach an OEM partner program (R13). Third-party contact is an owner action.
6. **Network route (R12):** keep it excluded (spec §03, §08), or open a spec amendment with its regulatory work.
   Recommendation: keep it excluded now.
7. **LAB-001:** confirm it stays lab-only (no store build, no direct-APK channel for the helper) and continues H2–H6
   when a consenting live call is possible.
8. **Counsel:** call-audio relay and consent law, radio and cybersecurity rules for an accessory, and an
   emergency-call policy, per target market.

## What stays forbidden
From LAB-001 (forbidden in the lab and everywhere else):
- Exploits.
- Root.
- Disabling OS protections.
- Turning on Developer options or debugging programmatically.
- Exposing an adb endpoint beyond the local test network.
- Leaving debugging on outside test sessions.
- Recording real conversations or third parties.
- Storing call audio.
- Shipping any of this in another flavor.

Not taken from 2tell-old (comparison §3):
- Its handshake and key handling (custom crypto, a plaintext-key fallback, no failed-pairing limit, a token that
  survives an iOS reinstall).
- Turning debugging on by itself: Wireless debugging whenever Wi-Fi appears, USB debugging with one tap,
  `WRITE_SECURE_SETTINGS` and a battery exemption granted to itself over ADB, the `adb tcpip` mode.
- The USSD fallback that drives the system dialog with `uiautomator dump` and `input tap`.
- `ShareProxy.kt`, an unauthenticated proxy on the tethering interfaces.
- The APK self-updater (`REQUEST_INSTALL_PACKAGES`).
- SMS read and delete through a `WRITE_SMS` appop granted over ADB.

Also, from CLAUDE.md and the sources above:
- Accessibility or notification scraping to capture call audio [DOC S52].
- Downloading helper or executable code from outside the store [DOC S52].
- Telling users to disable Play Protect or any other OS protection. A competitor's download page does tell users to
  "briefly disable Play Protect scanning" (vendor claim, the S04 site, re-read 2026-12-06); we never do.
- Keepalive tricks (silent audio, fake calls, PushKit or a `voip` mode without a real VoIP service).
- Private iOS APIs; a classic-Bluetooth data link from an accessory to the iPhone without MFi.

## Consequences
- **G2-MEDIA stays BLOCKED** until a real two-way cellular call passes spec §19 on the intended media path: devices
  A (gateway with an active SIM), B (iPhone) and C (an independent consenting line); a test phrase from C heard on B and
  a different phrase from B heard on C with the Android microphone excluded and the method explained; incoming and
  outgoing; simultaneous speech; a 10+ minute call; mute, route change, lock, interruption and link loss. A LAB-001
  PASS, a bench accessory demo, synthetic tones, a VoIP-to-VoIP call or a phone on speaker are not G2-MEDIA evidence.
- **Marketing:** no full-calling claim, no "calls on your iPhone" sales copy and no payment promise while G2-MEDIA is
  open (CLAUDE.md, spec §19). S0's store text says the voice stays on the Android phone. An accessory is not announced
  before G2-MEDIA passes with it. No claim that any route works "on all phones"; the supported list is measured.
- ADR-0006 stays the research record; the capability evaluator's flags do not change.
- ADR-0010 amendment 1 (keep CallKit through a call only when a media route runs) would apply to R11 unchanged [INF].
- After the owner's answers, the coordinator updates `docs/STORE_MATRIX.md` (developer verification, ECM, Advanced
  Protection, privacy manifest, declarations), `docs/RISKS.md`, `docs/BACKLOG.md` (EVAL-ACC-0, the privacy manifest,
  the declarations) and `docs/product/NATIVE-FEEL.md`. This change does not edit them.

## Sources
New register ids, all in `docs/SOURCES.md` (fetched 2026-12-06 unless marked). Existing ids used here: S03, S04, S05.
- S43 AOSP frameworks/base `core/res/AndroidManifest.xml` (android17-qpr2-release and others) — https://android.googlesource.com/platform/frameworks/base/+/refs/heads/android17-qpr2-release/core/res/AndroidManifest.xml
- S44 AOSP `media/java/android/media/AudioManager.java`, `core/api/system-current.txt`, `core/api/current.txt` — https://android.googlesource.com/platform/frameworks/base/+/refs/heads/android17-qpr2-release/media/java/android/media/AudioManager.java
- S45 AOSP `services/core/java/com/android/server/audio/AudioService.java` — https://android.googlesource.com/platform/frameworks/base/+/refs/heads/android17-qpr2-release/services/core/java/com/android/server/audio/AudioService.java
- S46 AOSP Permission module `roles.xml`, `Role.java`; frameworks/base `config.xml` — https://android.googlesource.com/platform/packages/modules/Permission/+/refs/heads/android17-qpr2-release/PermissionController/res/xml/roles.xml
- S47 AOSP telecomm `Call.java`, `LocalVoicemailService.java`, `CallStreamingService.java`, `TelecomManager.java` — https://android.googlesource.com/platform/frameworks/base/+/refs/heads/android17-qpr2-release/telecomm/java/android/telecom/
- S48 Android 18 Beta 1 API diff and "features and changes" — https://developer.android.com/sdk/api_diff/d-beta1/changes ; https://developer.android.com/about/versions/18/features-and-changes
- S49 Enhanced Confirmation Mode — https://android.googlesource.com/platform/packages/modules/Permission/+/refs/heads/android17-qpr2-release/service/java/com/android/ecm/EnhancedConfirmationService.java ; https://support.google.com/android/answer/12623953
- S50 Android developer verification — https://developer.android.com/developer-verification
- S51 Advanced Protection and debugging controls — https://developer.android.com/privacy-and-security/advanced-protection-mode ; https://support.google.com/android/answer/16339980 ; AOSP `AdvancedProtectionManager.java` (android17-qpr2-release) ; https://developer.android.com/reference/android/os/UserManager
- S52 Google Play policy: sensitive permissions, Device and Network Abuse, Malware — https://support.google.com/googleplay/android-developer/answer/9888170 ; …/answer/9888379 ; …/answer/9888380
- S53 Google Play SMS and Call Log policy and declaration — https://support.google.com/googleplay/android-developer/answer/10208820 ; …/answer/16558241 ; …/answer/9214102 ; …/answer/18100766 ; …/answer/17225965
- S54 Google Play Contacts and Local Network declarations — https://support.google.com/googleplay/android-developer/answer/16935362 ; …/answer/16909972
- S55 Foreground-service types and their Play declaration — https://developer.android.com/develop/background-work/services/fgs/service-types ; https://support.google.com/googleplay/android-developer/answer/13392821 ; …/answer/16965181
- S56 Google Play account, testing, fees and user-data rules — https://support.google.com/googleplay/android-developer/answer/6112435 ; …/answer/14151465 ; …/answer/112622 ; …/answer/10144311
- S57 Android 17 behaviour changes — https://developer.android.com/about/versions/17/behavior-changes-17 ; https://developer.android.com/about/versions/17/behavior-changes-all ; https://developer.android.com/about/versions/17/changes/bg-audio
- S58 AOSP Shell manifest (16–17-QPR2, main), CTS `CallAudioInterceptionTest`, ART `runtime.cc` — https://android.googlesource.com/platform/frameworks/base/+/refs/heads/android17-qpr2-release/packages/Shell/AndroidManifest.xml ; https://android.googlesource.com/platform/cts/+/refs/heads/android17-qpr2-release/tests/tests/media/audio/src/android/media/audio/cts/CallAudioInterceptionTest.java
- S59 adb lifecycle in AOSP and the adb developer page — `services/core/java/com/android/server/adb/` (android16-release, android17-qpr2-release), `core/java/android/provider/Settings.java`, `packages/apps/Settings` strings, `system/core/init/service.cpp` (android17-release), `packages/modules/adb` (`daemon/adb_wifi.cpp`, commits 842d331f9e5f and f487f473c82d) ; https://developer.android.com/tools/adb
- S60 Android 17 QPR2 call-forwarding restriction — https://developer.android.com/about/versions/17/qpr2/release-notes ; https://developer.android.com/blog/posts/android-17-qpr-2-is-live-in-aosp ; https://developer.android.com/reference/android/telephony/TelephonyManager ; AOSP packages/services/Telephony `PhoneInterfaceManager.java` (android17-qpr2-release)
- S61 Forwarding codes and the outgoing-call path in AOSP — packages/services/Telecomm `NewOutgoingCallIntentBroadcaster.java` and `MmiUtils.java` (android13-release to android17-qpr2-release), frameworks/opt/telephony `GsmMmiCode.java`, frameworks/base `TelephonyManager.java` ; https://developer.android.com/reference/android/telecom/TelecomManager
- S62 Reject, deflect, transfer and handover in AOSP — frameworks/base `CarrierConfigManager.java`, `ImsReasonInfo.java`; frameworks/opt/telephony `GsmCdmaCallTracker.java`, `ImsPhoneCallTracker.java`; packages/apps/CarrierConfig `assets/`; packages/services/Telephony `res/values/config.xml` ; https://developer.android.com/reference/android/telecom/CallScreeningService
- S63 Apple VoIP endpoint and line facts — PushKit and "Responding to VoIP Notifications from PushKit"; CallKit "Preparing your app to be the default calling app"; LiveCommunicationKit "Preparing your app to be the default dialer app"; `CTCellularPlanProvisioning` — https://developer.apple.com/documentation/pushkit/responding-to-voip-notifications-from-pushkit ; https://developer.apple.com/documentation/callkit/preparing-your-app-to-be-the-default-calling-app ; https://developer.apple.com/documentation/livecommunicationkit/preparing-your-app-to-be-the-default-dialer-app ; https://developer.apple.com/documentation/coretelephony/ctcellularplanprovisioning
- S64 App Review Guidelines (Last Updated October 16, 2026) and the Developer Program fees — https://developer.apple.com/app-store/review/guidelines/ ; https://developer.apple.com/programs/whats-included/
- S65 Apple privacy manifest, CallKit and audio-session error codes — https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api ; https://developer.apple.com/documentation/callkit/cxerror/code/missingvoipbackgroundmode ; https://developer.apple.com/documentation/coreaudiotypes/avaudiosession/errorcode
- S66 AOSP call routing and Bluetooth HFP/MAP — packages/services/Telecomm `CallAudioRouteController.java`, `AudioRoute.java`, `bluetooth/BluetoothRouteManager.java`; packages/modules/Bluetooth `hfp/HeadsetService.java`, `hfp/HeadsetStateMachine.java`, `res/values/config.xml`, `map/` (main)
- S67 AOSP CDD source §7.4.3 and §7.7 — https://android.googlesource.com/platform/compatibility/cdd/+/refs/heads/main
- S68 Android Bluetooth and companion pages — https://developer.android.com/reference/android/bluetooth/BluetoothHeadset ; https://developer.android.com/develop/connectivity/bluetooth/ble-audio/overview ; https://developer.android.com/develop/connectivity/bluetooth/profiles ; https://developer.android.com/develop/connectivity/bluetooth/companion-device-pairing ; https://developer.android.com/reference/android/companion/CompanionDeviceManager ; Android 16 and 17 behaviour-change pages
- S69 Apple accessories — https://developer.apple.com/library/archive/qa/qa1657 ; https://developer.apple.com/bluetooth/ ; https://developer.apple.com/accessories/ ; https://developer.apple.com/accessories/Accessory-Design-Guidelines.pdf ; https://developer.apple.com/documentation/accessorysetupkit
- S70 Espressif ESP-IDF (Bluedroid Kconfig, `hfp_hf` example) — https://github.com/espressif/esp-idf (master, release/v5.5–v6.1)
- S71 BTstack and the Raspberry Pi Pico SDK licence — https://github.com/bluekitchen/btstack (README) ; https://github.com/raspberrypi/pico-sdk (`LICENSE.RP`)
- X16–X24: search summaries and third-party reports, UNVERIFIED (Bluetooth SIG fees, LC3 licensing, EU radio
  cybersecurity rules, SIP vendor list prices, OEM enterprise programs and Samsung Auto Blocker, 3GPP forwarding
  timers, an adbd CVE rating, press reports on adb restrictions, Play Protect's enhanced fraud protection).

## Revision 1 (2026-12-08): R9 adopted as the product call-audio route (D39)

**Decision (owner, D39, 2026-12-08).** After the LAB-001 H2/H4 feasibility run passed on the owner's phone (TR #269),
the owner decided to adopt the **R9 shell-uid helper over on-device Wireless debugging** as the product's call-audio
route for the **gateway app**, built our own way, the way iTell does it (on-device self-pairing, no cable). This
**supersedes** the original body's "R9 stays lab-only" verdict and its "Shipping any of this in another flavor" line,
**for the product gateway app only**. The LAB-001 test tooling is unchanged and stays **USB adb only**.

**What overturned the original premise.** The original body rated R9's store eligibility "UNKNOWN, high risk … no
precedent found". That is now corrected. On 2026-12-08 we examined iTell's SIM-phone app `com.itellapp.android.play`
v1.7 (code 51), pulled over USB from the owner's gateway phone and **installed by Google Play** (`com.android.vending`;
D39 analysis note, static inspection only, no code copied or committed). It uses exactly this self-ADB route: it
declares `WRITE_SECURE_SETTINGS` and **no** RECORD_AUDIO/call-audio permission, guides the user to turn on Wireless
debugging (never silent), discovers adbd over mDNS (`NsdManager`), pairs by QR (`adb pairing_auth aes-128-gcm`), does
an "adb proof", starts a shell-uid `app_process` helper (`--nice-name=itell_shell`) that holds the call-audio
permissions, and uses `WRITE_SECURE_SETTINGS` to keep debugging on across reboots. So a real app ships this pattern on
Play. The coordinator's earlier flat claim that iTell is not on Play was wrong and is retracted (D39).

**What this changes:**
- R9 moves from "lab hypothesis / not pursued as a product path" to **the chosen product call-audio route** for the
  gateway. The design is `docs/lab/CALL-AUDIO-2-product-route.md` (our own implementation, not iTell's code).
- The prohibition "Shipping any of this in another flavor" is **replaced** by a packaging **requirement**: the
  capability ships in the owner-chosen product flavour(s) (`direct` first; `googleplay` behind the Play declaration),
  gated by `check-release-clean.sh`, and kept out of `development` and `lab`.
- "Turning on Developer options or debugging programmatically" stays forbidden **as stated** — the app must **never**
  flip the switch in code. Guiding the user to turn it on themselves (what iTell does, what we build) is **not** that,
  and is required.

**What this does NOT change (the honest limits survive):**
- **G2-MEDIA is still BLOCKED.** This makes R9 a product route; it does not pass the gate. The spec §19 three-device
  procedure still governs any "call audio works" product claim. LAB-001 remains feasibility only.
- **No call audio on any server** (spec §08); live relay between the user's own two phones only; **nothing stored**.
- **Not reliable on every phone** (OEM audio HAL and Android-version variance from the original R9 notes still hold):
  the supported-phone set is enumerated honestly and an unsupported phone is told so.
- **Consent / recording law** per market is unresolved (original owner decision 8); the onboarding states the limit.
- **Play policy is not risk-free**: Google can remove apps using this pattern, and SMS/Call-Log permissions need the
  Play declaration + privacy policy; hence the flavour gate and the owner's per-brand channel choice.
- The surviving "What stays forbidden" list above (exploits, root, disabling OS protections, exposing adb beyond the
  local device, accessibility/notification scraping, off-store executable code, keepalive tricks, private iOS APIs,
  USSD automation, unauthenticated proxy, APK self-updater, `WRITE_SMS` appop over adb, custom crypto) is unchanged.
- Stage 1 (S0, SMS + call control) and R11 (the hands-free accessory) are **not** abandoned; R9 is simply now the
  primary route to call audio, chosen by the owner, because a shipping Play app proves it viable.

**`WRITE_SECURE_SETTINGS` / reboot re-enable.** iTell re-enables debugging after a reboot with `WRITE_SECURE_SETTINGS`.
We build the same switch, reversible from inside the app and disclosed in onboarding/help. **Owner decision
2026-12-08: automatic re-enable, like iTell** (default on) — after a reboot the app re-enables Wireless debugging via
`WRITE_SECURE_SETTINGS` and reconnects (CALL-AUDIO-2 §9 decision 1). The app never grants itself the permission and
never performs the *first* enablement in code — both are done by the user over their own adb during setup, exactly as
the capability itself is.

**Status after Revision 1:** the route is DOCUMENTED as the product design; S2–S7 build it host-first, device runs are
with the owner (D19), and no store submission, signing change or Play upload follows from D39 alone.
