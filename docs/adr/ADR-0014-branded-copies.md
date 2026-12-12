# ADR-0014 — Several branded copies of both apps from one codebase (D29)

- **Status:** PROPOSED (2026-12-07). Written for owner request D29. **Owner direction D32 (2026-12-07):** «همون فعلا برو جلو فوقش اینکه که سایت اسمش عوض میکنم ولی اپ ها از یکی دانلود بشن»
  (go ahead with this for now; at worst I change only the website's name and the apps are downloaded from one [app]).
  So the code steps S1–S5 proceed now, each its own branch, review and merge; S6 after the UI merge (D28); S7–S9 wait
  for the questions of section 6 they depend on. Until the owner answers Q4–Q8 the recommended answers are the working
  defaults; they only matter once a second brand exists. Q1 (D01) stays OPEN, so no real brand is built. The owner's
  fallback, if the stores refuse a second app, is option D plus separate website names (section 5.4).
  **D33 (same day):** «فعلا نمیخام دو برند جدا باشه» (for now I don't want two separate brands): only S1 continues; S2–S5
  wait until the owner wants a second brand. Research note on language-only twins: `docs/research/STORE-LANGUAGE-VARIANTS.md`.
- **Question.** The owner wants to build, whenever they like, separately branded copies of both apps (the Android
  gateway and the iPhone companion) from this one codebase: «میخام هر وقت خواستم اپ از همین پروژه با نام های دیگه هم
  درست کنم» (D29). A copy differs in name, ids, icons, colours, store text and admin-panel domain. What must differ per
  brand, what must not, how is a brand chosen at build time, how are brands kept apart, and what do the stores allow?
- **Decides (once accepted):** the brand definition and its validator; which identifiers differ per brand; the link
  isolation between brands (BLE service UUIDs, a family id bound into the Noise prologue and the PB1 text prefix);
  how Gradle and XcodeGen pick a brand; the guards; the order of the later code steps.
- **Does not change:** ADR-0003 (the `com.example.simcompanion.*` placeholders stay until D01, and stay afterwards as
  the never-shippable default brand); ADR-0005 (snow, the Noise patterns, no custom handshake); ADR-0007 (PB1) and
  ADR-0008 (L2CAP) except the additions proposed in section 3.3, which go through `constants.json` first; ADR-0009
  (background modes); ADR-0010; D19/D21 (no install, signing, store action or merge without the owner); D24 and
  ADMIN_SCOPE (no key, pairing or communication data on a server; the local link never depends on the server); D28
  (no UI screenshots in CI; the languages are D34's four: en, ar, fa, tr). **No acceptance criterion is loosened.**
- **Depends on:** D01 (the first real brand's name and ids) stays OPEN; the D17 UI preview (branch `claude/ws-u-ui`,
  merge approved by D28) carries most of the name-bearing strings and the colour tokens; the admin panel (branch
  `claude/admin-panel`, ADR-0012) and the Android sign-in (branch `claude/android-signin`, ADR-0013 PROPOSED) carry the
  domain and the account address.
- **Method and limits.** The inventory is a grep of `main` at fe4bd23 and a read (`git show`, no checkout) of the
  branches `claude/ws-u-ui` at 30df9c4, `claude/admin-panel` at e508295 and `claude/android-signin` at d75dc68. Store
  and platform texts were fetched on 2026-12-07 and are quoted, not paraphrased, where a decision rests on them
  (section 7). `support.google.com` refused the web-fetch tool (its safety check was rate-limited), so its pages were
  downloaded with `curl` through the session proxy and read as text; `noiseprotocol.org` did not resolve, so the Noise
  specification was read from its GitHub source (`noiseprotocol/noise_spec`). Cafe Bazaar, Myket and direct APK rules
  were not researched (STORE_MATRIX: UNKNOWN). **Nothing was built or run for this ADR**; no claim here is
  BUILD_VERIFIED, AUTOMATED_TEST_VERIFIED or DEVICE_VERIFIED.
- **Labels.** **[C]** confirmed in a primary source of section 7 (official documentation or policy, fetched
  2026-12-07). **[R]** this repository at the commits above (read, not run). **[I]** our inference. **[U]** unknown.

## Answer in short
- **Possible, from one codebase, without a fork.** One folder per brand, `brands/<brand_id>/brand.json` with its icons
  and store texts, checked by one validator. Gradle picks a brand with `-Pbrand=<id>` and XcodeGen with a generated spec
  that includes `apps/ios/project.yml`. With no brand given, every build is today's placeholder build, byte for byte in
  its inputs, so every script, test, CI job, the mutation smoke and the dev-UI contract keep working unchanged.
- **What differs per brand:** the Android `applicationId`, the iOS bundle ids and App Group, the display name, the app
  name inside the shared texts, icons, optionally a few colours, store text, the admin-panel deployment and domain, the
  account-service address, and the link family (BLE service UUIDs, a family id in the Noise prologue and the PB1 QR
  prefix). **What stays the same:** all code, Kotlin/Swift packages, feature copy, the protocol, the Noise patterns,
  the Keystore alias and Keychain service names (they are already private to each app), log tags and launch extras.
- **Brands are kept apart.** Recommended: a gateway of brand A refuses an iPhone app of brand B. Separate app ids keep
  their keys apart (the Android Keystore and the iOS Keychain are per app [C]); distinct BLE service UUIDs keep them
  from seeing each other; a family id bound into the Noise prologue makes a cross-brand handshake fail [C]; a
  brand-tagged PB1 prefix refuses another brand's QR before any connection. Today's placeholder keeps its exact bytes.
- **The stores are the hard limit, not the code.** Apple: "Don't create multiple Bundle IDs of the same app" (4.3(a))
  and template services "should not submit apps on behalf of their clients" (4.2.6) [C]. Google Play lists "Creating
  multiple apps with highly similar functionality, content, and user experience" as a Repetitive Content violation, and
  enforcement extends to "related" developer accounts [C]. **So several near-identical brands from the owner's one
  account are likely to be refused and put the account at risk [I].** A brand that belongs to another company should be
  published from that company's own Apple and Google accounts, with its own signing, privacy policy and support; even
  then approval is not guaranteed [I]. If every brand is the owner's own, one app per platform with a localized store
  name may meet the goal without a second app [C for localized names; I for the fit].
- **Recommendation (PROPOSED):** option A (build-time brand definitions, section 5), built in nine small steps after
  the owner's answers; the placeholder stays the default forever and is never shipped.

## 1. Inventory of brand- and identity-bearing values

Per brand: **MUST** differ, **MAY** differ, or **SAME** (must stay the same). "Per app" means the platform already
scopes the value to one installed app, so two brands cannot collide on it.

### 1.1 Store and system identity

| # | Item | Where today [R] | Value today | Per brand | Why |
|---|---|---|---|---|---|
| I1 | Android `applicationId` | `apps/android/app/build.gradle.kts:19` | `com.example.simcompanion.gateway` | **MUST** | The store and the phone identify the app by it; "If you change the application ID, Google Play Store treats the upload as a completely different app" [C]. |
| I2 | Flavour suffixes | `build.gradle.kts:33-35` (`development`, `.dev`), `:44-46` (`lab`, `.lab`) | `.dev`, `.lab` | **SAME** rule, applied to each brand's id | One rule for all brands; the validator checks the suffixed ids too (`a.b` + `.dev` must not equal another brand's `a.b.dev`). The `lab` flavour (LAB-001, debug only) exists only for the default brand. |
| I3 | Android `namespace`, Kotlin packages, `:labhelper` namespace, proto `java_package`, UniFFI `package_name`, generated catalogue package | `build.gradle.kts:12`, `apps/android/labhelper/build.gradle.kts:21`, `packages/protocol/proto/simcompanion/v1/envelope.proto:28`, `packages/secure-session/uniffi.toml:2`, `packages/test-vectors/generator/gen_catalogue_semantics.py:108` | `com.example.simcompanion.*` | **SAME** | Code, not identity: the namespace "is used as the Kotlin or Java package name for its generated R and BuildConfig classes" and can be set "independent of the application ID" [C]. One codebase means one namespace. |
| I4 | Manifest component names, private intent actions and extra keys | `src/development/AndroidManifest.xml:23,28`, `src/debug/AndroidManifest.xml:17`, `AndroidSms.kt:67-68`, `CallNotifications.kt:113-115`, `AndroidCalls.kt:15`, `SeriesAlarmReceiver.kt:42` | `com.example.simcompanion.gateway.…` | **SAME** | Class names (code). The actions are set on explicit-component intents (`Intent(context, X::class.java)`, `AndroidSms.kt:38`), so a second brand on the phone never receives them [R]. |
| I5 | iOS bundle ids | `apps/ios/project.yml:8` (`bundleIdPrefix`), `:56`; `project-contacts.yml:50` | `com.example.simcompanion.companion.dev`, `….dev.contacts` | **MUST** | The App Store's identity; "You can't change this property after you upload a build" [C]. Derived per brand: `<bundle_id>.dev` (debug), `<bundle_id>.dev.contacts`. |
| I6 | App Group | `apps/ios/Entitlements/SimCompanion.entitlements:7`, `SimCompanionContacts.entitlements:7`, `apps/ios/Sources/SimCompanionPhone/ProvidedContacts.swift:314` | `group.com.example.simcompanion.companion` | **MUST** | A shared container and a Keychain access group [C]; two brands of one team in one group would share the Android contacts file (PRIVACY_DATA_MAP C23). Derived: `group.<bundle_id>`. The Swift constant becomes an Info.plist lookup whose default is today's value. |
| I7 | Keychain item | `apps/ios/App/SimCompanion/Link/CompanionPairing.swift:22-23`, `packages/protocol/PAIRING.md:147` | service `com.example.simcompanion.companion.trust`, account `trust-v1`, no access group, no `keychain-access-groups` entitlement | **SAME** names; **never shared** | With no group given, an item goes to the app's default access group, which is "the app ID" (team ID + bundle ID), and "no other app is in this group" [C]. Separate bundle ids therefore separate the pairings. Guard: no brand may declare `keychain-access-groups` or another brand's App Group. |
| I8 | Android Keystore key and sealed record | `apps/android/app/src/main/kotlin/com/example/simcompanion/gateway/pairing/KeystoreStorage.kt:26,96`; PAIRING.md (file `trust-v1.bin` in no-backup storage) | alias `sc_trust_wrap_v1`, AAD `"SimCompanion trust record v1"` | **SAME** | The Android Keystore lets "an individual app store its own credentials, which only that app can access" [C]; the file is in the app's private storage. |
| I9 | Install id file | PAIRING.md (`Application Support/sc-install-id-v1`) | `sc-install-id-v1` | **SAME** | Per app container. |
| I10 | CoreBluetooth restore identifier | `apps/ios/App/SimCompanion/Link/SharedCentral.swift:31` | `com.example.simcompanion.companion.central` | **SAME** | Names a central manager inside one app [I]; the dev-UI contract anchors this literal (`docs/product/DEV-UI-CONTRACT.md` §2 on `claude/ws-u-ui`). |
| I11 | Logger subsystem, dispatch queue labels | `DiagnosticsLog.swift:10`, `LinkSessionModel.swift:113`, `LinkTestModel.swift:58`, `SyntheticRunRecorder.swift:35`, `Audio/CallAudioEngine.swift:38-39,418` | `com.example.simcompanion.companion`, `….media.*` | **SAME** | Internal; logs are per process. |
| I12 | iOS target, product and executable name | `project.yml:6,20`; `scripts/build-ios.sh:53,62,71`; `scripts/mac/capture-lt1.sh:74-75`; `scripts/mac/lt1-ios-filter.awk:46-47` | `SimCompanion` | **SAME** | The device-run capture filters on the process name `SimCompanion[pid]`. People see `CFBundleDisplayName` (I13), not the executable [I]. |

### 1.2 Names, strings, notifications

| # | Item | Where today [R] | Value today | Per brand | Why |
|---|---|---|---|---|---|
| I13 | iOS display name | `project.yml:73`, `project-contacts.yml:56` (main 64308dca) | `2Tell` since D36 (`SIM Companion (dev)` at fe4bd23), not localized (COPY-RULES §1); no `InfoPlist.strings` carries it | **MUST** | The name under the icon. App Store names are 2 to 30 characters [C]. |
| I14 | Android `app_name` and lab label | `src/main/res/values/strings.xml:4`, `values-fa/strings.xml:3`, `src/lab/res/values/strings.xml:3`; the development flavour's `src/development/res/values{,-fa}/strings.xml` | `2Tell` (English and Persian alike), `2Tell Lab` since D36 (`SIM Companion (dev)`, `SIM Companion (توسعه)`, `SIM Companion Lab` at fe4bd23); the development flavour `2Tell Dev` since D43 (S7 F6: not taken for the product app beside it) | **MUST** (lab: default brand only) | Launcher label (`AndroidManifest.xml:38`). |
| I15 | The app name inside feature texts | main: `strings.xml:32,36,38,63` and `values-fa/strings.xml:31,33,35,60` (notification titles, pairing hint); `en.lproj` and `fa.lproj/Localizable.strings:47` (`pairing.scan.denied.body`). `claude/ws-u-ui`: `Shell.strings` 14 entries in each language (7 on that branch; en, ar, fa, tr since D34), `Localizable.strings` 1 in each, `strings_shell.xml` 3 in English (with `shell_app_name`, `translatable="false"`) and 2 in each other language, `app.name` in every `Shell.strings` | `2Tell` since D36 (`SIM Companion` at fe4bd23 and on the UI branch) | Name **MUST**; the copy around it **SAME** | Feature copy stays shared (D29). Turkish inflects the name (`iPhone'unuzda 2Tell'i açın`, `values-tr/strings_shell.xml:41` on main), so a plain substitution can be wrong (section 3.6). |
| I16 | Permission usage texts | `project.yml:67-71`; `InfoPlist.strings` in each language (7 on `claude/ws-u-ui`; en, ar, fa, tr since D34) | no app name | **SAME** | Shared copy. |
| I17 | Notification ids | Android channels `link_test`, `telephony_calls`, `telephony_missed` (`LinkTestService.kt:57`, `CallNotifications.kt:109-110`); iOS category `sc.sms`, action `sc.sms.reply` (`Sources/SimCompanionPhone/NotificationRoutes.swift:22,24`), threads `calls`, `missed-calls`, `synthetic-test` | no name | **SAME** | Per app. Channel names are shared strings; titles with the name are I15. |
| I18 | CallKit mark | `apps/ios/App/SimCompanion/Calls/CallController.swift:93-122` (`iconTemplateImageData`, a SIM outline drawn in code, "A placeholder until the brand (owner decision D01)"); no `localizedName` | drawn glyph | **MAY** | A brand glyph is optional; the default keeps today's drawing. |

### 1.3 Link and protocol

| # | Item | Where today [R] | Value today | Per brand | Why |
|---|---|---|---|---|---|
| I19 | BLE service and characteristic UUIDs | `packages/protocol/constants.json:87-91`; `apps/android/protocol/.../ProtocolConstants.kt:37-40`; `apps/ios/Sources/SimCompanionProtocol/ProtocolConstants.swift:34-37`; used by `GattServerTransport.kt:131,566-569` and `BLECentralTransport.swift:59` | `b80e6610…66c1` (service), `…6611`, `…6612`, `…6613` | **MUST per link family** (recommended) | Section 2. The constants' own comment: "Changing them is a protocol-major change." |
| I20 | Advertising and discovery info | `GattServerTransport.kt:566-569` (`setIncludeDeviceName(false)`, service UUID only); `LINK.md:1170-1171` | `{"lt":1,"lf":1,"pv":…,"role":"gateway","auth":"none"}` | **SAME** | No name and no brand in the air; adding a brand field would add nothing the service UUID does not already say. |
| I21 | L2CAP PSM | `LINK.md:1022-1023` ("The PSM is used only from an offer accepted here: never from discovery data or advertising"); `constants.json` `catalogue.l2cap_min_psm` 128, `l2cap_max_psm` 255 | stack-assigned, sent inside the authenticated session (`l2cap_offer`) | **SAME** | There is no PSM advertisement to brand. A channel is bound to the control session by its own prologue (I23). |
| I22 | PB1 QR text | `constants.json:150` (`text_prefix`), `PairingBootstrap.kt:12`, `PairingBootstrap.swift:10`, `gen_pairing_vectors.py`; prologue marker `PB` | `SCPB:` + base32 of 74 bytes; no label shown to people | Prefix **MAY**, recommended per family | A brand-tagged prefix refuses another brand's QR before any Bluetooth connection (section 3.3). |
| I23 | Noise patterns and prologue | `packages/secure-session/src/lib.rs:24,26`; `NoiseLinkAuthenticator.kt:283`, `NoiseLinkAuthenticator.swift:192`; `ChannelPrologue.kt`/`.swift`; `LINK.md:881-886,1024-1026`; `PAIRING.md:83-91`; `gen_pairing_vectors.py:30`, `gen_stream_framing_vectors.py:23` | patterns `Noise_XKpsk3_25519_ChaChaPoly_SHA256`, `Noise_KK_25519_ChaChaPoly_SHA256`; prologue `"SimCompanion LK1 Noise v0"` + mode byte (+ `PB` binding, or `L2` binding) | Patterns **SAME**; prologue **MUST per family** except the default | **Today the prologue binds no app id and no brand**, only the codename label, the mode and the PB1 attempt or the L2CAP offer. Section 2. |
| I24 | Envelope, framing, negotiation | `packages/protocol/` (EV1, LF1, NV1), proto package `simcompanion.v1` | — | **SAME** | One protocol. |

### 1.4 Tooling

| # | Item | Where today [R] | Per brand | Why |
|---|---|---|---|---|
| I25 | Launch extras | gateway: `sc_link_test`, `sc_link_mode`, `sc_link_unauthenticated`, `sc_noise_*`, `sc_pairing_open`/`_cancel`/`_unpair`/`_attempt`/`_allow_screenshot`, `sc_synthetic_*`, `sc_lab_*`; iPhone: `-sc_pairing_qr`, `-sc_pairing_scan`, `-sc_pairing_unpair`, `-sc_noise_*`, `-sc_session_max_age_ms`, `-sc_lab_*` and others | **SAME** | Debug-only, delivered to one package. |
| I26 | Log tags | `SCLinkTest`, `SC-TEL`, `SC-CMD`, `SC.media`, `SC.lab` (and `SC-ACCOUNT` on `claude/android-signin`) | **SAME** | The reports parse them. With two brands on one phone the scripts must filter by the brand's process (I27). |
| I27 | Mac scripts' ids | 20 scripts under `scripts/mac/` set `PKG=com.example.simcompanion.gateway.dev`, `ACT=$PKG/com.example.simcompanion.gateway.MainActivity` and/or `APP=com.example.simcompanion.companion.dev` (25 scripts there name the ids; for example `lk1-g1-run.sh:37-39`, `lk1-qronly-run.sh:50-52`, `sim-control-run.sh:38`); `lab-001-run.sh:41-42` and `lab-helper-start.sh:26` already take `LAB_APP_ID`/`DEV_APP_ID`; `lk1-background-report.py:2775-2791` (self-test lines); `lt1-ios-filter.awk:49` (`simcompanion.companion` in runningboardd lines) | **SAME** default; a brand override later (step S8) | Device runs are made with the placeholder builds. The activity class name stays the same for every brand (I4). |
| I28 | CI and checks that name code packages | `.github/workflows/ci.yml:142`, `scripts/mutation-smoke.sh:119`, `scripts/mac/check-release-clean.sh:51,57` (`Lcom/example/simcompanion/synthrun/`), `scripts/check-lab-isolation.sh:45-46` | **SAME** | They name code (I3), not identity. |

### 1.5 Outside the two apps

| # | Item | Where today [R] | Per brand | Why |
|---|---|---|---|---|
| I29 | Admin panel name and domain | `claude/admin-panel` e508295: `infrastructure/.env.example:3-4` (`APP_NAME=2Tell`, `PUBLIC_DOMAIN=2tell.app`), `:17` (`MAIL_FROM`), `infrastructure/coolify/docker-compose.yaml:33-34,59-60`, `services/api/internal/config/config.go:72-73`; run-time override in `services/api/internal/server/settings.go:15-19,56,116-122` and `GET /v1/public/branding` (`routes.go:17`); `apps/admin/src/lib/server-branding.ts` | **MUST** (one deployment per brand) | The panel is single-tenant: one name, one domain, one database (ADR-0012 §7 "Brand and domain are configuration"). |
| I30 | Account-service address in the gateway | `claude/android-signin` d75dc68: `apps/android/account/build.gradle.kts:24-49` (Gradle property `simcompanion.accountBaseUrl`, empty by default, HTTPS origin only) | **MUST** | Each brand signs in to its own panel's API. |
| I31 | Launcher and store icons | none: no `android:icon` in `src/main/AndroidManifest.xml`, no app icon asset in the iOS project; the `ic_shell_*` drawables on `claude/ws-u-ui` are feature glyphs | **MUST** for a store brand | A brand's own artwork; never another app's (CLAUDE.md; BACKLOG line 145). |
| I32 | Colours | `claude/ws-u-ui`: `packages/design/tokens.json` (token set "Nightglass", `color`, `android_material3_dark`, `contrast` thresholds 4.5/3.0/4.5), mirrored in `Sources/SimCompanionShell/ShellTokens.swift` and `gateway/ui/theme/ShellColors.kt`, checked by `ShellTokensTests` and `ShellColorsTest` | **MAY** (a few accent keys) | Any override must still pass the same contrast rules. |
| I33 | Store text, screenshots, privacy and support URLs | none (STORE_MATRIX: nothing submitted) | **MUST** | Each listing is the brand's own. Screenshots are made by hand from the brand's build (D28: none in CI). |
| I34 | Version numbers | `build.gradle.kts` `versionCode`/`versionName`; `project.yml` `MARKETING_VERSION`/`CURRENT_PROJECT_VERSION` | **SAME** | One code version; a store only needs each app's own numbers to increase [I]. |

## 2. Isolation between brands

### 2.1 What separates two brands, layer by layer
- **Keys and pairings (must never be shared).** Distinct app ids give each brand its own Android Keystore entries
  ("which only that app can access" [C]), its own private files, and its own Keychain default access group (team ID +
  bundle ID; "no other app is in this group" [C]). This holds even when two brands are signed by the same Apple team,
  as long as neither declares `keychain-access-groups` nor shares an App Group (App Group names are usable as Keychain
  access groups [C]). The validator enforces both (section 3.2).
- **Discovery.** The iPhone scans only for its family's service UUID: in the background "your app must explicitly scan
  for one or more services by specifying them in the serviceUUIDs parameter" [C]. With distinct UUIDs a brand-B iPhone
  never connects to a brand-A gateway, so there are no wasted connects, no rejected handshakes and no rejection back-off
  between brands. Two gateway apps on one Android phone would each register their own GATT service instead of two
  services with one UUID. This is isolation, not security: anyone can advertise any UUID (LINK.md 5.1, THREAT_MODEL TB1).
- **Authentication (the security boundary).** Noise: "If both parties do not provide identical prologue data, the
  handshake will fail due to a decryption error" [C]. Binding a family id into every prologue (PAIRING, RECONNECT and
  CHANNEL) makes any cross-family handshake fail at the first message the other side reads, using the existing library
  and patterns (ADR-0005; no new primitive, no handshake change). The repository already tests a prologue mismatch
  (`prologue_mismatch_is_rejected`, `packages/secure-session/src/tests.rs:289`) [R].
- **The QR.** A family-tagged PB1 prefix lets the scanner refuse another brand's code with a clear message
  (`OTHER_BRAND`) before any Bluetooth connection and without spending one of the gateway's five failures. The prefix
  is not a security control: the iPhone always uses its own family id in the prologue, never one taken from the QR.

### 2.2 Should a brand-A gateway refuse a brand-B iPhone app? Recommended: yes
- Each brand is a different product with its own developer account, signing key, update cadence, privacy policy,
  support and admin panel. A cross-brand pair would let brand B's code (signed and shipped by someone else) control
  brand A's SIM, and mix two companies' support and licences [I].
- Brands may ship protocol versions at different times; NV1 handles versions, but not who supports the pair [I].
- If the owner wants brands that pair with each other, they share one **link family**: the same UUIDs, the same family
  id, the same QR tag. The schema allows it (`link.family_id`); the validator requires identical link sections inside a
  family. Default: one family per brand (owner question Q4).
- **Two brands on one phone.** On the iPhone, two brands are simply two apps. On the Android phone, two gateway apps
  would compete for the default phone and SMS roles and the Bluetooth radio [I]; one brand per gateway phone is the
  supported setup (documented, not enforced).

### 2.3 Changing an identifier loses the stored pairing
- An installed app's pairing lives under its app id: the Keystore key and the no-backup file (Android), the Keychain
  item in the app's access group and the install id file (iOS). A build with another app id is another app: it starts
  unpaired. A changed family (UUIDs or prologue binding) makes the stored pins useless too: RECONNECT fails, so the
  user pairs again. Keys are never migrated between app ids (they cannot be, by design).
- **From the placeholders to the first real brand (D01).** The `com.example.simcompanion.*` ids stay as the
  `placeholder` brand: the default for every script, test and CI job, never store-eligible (ADR-0003 calls them
  "deliberately non-registrable"). The first real brand is added beside it as `brands/<id>/` with its own ids and its
  own family. On the owner's test phones it installs next to the placeholder build and is paired once by QR; the
  placeholder build can then be uninstalled. No customer loses anything: nothing has been published (STORE_MATRIX).
- **After a brand's first store upload** its `applicationId`, bundle ids, App Group, family id and UUIDs are frozen:
  "you should never change the application ID" [C]; the bundle ID cannot change after a build is uploaded [C]. A later
  change is a new app or a protocol-major change and means every user pairs again.
- **Moving an app to another Apple account later** keeps the app but changes the team ID behind its Keychain access
  group; Apple says, for Keychain sharing, "users must re-login once as the app cannot retrieve the authentication token
  from the keychain" [C]. For this app that means pairing again [I]. Starting each brand in its final owner's account
  avoids it.

## 3. Mechanism

### 3.1 The brand definition
One folder per brand; the folder name is the brand id. Proposed layout (nothing is created by this ADR):

    brands/<brand_id>/brand.json
    brands/<brand_id>/icons/android/ic_launcher_foreground.png, ic_launcher_background.png, ic_launcher_monochrome.png
    brands/<brand_id>/icons/ios/AppIcon-1024.png, CallKitTemplate.png (optional)
    brands/<brand_id>/colors.json        (optional; overrides of allowed token keys)
    brands/<brand_id>/store/<lang>.json  (title, subtitle or short description, description, keywords)

`brand.json` (format `simcompanion-brand`, `format_version` 1). Unknown keys are refused.

| Key | Rule | Placeholder value (today) |
|---|---|---|
| `brand_id` | `^[a-z][a-z0-9]{2,15}$`, equals the folder name, never reused | `placeholder` |
| `default` | true for exactly one brand, the placeholder | true |
| `store_eligible` | false if any id is under `com.example.`; true only with every owner item present (else exit 4) | false |
| `name` | 2–30 characters, no control characters, not "(dev)"; never contains, or is contained in, another brand's name (case-folded); every build shows it as it is (D36: no "(dev)" suffix, not translated) | `2Tell` (D36; `SIM Companion` before) |
| `android.application_id` | Android rules [C] (two or more segments, each starting with a letter, `[a-zA-Z0-9_]`); the derived `.dev` and `.lab` ids unique across all brands | `com.example.simcompanion.gateway` |
| `android.lab` | true only for the default brand | true |
| `ios.bundle_id` | reverse-DNS; derived ids `<bundle_id>.dev`, `<bundle_id>.dev.contacts`, App Group `group.<bundle_id>` | `com.example.simcompanion.companion` |
| `link.family_id` | `^[a-z][a-z0-9]{2,15}$` or `""` for the default family; QR tag = upper case of it | `""` |
| `link.ble` | four UUIDs: random v4 base, low byte of the first field `10`, `11`, `12`, `13` (the scheme of `constants.json`); never a Bluetooth SIG base UUID; unique across families | `constants.json` `ble` |
| `account.base_url` | empty or an HTTPS origin (ADR-0013's rule) | `""` |
| `admin.public_domain`, `admin.privacy_url`, `admin.support_url` | lower-case host; HTTPS URLs; unique domain per brand | empty |
| `store.languages` | a subset of D34's four languages (`en`, `ar`, `fa`, `tr`; D28's seven until D34) | `[]` |

Team IDs, signing keys, keystore passwords and store credentials are **never** in a brand folder: signing stays the
owner's (spec §32), chosen in Xcode or passed at release time.

### 3.2 The validator
`scripts/brand/validate.py`, run with `python3 -I`, standard library only (PNG sizes read from the IHDR chunk).
`--all` checks every brand, `--brand <id>` one, `--self-test` runs it against synthetic fixtures under
`tests/fixtures/brands/` (one good set, one bad brand per rule). Exit codes as `scripts/` use: **0** ok, **1** a check
failed, **2** usage, **3** BLOCKED (the `brands/` folder or a file it names is missing), **4** needs owner (a brand marked
`store_eligible` lacks an owner item: icons, store text for a listed language, privacy or support URL, domain).
Checks:
1. Schema: types, patterns, required keys, no unknown keys.
2. Uniqueness across all brands: brand id, case-folded name and containment, every derived Android and iOS id, App
   Group, family id (except inside one family), every UUID, QR tag, admin domain, sha256 of every icon file.
3. Families: brands that share a family id have identical `link` sections; the default family is exactly
   `constants.json` `ble` with an empty family id.
4. Placeholder equals today: the placeholder's values equal the literals in `build.gradle.kts`, `project.yml`,
   `project-contacts.yml`, both entitlements files and `constants.json`, so drift between the brand file and the build
   files is caught; only the placeholder may use `com.example.`; a `store_eligible` brand may not.
5. Isolation: no brand's generated entitlements contain `keychain-access-groups` or another brand's App Group.
6. Icons: present when required, PNG, expected sizes, not equal (sha256) to another brand's.
7. Colours: only the allowed keys of `tokens.json`; `#RRGGBB`; the merged palette passes the `contrast` thresholds that
   `ShellTokensTests`/`ShellColorsTest` enforce (text 4.5:1 on every background stop, button labels 4.5:1, tile glyphs
   3:1).
8. Store text: present for each listed language; the name within 30 characters [C]; length limits per field.

### 3.3 Protocol (through `constants.json` first)
The change follows CLAUDE.md's order: `constants.json` → `PAIRING.md`/`LINK.md`/`FRAMING.md` → generators and vectors →
Swift codegen → Kotlin and Swift; parity tests stay green. Proposed additions (not applied):
- `constants.json` gains a `brand` block: `default_family_id` `""`, the family id pattern, `prologue_binding_marker`
  `"BR"`, the QR tag form, and `pairing.rejections` gains `OTHER_BRAND`.
- **Prologue.** For the default family nothing changes. For family `F` the bytes `"BR" || len(F) (1 byte) || F (ASCII)`
  are appended **last** to every prologue:
  - PAIRING: `"SimCompanion LK1 Noise v0" || 0x01 || "PB" || format || flags || attempt_id || "BR" || len || F`
  - RECONNECT: `"SimCompanion LK1 Noise v0" || 0x02 || "BR" || len || F`
  - CHANNEL: `"SimCompanion LK1 Noise v0" || 0x03 || "L2" || control_session_id || offer_id || purpose || "BR" || len || F`

  The mode byte keeps its position, so prologues of different modes never collide; inside a mode a family prologue is
  longer than the default one and length-prefixed, so two families never collide. `l2cap.prologue_bytes` (61) becomes
  "61 for the default family, 64 + len(F) otherwise". The label stays the codename: it is never shown to anyone.
- **PB1 text.** Default family: `SCPB:` (unchanged). Family `F`: `SCPB-` + upper(`F`) + `:` (QR alphanumeric
  characters only, like the base32 body, so the code stays as dense). Order: `TOO_LONG` as today; then the app's own
  prefix passes; a text that starts with `SCPB:` or with `SCPB-` + 3 to 16 of `A-Z0-9` + `:` but not with the app's own
  prefix is `OTHER_BRAND`; anything else `BAD_PREFIX`. Every existing vector keeps its result (`scpb:`, `SCPA:`, `SCPB` without the colon stay
  `BAD_PREFIX`); new vectors use a fictional fixture family. The longest prefix (22 characters) plus the body stays
  under `max_text_chars` (256).
- **Code.** A `LinkIdentity` value (four UUIDs, family binding, QR prefix) is injected into the GATT transports, the
  keyrings and authenticators, `ChannelPrologue` and `PairingBootstrap`; its default is built from `constants.json`, so
  today's behaviour and every existing test are unchanged. Android takes it from `BuildConfig`, iOS from Info.plist keys
  written by the brand build (absent keys mean the default).

### 3.4 Android
- `./gradlew` with no property is today's build. `-Pbrand=<id>` (non-default) makes `build.gradle.kts` read
  `brands/<id>/brand.json` (for example with `groovy.json.JsonSlurper`, which Gradle ships [I]), set `applicationId`, add `BuildConfig` fields (`BRAND_ID`,
  the family id and UUIDs), and disable every `lab` variant (the existing `beforeVariants` filter, extended).
- Variant and task names stay `developmentDebug` etc., so CI, scripts and the mutation smoke need no change. (A product
  flavour dimension per brand would rename every variant; Gradle makes "the product of the number of flavors in each
  flavor dimension and the number of build types" variants [C]. See option B.)
- The name strings come from a generated resource overlay (`scripts/brand/strings.py`, section 3.6) written under
  `apps/android/app/build/generated/brand/<id>/res` and added to the `debug` and `release` build-type source sets.
  Build-type source sets outrank `main` ("values defined in a file in the build type source set override..." [C]);
  two directories of one source set have equal priority and a duplicate resource is a build error [C], which would be
  loud, not silent. `src/main/res/values/strings.xml` and `values-fa/strings.xml` (hashed by the dev-UI contract) are
  never edited.
- Gradle refuses a brand build whose overlay stamp (the sha256 of `brand.json` written by the generator) is missing or
  stale, so the build always goes through the script that validates first.
- Icons (step S6): a brand-only manifest overlay or `manifestPlaceholders` in a manifest the contract does not hash;
  whether AGP 9.5's Variant API can add a generated manifest is [U] and is checked in that step. The default brand keeps
  the system icon.

### 3.5 iOS
- `scripts/build-ios.sh` with no `SC_BRAND` is today's build from `project.yml` (or `project-contacts.yml`).
- With `SC_BRAND=<id>` the script validates, then writes `build/brand/<id>/ios/project.yml`, which `include`s the
  committed spec and overrides `PRODUCT_BUNDLE_IDENTIFIER` (app and extension), `INFOPLIST_KEY_CFBundleDisplayName`,
  `CODE_SIGN_ENTITLEMENTS` (generated entitlements with the brand's App Group) and adds Info.plist keys (`SCBrandId`,
  `SCLinkFamily`, `SCBle*`, `SCAppGroup`) through `info.properties`. This is the pattern `project-contacts.yml` already
  uses (it includes `project.yml` and adds settings) [R]; XcodeGen documents that "specs are merged additively" and
  that environment variables can be used with `${SOME_VARIABLE}` [C]. That an including spec's scalar overrides the
  included one is [I] and is proven by the first iOS step on the Mac.
- `ProvidedContacts.appGroup` and the link identity read those keys with today's values as defaults; Linux tests cover
  the reader.
- Name strings: the generated spec adds a build phase that replaces the built bundle's `.strings` tables with the
  substituted copies before signing; if that proves fragile on the Mac, the fallback is one host-tested substitution in
  the shell's string lookup. `build-ios.sh` then checks the built `Info.plist` (bundle id, display name, `SC*` keys),
  the generated entitlements, and that no table still contains the default name.

### 3.6 Strings: only the name changes
- One engine, `scripts/brand/strings.py` (`python3 -I`, `--self-test`), for both platforms: it reads the shared tables,
  replaces the default name (`2Tell` since D36, also the display name of every build; `SIM Companion` and the dev
  display names before) with the brand's name in the entries that contain it, and writes only those entries (Android
  overlay XML per `values-*` folder; iOS tables per `.lproj`).
- A plain substitution is unsafe where a language inflects the name. The engine refuses a table where the default name
  is followed by an apostrophe suffix (`2Tell'i`, `2Tell'in` on main since D36) unless the brand file gives that entry
  for that language. The lasting fix is a copy rule: the name never takes a suffix and stands next to the word for
  "app" (in Turkish the suffix goes on `uygulaması`). That is a copy change on the UI branch with native review (tr is
  a draft, D28), outside the hashed files.
- The display name stays untranslated, as COPY-RULES §1 already says.

### 3.7 Icons and colours
- Icons come only from the brand folder; the validator refuses a file equal to another brand's. The CallKit glyph is
  optional (default: today's drawing).
- A brand may override only accent keys (`button.gradient_start`, `button.gradient_end`, `button.glow`,
  `background.glow`, `text.accent` and the matching `android_material3_dark` primary keys); backgrounds, status and tile
  colours stay shared. The shells read colours through one palette whose default is `tokens.json`; the step that adds
  overrides (S6, after the UI merge) runs the token tests once per palette.

### 3.8 Admin panel and account service
- One deployment per brand: the same image, its own environment (`APP_NAME`, `PUBLIC_DOMAIN`, `MAIL_FROM`), its own
  database, mail domain, staff and reseller accounts. No customer, reseller or account crosses brands. A multi-tenant
  panel would be a new ADR (ADR-0012 is single-tenant) and is not recommended now.
- The gateway's `simcompanion.accountBaseUrl` comes from the brand's `account.base_url`. DNS, servers, mail services and
  their cost stay owner actions (D24).

### 3.9 One build command per brand and platform

| Brand | Android gateway | iPhone companion |
|---|---|---|
| placeholder (default) | `scripts/build-android.sh development debug` (unchanged) | `scripts/build-ios.sh simulator debug` (unchanged; `SC_CONTACT_PROVIDER=1` as today) |
| `<id>` | `SC_BRAND=<id> scripts/build-android.sh development debug` | `SC_BRAND=<id> scripts/build-ios.sh simulator debug` |
| `<id>`, release | `… release` exits 4 (owner signing), as today | `… release` exits 4, as today |

### 3.10 Guards
1. **No brand ships another brand's ids, icons or name.** The validator's uniqueness rules (section 3.2), and after
   each build an artifact check (`scripts/brand/check-artifact.py`): the APK's package, label, `BuildConfig` brand
   fields and overlay strings (`aapt2 dump`), or the `.app`'s `Info.plist`, entitlements and string tables, equal the
   brand file, and no identity value of any other brand (ids, App Group, name, UUIDs, family id, domain) appears in
   them. Code-namespace strings (I3, I10, I11) are excluded by design; they are the same in every brand.
2. **Release-clean per brand.** `scripts/mac/check-release-clean.sh` honours `SC_BRAND`; its forbidden and control
   lists are unchanged.
3. **The default is today.** Validator check 4; no existing script, test or vector changes; `check-dev-ui-contract.py`
   stays green because no hashed file is edited.
4. **Lab isolation.** `lab` variants exist only for the default brand; `scripts/check-lab-isolation.sh` is unchanged.
5. **Nothing leaves.** No upload, signing or store action in any script; releases still exit 4.

### 3.11 CI and the mutation smoke
- CI (public repository, standard runners are free; `docs/CI.md`): the host job adds
  `python3 -I scripts/brand/validate.py --all`, `--self-test`, and `python3 -I scripts/brand/strings.py --self-test`
  (seconds). It still builds only the default brand. A full build of another brand is done on the Mac or by a manual
  (`workflow_dispatch`) run when the owner asks; it is not on every push.
- Mutation smoke: a `brand_suite` (the validator and strings self-tests) with planted bugs, for example: BV1 drop the
  cross-brand application-id check; BV2 let a store-eligible brand use `com.example.`; BV3 skip the `.dev`/`.lab`
  suffix collision; BV4 skip UUID uniqueness; BV5 skip family consistency; BV6 contrast threshold 4.5 → 3.0; BV7 skip
  icon uniqueness; BV8 skip "placeholder equals today"; BV9 skip name containment; BS1 leave one table unsubstituted;
  BS2 disable the inflection refusal; BC1 artifact check ignores the display name. Protocol entries run in the existing
  Kotlin and Swift suites: BP1 no binding for a non-default family; BP2 a binding for the default family (the vector
  freshness check fails); BP3 `OTHER_BRAND` reported as `BAD_PREFIX`; BP4 the length byte dropped. Each entry is
  written with its code step (section 5.3).

## 4. Store and legal limits

### 4.1 Apple (App Review Guidelines, last updated 2026-10-16 [C])
- **4.3 Spam (a):** "Don't create multiple Bundle IDs of the same app (for example, submitting a separate map app for
  every city in the world instead of a single worldwide map that allows users to search any city). This practice
  results in unnecessary apps, which makes it hard for users to find the apps they want. If your app has different
  versions for specific locations, sports teams, universities, etc., consider submitting a single app and providing the
  variations using in-app purchase."
- **4.3 (b):** "Don't submit apps that are indistinguishable from what's already widely available. Opportunistically
  creating variants of existing app categories or popular apps degrades App Store discovery, reduces overall app
  quality, and harms both users and developers."
- **4.2.6:** "Apps created from a commercialized template or app generation service will be rejected unless they are
  submitted directly by the provider of the app's content. These services should not submit apps on behalf of their
  clients and should offer tools that let their clients create customized, innovative apps that provide unique
  customer experiences. Another acceptable option for template providers is to create a single binary to host all
  client content in an aggregated or "picker" model…"
- **4.1 (a) Copycats:** "Don't simply copy the latest popular app on the App Store, or make some minor changes to another
  app's name or UI and pass it off as your own."
- **5.2.1:** "…don't include misleading, false, or copycat representations, names, or metadata in your app bundle or
  developer name. Apps should be submitted by the person or legal entity that owns or has licensed the intellectual
  property and other relevant rights."
- **5.1.1 (ix):** "Apps that provide services in highly regulated fields (…) or that require sensitive user information
  should be submitted by a legal entity that provides the services, and not by an individual developer." Whether App
  Review counts SMS and call control as "sensitive user information" is its call [I]; plan for an organization account.
- **2.3.7:** "Choose a unique app name… App names must be limited to 30 characters." **5.6:** "Repeated manipulative or
  misleading behavior or other fraudulent conduct will lead to your removal from the Apple Developer Program."
- **App Store Connect:** Bundle ID: "You can't change this property after you upload a build"; Name: 2 to 30
  characters, localized per App Store localization. "You can use an app name for one app per localization"; if another
  developer uses the name, a claim is possible for someone who has trademark rights to it.
- **Enrolment as an organization:** a legal entity ("We do not accept DBAs, fictitious business names, trade names, or
  branches"), a D-U-N-S Number, a public website on a domain associated with the organization, the enroller's legal
  authority; the organization's name "will be displayed as the seller name"; 99 USD per membership year.

### 4.2 Google Play
- **Spam policy, Repetitive Content:** "We don't allow apps that merely provide the same experience as other apps
  already on Google Play. Apps should provide value to users through the creation of unique content or services."
  Examples of common violations: "Copying content from other apps without adding any original content or value." and
  "Creating multiple apps with highly similar functionality, content, and user experience. If these apps are each small
  in content volume, developers should consider creating a single app that aggregates all the content."
- **Enforcement:** "Repeated or serious violations (…) of these policies or the Developer Distribution Agreement (DDA)
  will result in termination of individual or related Google Play Developer accounts." On termination, "any related
  Google Play developer accounts will also be permanently suspended", and new accounts "will be terminated without a
  refund of the developer registration fee". How Google relates accounts is not published [U].
- **Accounts:** an organization account needs a D-U-N-S number ("mandatory requirement to verify your organization's
  identity"); personal accounts created after 2023-11-13 "must run a closed test for their app with a minimum of 12
  testers who have been opted in continuously for at least 14 days" before production.
- **Application id:** never change it after publishing; Play treats a new id as "a completely different app".
- **Store listing:** the title, short and full description can be given per language.
- **SMS and call-log permissions:** each app needs its own Permissions Declaration (register S12); approval is UNKNOWN.

### 4.3 Android outside Play (developer verification)
- Since 2026-09-30, apps installed from participating stores in Brazil, Indonesia, Singapore and Thailand on certified
  devices must come from verified developers; "Verification capability will be expanded globally for all apps on
  certified Android devices in 2027." Sideloading and other stores are not enforced yet. A package name already in use
  may need review, and "that package name may also be used by other developers". The FAQ also says the checks "won't
  run on certified Android devices physically located in comprehensively sanctioned countries" (which countries is not
  listed on the page [U]). ADB installs are not affected.
- Cafe Bazaar, Myket, direct APK: **UNKNOWN** (not researched; STORE_MATRIX).

### 4.4 What this means for the owner
1. **Several near-identical brands from the owner's one account are likely to be refused**, on both stores, and on Play
   they put the account, and accounts Google relates to it, at risk [I from 4.3(a), Repetitive Content, Enforcement].
2. **A brand for another company** (for example a reseller or partner with its own name) should be published by that
   company from its own Apple and Google organization accounts, with its own signing identity, privacy policy, support
   and admin panel, under a licence from the owner for the code and the brand (a legal matter for the owner's lawyer)
   (4.2.6, 5.2.1, 5.1.1(ix)) [I]. The owner does not submit it
   for them. Even then App Review or Play may judge a copy of an app already in the store as spam (4.3(b), Repetitive
   Content); no source promises approval [I].
3. **If every brand is the owner's own**, the store-safe choice is one app per platform and store, with localized store
   names where a market needs another name (option D) [I]. More apps need a real difference in what they offer.
4. Every brand is separate work for the owner: accounts, signing, names, icons, texts, privacy policy, domain, panel.

### 4.5 What each new brand needs from the owner (or the brand's owner)

| Item | Detail | Source |
|---|---|---|
| Name | 2–30 characters, own artwork and words, never another app's; a trademark and name check in each market (by the owner or a lawyer; the stores do not do it) | 2.3.7, 4.1, 5.2.1 [C]; check [I] |
| Apple Developer account | organization (legal entity, D-U-N-S, public website on its own domain, signing authority), 99 USD per year; its team, signing certificates and profiles | enrolment page [C] |
| Apple ids | app id for the app, app id for the Contacts extension (D22), the App Group; we derive them in `brand.json`, the owner registers them | project-contacts.yml [R] |
| Google Play account | organization with D-U-N-S (or personal, with the 12-tester, 14-day closed test); registration fee | Play help [C] |
| Android signing | the app's own upload and app-signing keys (Play App Signing), never shared between brands; package registration for developer verification | [C], [I] |
| Play declarations | Permissions Declaration for SMS and call log; data safety; each per app | S12 [R] |
| Privacy policy and support | a public privacy-policy URL naming the brand's legal entity; a support URL or email | [I] |
| Admin panel | a domain, DNS, a server, a mail sender domain; one deployment per brand (D24 owner actions) | ADR-0012 [R] |
| Store text | title and descriptions in each store language; only D34's four languages (Persian is not an App Store localization: `docs/research/STORE-LANGUAGE-VARIANTS.md`); native review per language (only Persian is accepted today, D28) | D28, D34 [R] |
| Icons and screenshots | Android adaptive icon (foreground, background, monochrome), iOS 1024 px icon, optional CallKit glyph; screenshots made by hand from the brand's build | D28 [R] |
| Link family | none: we generate the family id and UUIDs; the owner only decides whether brands may pair across (Q4) | section 2 |

## 5. Options and recommendation

### 5.1 Options

| Option | What | For | Against |
|---|---|---|---|
| **A. Brand definitions chosen at build time** | `brands/<id>/`, validator, `-Pbrand` and `SC_BRAND`, link families | One codebase; default unchanged; each brand checked; fixes reach every brand at once | Build plumbing in both platforms; protocol addition for families |
| B. A Gradle flavour dimension per brand (iOS: one XcodeGen config per brand) | every brand is a flavour, `src/<brand>/res` overlays | Android Studio shows brands; standard overlay | Renames every variant and task (`developmentDebug` → `<brand>DevelopmentDebug`), breaking CI, scripts and the mutation smoke; variants multiply [C]; every brand's ids in one build file |
| C. A fork (branch or repository) per brand | copy and rename | Simple at first | Every fix and security update merged N times; forks drift; D29 asks for no fork |
| D. One app per platform, names per market | one binary; store names localized per language | Matches 4.3(a) and Repetitive Content; one account, one review | Same icon and same ids everywhere; not separate brands for separate companies |

### 5.2 Recommendation (PROPOSED)
Option A for the code, with the store rule of section 4.4: a brand that belongs to another company is published from
that company's accounts; brands that are all the owner's own are better served by option D unless they really differ.
The placeholder stays the default brand forever, for development, CI and device runs, never store-eligible. Each brand
is its own link family unless the owner decides otherwise (Q4).

### 5.3 Migration plan (later; each step a separate branch and merge, with its tests and mutation entries)
- **S1 Brand files and validator.** `brands/placeholder/brand.json` equal to today; `scripts/brand/validate.py` with
  fixtures; CI host step; entries BV1–BV9. No build file changes. Test: the validator passes on `main` and fails on each
  bad fixture. As built: section 5.5.
- **S2 Protocol families.** `constants.json` `brand` block and `OTHER_BRAND`; PAIRING.md, LINK.md, FRAMING.md (channel
  prologue length); generators with a fictional fixture family; `--check` shows every default vector byte-identical;
  `LinkIdentity` in Kotlin and Swift with defaults from `constants.json`; parity and differential tests; entries
  BP1–BP4.
- **S3 Android brand build.** `-Pbrand`, `applicationId`, `BuildConfig` fields, lab disabled, overlay stamp;
  `scripts/brand/strings.py` (Android) with `--self-test`; `SC_BRAND` in `build-android.sh`; a JVM test that the
  default `BuildConfig` identity equals `constants.json`; entries BS1, BS2 and an `app_suite`-style entry (BLOCKED
  without the Android SDK, as today).
- **S4 iOS brand build.** Generated spec, Info.plist keys, the App Group lookup, string tables, `build-ios.sh` checks;
  Linux tests for the key reader; one simulator build of a fixture brand on the Mac recorded in TEST_RESULTS.
- **S5 Artifact check.** `scripts/brand/check-artifact.py` with synthetic APK and `.app` fixtures; `SC_BRAND` in
  `check-release-clean.sh`; CI runs it on the default brand as the positive control; entry BC1.
- **S6 Icons and colours** (after the UI merge, D28). Icon overlays, the CallKit glyph key, the palette indirection
  and per-palette token tests; `check-dev-ui-contract.py` green.
- **S7 Store text and admin deployment files.** Store text files validated; an admin environment template per brand;
  deploying stays the owner's.
- **S8 Device-run scripts.** `SC_BRAND` sets `PKG`, `ACT`, `APP` and the iOS filter's bundle id (default: today's
  values); `zsh-self-test.zsh` extended. Only when a real brand needs device runs.
- **S9 First real brand (D01).** `brands/<id>/` with the owner's answers; built with the commands of 3.9; installed and
  signed by the owner; paired again by QR on the test phones.

### 5.4 The owner's fallback: one app, several website names (D32)
If a second app is refused (section 4.4), the owner keeps one app per platform (option D) and gives only the website a
different name and domain per brand; every site sends its customers to the same store listing. Consequences [I]:
- The app has one account address (`simcompanion.accountBaseUrl`), so the websites must share one account service:
  either one panel answering on several domains with a name per domain (host-based branding: a new ADR, ADR-0012 is
  single-tenant), or several marketing sites that link to one panel. Accounts, resellers and codes then cross the
  website names.
- The app's store name stays one per language (section 4.1, B3); a website name that differs from the app's name must
  not make the store listing misleading (store text says which app the customer installs).
- Nothing of this is built now; it is designed when the owner asks for a second website name.

### 5.5 S1 notes (branch `claude/brand-s1`)
- **Built (IMPLEMENTED; host checks AUTOMATED_TEST_VERIFIED, nothing built for a device):**
  `brands/placeholder/brand.json`, `brands/README.md`, `scripts/brand/validate.py` (`--all`, `--brand`, `--self-test`),
  the synthetic fixtures under `tests/fixtures/brands/` (a base world and one bad brand per rule), the CI host step
  (`--all`, `--self-test`) and the mutation smoke's `brand_suite` with BV1–BV5 and BV7–BV33 (BV6, the contrast
  threshold, stays reserved for S6). Commits 54f88ab8, bd224bf1, 8ddbf071 (from main ab193910).
- **Brought up to main (2026-12-07).** `git merge origin/main` (64308dca, 222 commits: D34, D35 icons, D36 name, D37
  Material shell, NF-3, the admin panel) as 86bcb55f, no rebase. Two conflicts, both sides kept:
  `.github/workflows/ci.yml` (header comment only: main's text plus the brand validator sentence; main's admin path
  filters and jobs unchanged, the brand step stays in the host job) and `scripts/mutation-smoke.sh` (main's NF-3 entries
  NB1–NB72 and the BV entries together, no id twice, 1115 entries; `brand_suite` added to main's baseline list). main
  moved on while the checks ran: a second `git merge origin/main` (de0de8bf: NF-3 in the shell, D38 item 3) as e9dbf74b
  had no conflicts (git merged `scripts/mutation-smoke.sh`: 1141 entries, no id twice, `brand_suite` still in the
  baseline list).
- **The name 2Tell (D36), 728730b6.** main shows the plain name in every build: `CFBundleDisplayName` `2Tell` in
  `project.yml` and `project-contacts.yml`, Android `app_name` `2Tell` in `values/` and `values-fa/` (no "(dev)" or
  "(توسعه)" suffix; `values-ar` and `values-tr` have no `strings.xml`), the lab activity `2Tell Lab`. The validator
  follows: `APP_NAME = "{}"` replaces `DEV_NAME`/`DEV_NAME_FA`, the lab rule `<name> Lab` is unchanged, and the
  placeholder's `name` is `2Tell`. No app file was changed. Fixtures: the base world shows `Fixture Default`; the drift
  cases now carry the old suffixes (`drift-display-name` "(dev)", `drift-android-name` "(توسعه)"). New mutants: BV31
  (the old "<name> (dev)" rule back), BV32 (the Persian app name not compared), BV33 (`project.yml`'s display name not
  compared). The store languages were already D34's four.
- **Results on 5efab613 (the first merge with the name change):** `python3 -I scripts/brand/validate.py --all` exit 0
  (`placeholder equals today: 18 values compared in 10 files`, `ok placeholder: '2Tell', android
  com.example.simcompanion.gateway, ios com.example.simcompanion.companion, family default (SCPB:), not store-eligible`,
  `result: ok (exit 0; 0 issues)`); `--self-test` exit 0 (`self-test: 77 fixture cases, 92 runs, 42 codes covered by a
  failing fixture: ok`); `bash scripts/test-ui.sh` exit 0 (`dev-ui contract: OK (25 hashed files, …, mutation targets of
  scripts/mutation-smoke.sh)`, `check-l10n: android: OK (4 languages, …)`, `check-l10n: ios: OK (4 languages, …)`,
  `shell UI: 84 files, 0 findings`). Targeted mutation smoke from a clean clone at 5efab613 (`git clone`, never in a
  working checkout): every entry whose file is in `git diff --name-only origin/main...HEAD` (32 of 1118, all
  `scripts/brand/validate.py`: BV1–BV5, BV7–BV33), with a copy of the script that skips the other 1086 ids
  (`SKIP_IDS_FILE`, one inserted line), `ANDROID_HOME=… nice -n 10 bash … --json …`, 22:04Z to 22:14Z: baseline all 27
  suites `pass` (`brand_suite` included); 32 of 32 `caught=true reverted=true`; `main working tree unchanged: true`;
  exit 0. **Again on e9dbf74b (the second merge; the commits after it add documentation only):** `validate.py --all`
  exit 0 (the same 18 values in 10 files, `result: ok (exit 0; 0 issues)`), `--self-test` exit 0 (77 cases, 92 runs, 42
  codes: ok), `bash scripts/test-ui.sh` exit 0 (`check-l10n: ios: OK (4 languages, 364 strings and 8 plural entries in
  the English source, 372 ShellKey cases)`, `shell UI: 85 files, 0 findings`); the targeted mutation smoke from a new
  clean clone at e9dbf74b, 32 of 1141 entries (the same BV ids; 1109 skipped), 22:15Z to 22:24Z: baseline all 27 suites
  `pass`; 32 of 32 `caught=true reverted=true`; `main working tree unchanged: true`; exit 0.
- **Not covered by S1:** the shell's own name entries (`strings_shell.xml` `shell_app_name`, `Shell.strings` `app.name`,
  both `2Tell`) are not compared with the brand file; they belong to the strings engine of S3/S4.

## 6. Questions for the owner
- **Q1 (D01).** The first real brand: its name (2–30 characters), and may we derive its ids from a domain you own
  (Android `applicationId`, iOS bundle id)? Is it the working name "2Tell" (D24)?
- **Q2.** Who owns each future brand: you (your company) or other companies (resellers, partners)? This decides option
  A from their accounts or option D from yours.
- **Q3.** Whose Apple and Google developer accounts publish each brand, as organizations or individuals?
- **Q4.** May brands pair with each other (one link family) or not (recommended: not)?
- **Q5.** One admin panel per brand (recommended), or one shared panel for all brands (a new ADR)?
- **Q6.** May a brand change colours, or only its name and icon?
- **Q7.** Do you accept that the placeholder stays the development default forever and is never published?
- **Q8.** Do you accept that moving your test phones to the first real brand means pairing them again (no customer is
  affected today)?

## Consequences
- Until the owner answers, nothing changes; D01 stays OPEN and the placeholder ids stay everywhere.
- Once accepted, S1–S9 add brand plumbing without changing the default build; the protocol gains an optional family
  binding whose default is today's bytes.
- The real limit on "many apps" is store policy, not code: the owner needs accounts, signing, names, privacy policies,
  domains and panels per brand, and a reason for each brand to exist that a reviewer accepts.

## 7. Sources (fetched 2026-12-07 unless stated)

| Id | Source | Used for |
|---|---|---|
| B1 | Apple, App Review Guidelines, https://developer.apple.com/app-store/review/guidelines/ (page says "Last Updated: October 16, 2026") | 2.3.7, 4.1(a), 4.2.6, 4.3(a)(b), 5.1.1(ix), 5.2.1, 5.6 |
| B2 | Apple, App Store Connect Help, App information, https://developer.apple.com/help/app-store-connect/reference/app-information/app-information | Bundle ID cannot change after a build upload; Name 2–30 characters, localized |
| B3 | Apple, App Store Connect Help, Add a new app, https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app | One app name per localization in an account; trademark claims |
| B4 | Apple, Enrollment, https://developer.apple.com/programs/enroll/ | Organization requirements, seller name, 99 USD per year |
| B5 | Apple, App Store Connect Help, Overview of app transfer, https://developer.apple.com/help/app-store-connect/transfer-an-app/overview-of-app-transfer | Keychain after a transfer; App Groups re-registered |
| B6 | Apple, Sharing access to keychain items among a collection of apps, https://developer.apple.com/tutorials/data/documentation/security/sharing-access-to-keychain-items-among-a-collection-of-apps.json | Access groups, default group = app ID, App Groups as Keychain groups |
| B7 | Apple, `scanForPeripherals(withServices:options:)`, https://developer.apple.com/tutorials/data/documentation/corebluetooth/cbcentralmanager/scanforperipherals(withservices:options:).json | Background scanning needs service UUIDs |
| B8 | Google, Play Console Help, Spam, https://support.google.com/googleplay/android-developer/answer/9899034 (downloaded with curl) | Repetitive Content |
| B9 | Google, Play Console Help, Enforcement Process, https://support.google.com/googleplay/android-developer/answer/9899234 (curl) | Related accounts |
| B10 | Google, Play Console Help, Understanding Google Play developer account terminations, https://support.google.com/googleplay/android-developer/answer/2491922 (curl) | Related accounts, new accounts terminated |
| B11 | Google, Play Console Help, Choose a developer account type, https://support.google.com/googleplay/android-developer/answer/13634885 (curl) | D-U-N-S for organizations |
| B12 | Google, Play Console Help, Required information to create a Play Console developer account, https://support.google.com/googleplay/android-developer/answer/13628312 (curl) | Account information |
| B13 | Google, Play Console Help, App testing requirements for new personal developer accounts, https://support.google.com/googleplay/android-developer/answer/14151465 (curl) | 12 testers, 14 days |
| B14 | Google, Play Console Help, Translate and localize your app, https://support.google.com/googleplay/android-developer/answer/9844778 (curl) | Title and descriptions per language |
| B15 | Android Developers, Configure the app module, https://developer.android.com/build/configure-app-module | Application id rules and permanence; namespace independent |
| B16 | Android Developers, Configure build variants, https://developer.android.com/build/build-variants | Source-set priority; equal-priority duplicates are errors; variant count |
| B17 | Android Developers, Android developer verification, https://developer.android.com/developer-verification and FAQ https://developer.android.com/developer-verification/guides/faq | Timeline, package registration, sanctioned countries, ADB, "$25" Play fee mention |
| B18 | Android Developers, Android Keystore system, https://developer.android.com/privacy-and-security/keystore | Keys only the app can access |
| B19 | XcodeGen, ProjectSpec.md, https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md | Environment variables, `include` merging, `configFiles` |
| B20 | Noise Protocol Framework revision 34 (2018-07-11), section 6 "Prologue", https://raw.githubusercontent.com/noiseprotocol/noise_spec/master/noise.md (noiseprotocol.org did not resolve from this session) | Prologue mismatch fails the handshake |
| S12 | Register entry `docs/SOURCES.md` S12 (fetched 2026-12-03) | Play SMS and call-log declaration |

Not fetched: Apple's App transfer criteria page (only the overview), Google Play's Impersonation policy, Cafe Bazaar and
Myket policies. Repository facts are from `main` fe4bd23 and the branches named in the header.
