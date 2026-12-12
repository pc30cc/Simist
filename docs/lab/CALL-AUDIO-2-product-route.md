# CALL-AUDIO-2 — product call-audio route (self-ADB, iTell-style)

- **Status:** DOCUMENTED (design), 2026-12-08. Written for **D39** (owner decision: adopt the iTell-style call-audio
  route in the product). This is the S1 design of workstream **WS-SELFADB**. It specifies what we build; it decides no
  device result. Nothing here is DEVICE_VERIFIED, and nothing here passes G2-MEDIA.
- **Builds on:** `docs/lab/LAB-001-debugging-assisted-call-audio.md` (H1 PASS, H2/H4 PASS feasibility 2026-12-08,
  TR #269), `docs/adr/ADR-0011-commercial-call-audio-route.md` (Revision 1, which moves R9 from lab-only to the
  product route), and the 2026-12-08 iTell analysis note under D39 in `docs/DECISIONS.md`.
- **Does not change:** our LK1 pairing and Noise crypto (unchanged); spec §08 (no call audio on any server); the
  LAB-001 test tooling (stays **USB adb only** — this document is about the **shipped app**, not the lab); G2-MEDIA
  (still BLOCKED; spec §19 three-device procedure still governs any "call audio works" product claim); spec §03
  exclusions except where D39 changes scope; CLAUDE.md rules.

## 1. What this route is, in one paragraph

The gateway app (the Android SIM phone) brings a live cellular call's two audio directions to and from the companion
(the user's iPhone) over the **existing authenticated LK1 link**. The capture of the far party's voice (P1, downlink)
and the injection of the iPhone user's voice (P3, uplink) are done by a **shell-uid helper process**, which holds the
call-audio permissions that LAB-001 H1 proved the shell uid already has on the gateway phone. The gateway app's **own
manifest holds no call-audio permission** — exactly as iTell's SIM-phone app does. The helper is started by the app
over **on-device Wireless debugging (adb)**, which the **user turns on and pairs**, guided by the app, on **their own**
phone. Nothing is flipped in code; nothing leaves the device's local link.

## 2. The honest limits we build and state (D21, D39)

Every one of these is a build requirement, shown in the UI and the help text, not a footnote:

1. The call's audio only works **while the helper is actually serving**. The home card reads "active" only then; at any
   other time it shows a real state (see §7), never a hopeful one.
2. **The user enables it.** The app opens the Developer-options / Wireless-debugging settings page and guides the user;
   the user turns Wireless debugging on and pairs. The app **never** sets the switch itself.
3. It relays the call between the **user's own two phones** over the local authenticated link. **No call audio is ever
   stored**, and none is ever sent to a server (spec §08).
4. It is **not every phone.** Whether capture/injection work depends on the phone's OEM audio HAL and Android version;
   on a phone where it does not work the app shows "not supported on this phone" (see §7), not a silent failure.
5. **Recording the far party is a legal question** that depends on the country and on consent; the onboarding states
   this plainly, and it is an owner + counsel matter (ADR-0011 owner decision 8), not something this design resolves.
6. This is **not** a passed media gate. G2-MEDIA needs the spec §19 three-device procedure; this document makes R9 a
   product route, and nothing more.

## 3. Architecture

```
  far party  ──cellular──▶  [gateway modem / telephony]
                                  │  downlink PCM (P1)      ▲ uplink PCM (P3)
                                  ▼                         │
                        ┌───────────────────────────────────────────┐
   shell uid (2000) ───▶│  product helper  (app_process, nice-name)  │  holds CALL_AUDIO_INTERCEPTION /
                        │  capture + inject engine (from labhelper)   │  CAPTURE_AUDIO_OUTPUT; app does NOT
                        └───────────────────────────────────────────┘
                                  │  local socket (PCM frames, control)   ← on-device only
                                  ▼
                        ┌───────────────────────────────────────────┐
   app uid ───────────▶│  gateway app: Opus encode/decode, MediaSendQueue,  │  no call-audio permission in its
                        │  CallAudioEngine, helper lifecycle service        │  own manifest (iTell parity)
                        └───────────────────────────────────────────┘
                                  │  LK1 MEDIA channel (authenticated, Noise)  ← existing link, unchanged
                                  ▼
                              [companion iPhone: decode, AudioTrack/CallKit audio session]
```

The app reaches the helper **only** through on-device adb, which the app sets up like this (mirrors iTell's
SIM-phone app, our own code):

1. **Enablement** — guide the user to Developer options + Wireless debugging (never silent).
2. **Pairing** — discover the adbd pairing service over **mDNS** (`NsdManager`, `_adb-tls-pairing._tcp`), complete the
   TLS pairing with `adb pairing_auth aes-128-gcm` using a pairing **code/QR**, and store our adb key.
3. **Connect** — open the adbd TLS connect port on **localhost / this device only**, prove we reached the right adbd
   ("adb proof"), and start the helper with `app_process` (CLASSPATH = our helper, a product nice-name).
4. **Serve** — the helper streams PCM frames to/from the app over a **local socket**; the app does Opus and relays over
   the LK1 MEDIA channel, which already carries media to the companion.

## 4. Components (each host-testable part named)

| # | Component | Package (proposed) | Host-testable now | Device only |
|---|---|---|---|---|
| 1 | Enablement guide (opens Settings, reads debugging state) | `gateway/selfadb/enable` | the state machine + copy; the intent builder | the Settings deep link actually opening |
| 2 | mDNS pairing discovery | `gateway/selfadb/discover` | parse `_adb-tls-pairing._tcp` records (pure) | `NsdManager` resolve |
| 3 | ADB pairing client (`aes-128-gcm`) | `gateway/selfadb/pair` | the pairing message codec + SPAKE2/TLS framing vs a local reference | the real pairing to adbd |
| 4 | ADB connect client + "adb proof" | `gateway/selfadb/client` | the adb message framing, CNXN/OPEN/WRTE/OKAY | the live adbd TLS session |
| 5 | Product helper (capture + inject) | `labhelper` → `prodhelper` | the engine logic reuses LAB-001 (`CallAudio`, `ToneDetector`, `Frames`) | capture/inject in a live call |
| 6 | Helper lifecycle + reconnect service | `gateway/selfadb/service` | the lifecycle state machine; death/reconnect/reboot transitions | adbd death, reboot, Wi-Fi loss |
| 7 | Honest status model | `gateway/selfadb/model` | the state machine → the home card (see §7) | — |
| 8 | Flavour packaging + release-clean | `app/build.gradle.kts`, `scripts/check-release-clean.sh` | the whole thing (build + the check) | — |

**S2 placement (2026-12-08):** components 2–4's protocol code is the pure-JVM module `apps/android/selfadb`
(`com.example.simcompanion.selfadb.{crypto,pair,key,tls,client}`), tested on any host and against the real adb;
only the thin Android adapters (NsdManager discovery, the Conscrypt exporter lambda for `SslSocketPairingChannel`,
key storage) live in `:app` under `gateway/selfadb/…`, added with the product flavour in S5.

**S5 placement (host, 2026-12-09):** component 1's host part (the enablement state machine, its Settings-intent targets
and the iTell-style checklist) is `:selfadb` `enable/EnableGuide` (pure JVM); component 4's "adb proof" is
`client/AdbConnectProof` (connect-port trust-on-first-use then a pin); component 7's capability verdict is
`service/CallAudioCapability` + `CapabilityProbe` and the card is `service/CallAudioCard`. Only the thin Android
adapters (building the real Intent, reading `Settings.Global`, Keystore-wrapped pin storage) wait for the `:app`
product flavour.

The product helper is a **rename and hardening** of the existing `apps/android/labhelper` (`HelperMain`, `CallAudio`,
`ToneDetector`, `Frames`, `HelperAuth`, `PeerUid`, `CaptureBacklogGuard`). The lab keeps its copy and its USB-only
entry point; the product gets its own entry point, its own nice-name, and a framed PCM/control protocol to the app (the
lab helper's `probe`/`selftest` commands are **not** shipped).

## 5. Security and privacy — the constraints from ADR-0011, now as requirements

ADR-0011's R9 "forbidden" list was written when R9 was lab-only. D39 moves R9 into the product, so these become
**product requirements** (what the build must do), not prohibitions:

- **First enablement is always the user's**, guided, never programmatic. (Was: "turning on debugging programmatically"
  — still forbidden to do it *in code without the user*; allowed and required to *guide the user to do it*.)
- **The adb endpoint stays local.** localhost / this-device only; never exposed to another host or the wider network.
- **No call audio is stored** anywhere, and **none goes to a server** (spec §08). Live relay between the user's own two
  phones only, over the authenticated Noise link.
- **Disclosure.** The onboarding, the Settings screen and the help/licences page state in plain language what turning on
  Wireless debugging means on the user's phone, and that it is a security-posture change on **their own** device.
- **Reboot re-enable** (`WRITE_SECURE_SETTINGS`, `settings put global adb_wifi_enabled`): **automatic, like iTell**
  (owner decision 2026-12-08, §9 item 1), **disclosed** in onboarding and help, and **reversible** from inside the app
  with a switch. The first enablement stays the user's. S3 applies the same rule, under the same switch, when Android
  itself turned Wireless debugging off because the phone left Wi-Fi (it does that on every network loss); when the
  **user** turns it off in Settings with Wi-Fi up, the app leaves it off (§12, `CallAudioLifecycle`). *Owner to confirm
  the Wi-Fi case (it is the reboot decision applied to the other system-caused "off").* **Device note (S7, §13,
  EV-SELFADB-PROBE-1):** on the gateway tested (SM-A185N, Android 17), `adb_wifi_enabled` was **not** cleared by a
  Wi-Fi drop *or* by a reboot — it stayed on through both. So on this phone the Wi-Fi-loss re-enable looks unnecessary
  and the reboot-re-enable is the setting surviving rather than the app turning it back on; but the app must still keep
  the re-enable for phones/builds that clear it, and after a reboot it can only run after the owner's first unlock (the
  app is not direct-boot aware). The re-enable code is kept and gated as before; it is simply a no-op where the setting
  persisted.
- **Supported-phone honesty.** The supported set is enumerated (spec §30); an unsupported phone gets a clear state.

### Still forbidden (unchanged from ADR-0011 and CLAUDE.md)

Exploits; root; disabling OS protections; exposing adb beyond the local device; accessibility or notification scraping
to capture audio; downloading helper or executable code from outside the store; keepalive tricks (silent audio, fake
calls, PushKit/`voip` without a real VoIP service); private iOS APIs; the USSD system-dialog automation; an
unauthenticated proxy; an APK self-updater (`REQUEST_INSTALL_PACKAGES`); SMS read/delete via a `WRITE_SMS` appop over
adb; any custom cryptographic handshake. Telling users to disable Play Protect: never.

## 6. Build flavour and packaging

- The capability ships in the **product** channel(s) the owner chooses (`direct` first; `googleplay` only once the Play
  SMS/Call-Log declaration and privacy policy are in place — §9). It is **not** in `development`, and **not** in `lab`
  (the lab keeps the USB-only test helper).
- `scripts/check-release-clean.sh` gains a rule so the self-ADB capability is present only in the chosen product
  variants and absent from any variant that must not carry it; `scripts/check-lab-isolation.sh` keeps lab/privileged
  code and `INTERNET` out of `development`/`release` as today. (S5 wires these; the exact variant map is an S5 task.)
- The gateway app's manifest still declares **no** call-audio permission; it declares `WRITE_SECURE_SETTINGS` only in
  the product flavour, and only if the reboot-re-enable option ships (§9).

**S5-a as built (2026-12-11, host; owner D40 + D42).** The variant map is now code:

- **Channels.** `apps/android/app/channels.properties` is the one list both the Gradle build and the checks read:
  `direct`, `googleplay`, `bazaar`, `myket`, each `=selfadb` (carries the route) or `=plain` (does not). All four are
  `selfadb` today, as the owner asked (D40). Each becomes a product flavour (`BuildConfig.PRODUCT=true`,
  `BuildConfig.CALL_AUDIO_SELFADB` = the flag, `versionNameSuffix -<channel>`), sharing the placeholder application id
  until D01 and the package/signing ADR (spec §25); release builds are unsigned (no signing identity exists). No
  billing SDK in any flavour (spec §07).
- **Dropping the route from one channel** is one line (`=plain`), or one build: `-Psc.selfadb.off=googleplay` (a comma
  list; unknown names fail the build). A `plain` channel gets the null `FlavorCallAudioPorts` from `src/productPlain`
  and no dependency on the route at all.
- **The route's code** sits in a new Android library `:callaudio` (manifest: `INTERNET`, `ACCESS_LOCAL_NETWORK`,
  `ACCESS_NETWORK_STATE`, `WRITE_SECURE_SETTINGS`; consumer R8 rules keep the helper's `main`). Only `selfadb` channels
  depend on it (`<channel>Implementation(project(":callaudio"))`), so its permissions merge into those manifests only.
  `development`, `lab` and every `plain` channel never see it. The S5-b adapters and the S5-c service go there.
- **The checks.** `scripts/check-lab-isolation.sh` (CI) builds `developmentDebug`, `developmentRelease`, every
  channel's release, `labDebug` and the first `selfadb` channel's debug build (old APKs removed first) and requires:
  *clean* variants (development + `plain` channels) — no lab, `:callaudio`, `:prodhelper` or `:selfadb` classes, none
  of `INTERNET` / `ACCESS_LOCAL_NETWORK` / `WRITE_SECURE_SETTINGS`, and none of those modules on the runtime classpath;
  *`selfadb`* channels — no lab classes, the helper's entry class present, `INTERNET` + `WRITE_SECURE_SETTINGS`
  declared, the three route modules on the classpath and `:labhelper` not; a debug build without R8 as the positive
  control (the route's packages and `app_process` are found, so the scan reads something); and a **toggle run** — the
  first `selfadb` channel rebuilt with `-Psc.selfadb.off=<it>` must pass every clean rule (that APK is then deleted).
  A classpath report that does not even list `:core` fails the check instead of passing it silently.
  `scripts/mac/check-release-clean.sh` (CI) now scans every channel's release build for BAT-1 tooling, not only
  `developmentRelease`.
- Done in S6 (below): the shell is the product channels' launcher and the development screens are out of them.

**S5-b as built (2026-12-11, host).** The route's Android adapters, in `:callaudio`
(`com.example.simcompanion.callaudio`), each behind a seam the host tests replace:

- **`AdbIdentityStore`** keeps the app's adb identity as **one sealed record** (through the same `RecordSealer` /
  `BlobStore` seams as the link keys, so the product wiring is a Keystore-wrapped file under `noBackupFilesDir`): the
  RSA-2048 private key (PKCS#8), a *paired* flag and the connect pin (the SHA-256 of adbd's TLS public key, from
  `AdbConnectProof`). An unreadable or tampered record is never used and never overwritten silently: connect reports
  "not paired", and pairing again replaces it. A key is stored *unpaired* before the pairing starts (adbd learns it
  during the pairing, so a crash in between must not lose it) and marked paired only after the pairing succeeds, for the
  same key; marking it paired clears any old pin, so the first connect after a new pairing records a fresh one.
- **`OwnAdbService` + `NsdAdbServiceFinder`** find this phone's own `_adb-tls-pairing._tcp` / `_adb-tls-connect._tcp`
  service: only an answer whose addresses include one of the phone's own interface addresses counts (another phone on
  the same Wi-Fi is never chosen), and only a valid port. API 34+ resolves through `registerServiceInfoCallback`, API 33
  through `resolveService`, one at a time. The connection itself always goes to `127.0.0.1` (ADR-0011: loopback only).
- **`SelfAdbClient`** is the route's adb front door over a `SelfAdbTransport` seam (the real one,
  `AndroidSelfAdbTransport`, is Conscrypt TLS on loopback with the RFC 5705 exporter; device-verified only, as in S7):
  `pair(code)` (six digits, else *bad code* without touching the network; *no pairing service*; *wrong code* from a
  decrypt failure; other failures by kind) and `connect()` (*not paired*, *no connect service*, *not authorised*,
  *proof mismatch*, or connected with the proof). A server key that differs from the recorded pin closes the connection
  and reports *proof mismatch* — whether the TLS layer refuses it (pinned trust) or the proof check does. `keyLabel`
  builds the key's visible name from the app label (printable ASCII, at most 48 characters), and
  `grantWriteSecureSettingsCommand` is the one `pm grant` the route sends (for the reboot re-enable, §9 item 2).
- **`PhoneSetup`** reads the switches `EnableGuide` needs from `Settings.Global` (`development_settings_enabled`,
  `adb_wifi_enabled`: `1` on, `0` off, anything else *unknown*, so an unreadable switch never skips a step) and opens
  a Settings page with a fallback to the main Settings screen (never a crash if a phone lacks the page).
- **Lifecycle:** a new event `SecureSettingsGranted` (the grant succeeded during setup), so the *first* system
  turn-off after setup can already be re-enabled, without waiting for the next app start.
- Not built in S5-b: the pairing code from a notification reply moves to S5-d (it is a screen concern); the service
  that runs all this is S5-c.

**S5-c as built (2026-12-11, host).** The route now runs, in `:callaudio`, with the app's port over it:

- **`CallAudioRuntime`** (pure JVM apart from its seams) feeds `CallAudioLifecycle` and carries out its effects
  through **`RouteOps`** (`AdbRouteOps` on the phone: connect with the paired key, `pm grant` WRITE_SECURE_SETTINGS
  over that connection when the user's automatic switch is on and the permission is missing, start the helper and wait
  for its HELLO; write `adb_wifi_enabled = 1` for a re-enable; pair; forget). Every model change happens on one loop
  thread; every blocking step on a worker. Each connect carries an attempt number: an outcome that arrives after the
  lifecycle moved on (a Disconnect, a new connect) is closed and never used (a grant it made still counts: it is true
  of the phone). An old session's late "link closed" report never touches the current session. ACTIVE still comes
  only from the helper's HELLO; the port (`startCall`) is offered only while ACTIVE; the route a call's helper
  confirms feeds the capability verdict (owner D41), and the card is `CallAudioCard.of`.
- **Pairing** runs one at a time through the runtime (PAIRING while it runs; refused while the route is stopped or the
  phone is unsupported); success connects at once, a wrong code leaves setup open.
- **`CallAudioRoute`** (Android) starts the runtime from the phone's facts and follows them: the Wireless debugging
  switch (a `Settings.Global` observer), Wi-Fi (a network callback that counts Wi-Fi without internet, since Wireless
  debugging needs only the LAN), the user's automatic switch (on by default, kept in private preferences) and the
  permission. **A phone restart is told apart from an app restart** by `Settings.Global.BOOT_COUNT` against the count
  kept when the route last reached ACTIVE (an unreadable count never counts as a restart): only after a phone restart
  does an "off" at start count as the system's, so the app never turns back on a switch the user turned off. The
  **capability outcome** (one-way or two-way, from a real call) is kept across restarts (`CapabilityProbe.restore`), so a
  phone that only ever carried one-way audio is not shown as two-way after an app restart; an unpair forgets it.
- **Who runs it.** The route runs while held: the gateway's link service holds it (through the flavour hook
  `CallAudioPortSource.attach`, a no-op in development and lab), and the setup screen will (S5-d); the last release
  ends the helper session and the observers. There is no second foreground service: the link service's
  `connectedDevice` service is what keeps the process alive while the iPhone is served.
- **The product port.** `src/productSelfadb` builds the one route of the process (adb key sealed by the Keystore under
  its own alias `sc_adbkey_wrap_v1`, in a no-backup file), offers `HelperMediaPort` (the app's `CallAudioPort` over the
  helper's call bridge) only while the helper serves, and tells the media controller only when a port appears or goes.
- On a product build since S6: the product manifest declares the link service, so the route is held there too.

**S5-d as built (2026-12-11, host).** The route's setup screens, in `src/productSelfadb` (`gateway/callaudio`), reached
from the shell through a main-side port (`CallAudioPortSource.setupUi` → `CallAudioSetupUi`: a Home/Welcome row and a
page), so app main still never depends on `:callaudio` and development, lab and `plain` channels keep their "Not yet"
row:

- **`CallAudioSetupPresenter`** (pure): the status of each `CallAudioCard` (Ready only for `Active`, i.e. the helper
  serves; one-way says one-way; after a restart says the system turned it off), the availability pill **"In testing"
  on every status** (G2-MEDIA is open, COPY-RULES section 11), the one next step from `EnableGuide` with the Settings
  page its button opens (About phone, Developer options), the checklist in words (done / now / to do, not colour
  alone), the words for each pairing answer, the code rule (exactly six digits; spaces and dashes ignored; anything
  else refused before the route sees it), and the re-enable note (it never promises what Android has not allowed yet).
- **`CallAudioPage`**: while setup is open, a short disclosure comes first (what the route is, that it stays on this
  phone, that only the person turns the switches on, that it appears under Paired devices) with a Continue button;
  then the status card (a polite live region), the checklist and the one step. At the pairing step the button first
  puts up the **pairing-code notification** and then opens Developer options, so the code can be typed into the
  notification's reply box over Settings (the pairing dialog closes if the person leaves Settings); with notifications
  off the page says so; a code box on the page serves split screen. Once paired: the "Turn back on automatically"
  switch, a Developer options button after a restart, and **Forget pairing** behind a confirmation. The page and the
  row hold the route (refcounted with the link service) only while they show, and re-read the switches on resume.
- **`CallAudioPairingNotice` + `CallAudioPairingReceiver`**: one notification (its own high-importance channel,
  private on the lock screen) with a `RemoteInput` reply whose mutable `PendingIntent` is explicit to the receiver;
  the receiver is **not exported**, declared only in the `selfadb` channels' manifest (on their debug and release
  source sets, leaving the channel's own manifest for S6). A reply that is not a code is answered at once without
  building the route; a code is paired through the route (held for the attempt) and the answer replaces the
  notification (a wrong code offers the reply box again; success says to open the app and goes when tapped).
- **Strings**: English and Persian (`strings_callaudio.xml`, 70 keys each, parity checked); the Persian is
  machine-drafted and needs native review; Arabic and Turkish fall back to English (follow-up). These files are outside
  `check-l10n.py`'s scope (main shell tables only); the shell-UI lint (`check-shell-ui.sh`) now covers these screens.
- On a product build since S6: the shell is the product channels' launcher, so this page is what a user of a
  `selfadb` channel reaches.

**S6 as built (2026-12-11, host; owner D42).** The shell is the app in every product channel, and the development
screens are out of them:

- **Manifest.** `src/product/AndroidManifest.xml` is the channel source set's own manifest (every product channel,
  debug and release): `ShellActivity` (not exported, portrait, the shell theme, the app's own task) and its exported
  alias `shell.ShellLauncher` as the only LAUNCHER (no "Developer" shortcut); `MainActivity` removed
  (`tools:node="remove"`): no intent reaches the development screens, their tabs or their launch extras in a product
  build; the paired link's `LinkTestService` (connectedDevice foreground service; the class name is historical, it runs
  the LK1 session) and `BootReceiver`, with `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_CONNECTED_DEVICE` and
  `RECEIVE_BOOT_COMPLETED`; the per-app language list. This also closes the product lint error of S5-a (the service
  `startForeground` called without a declaration).
- **Code.** `shellRuns(product, debug, flavor, linkTest)`: the shell runs in every product build and in development
  debug builds with the link test; it still finishes at once in lab and development release builds.
  `developmentScreensIntent` is null in a product build and `ShellFacts.developmentScreens` is false, so Settings has
  no Developer section. In a release build nothing reachable names `MainActivity`, and R8 drops the class.
- **Legal notices.** The licences asset (the repository's `THIRD_PARTY_NOTICES`) is packed wherever the shell runs:
  development debug and every product build.
- **Checks.** `ShellLauncherTest` asserts the product manifest (only launcher the alias, no MainActivity, no lab screen,
  the service and receiver), the shell's rule for every build kind, the languages and notices in product builds;
  `ShellPagesSemanticsTest` asserts Settings without a Developer section; the shell activity tests now run in the
  product channel too. `scripts/mac/check-release-clean.sh` reads each channel's release APK: the alias is the only
  LAUNCHER, neither `MainActivity` nor `LabActivity` is declared, and the dex holds no `MainActivity` class
  (developmentRelease, whose launcher is `MainActivity`, is the reader's positive control). CI runs
  `:app:lintDirectDebug` now.
- **Still as before (owner boundary, store prep).** The shell's "Development preview. Not the final design." note and
  the "development dial pad" wording stay in product builds: the final UI and store text are behind their gate (D21
  item 2, spec §07 Phase F), and they are true of these builds; replacing them is a store-prep item for the owner.
  The release APKs stay unsigned (no signing identity), on the placeholder application id (D01); nothing is installed
  or uploaded.
- **The Keystore on first use.** The product shell builds the call-audio route, and its Keystore sealer, while it
  draws Home on the main thread. `KeystoreSealer` used to open the Keystore when it was made; it now opens it on first
  use, so only the route's own thread reads the key (found when a shell test run alone failed with "AndroidKeyStore not
  found"; `KeystoreSealerTest`, mutation SA60). The link's trust store uses the same sealer and is unchanged otherwise.
- **Verified (host, TR #289).** App unit tests in development, direct and lab debug builds, lint with no error in
  development and direct, the release-clean and isolation checks, SA55–SA60 all caught. Not on a phone: S7.

## 7. Honest status states (the home "call audio" card)

A single state machine drives the card; every state has copy that tells the truth:

| State | When | Card reads (fa, to be finalised in COPY-RULES) |
|---|---|---|
| `NEEDS_SETUP` | Wireless debugging off, or not paired | "برای صدای تماس، اشکال‌زدایی بی‌سیم را روشن کنید" + guide |
| `PAIRING` | pairing in progress | "در حال اتصال روی همین گوشی…" |
| `CONNECTING` | paired, starting the helper | "در حال آماده‌سازی…" |
| `ACTIVE` | helper serving, audio path up | "صدای تماس فعال است" (only here) |
| `DEGRADED` | helper/link reconnecting | "اتصال موقتاً قطع شد، در حال تلاش دوباره" |
| `DISCONNECTED_AFTER_REBOOT` | adb off after a restart, re-enable needed | "بعد از روشن شدن گوشی باید دوباره فعال کنید" |
| `DOWNLINK_ONLY` | a real call opened downlink capture but no routed uplink (capability `DownlinkOnly`) | "صدای طرف مقابل شنیده می‌شود؛ هنوز نتوانستیم صدای شما را روی تماس بفرستیم" |
| `NOT_SUPPORTED` | the helper offered **no** capture route on this phone, or reported an unsupported Android version (capability `Unsupported`) | "این گوشی از صدای تماس پشتیبانی نمی‌کند" |

No state ever claims audio is flowing unless the helper confirms it is. **No phone is judged by its model (D41):** the
capability verdict is `Unknown` → `Offered` (helper connected, routes exposed, not yet confirmed on a call) →
`Working` / `DownlinkOnly` / `Unsupported`, decided only from what the helper offers and what actually opens in a real
call. "Supported" means a route opened on *this* phone, never that the model is on a list.

## 8. Testing plan

- **Host (now, every CI run):** the enablement state machine; the mDNS record parser; the pairing codec and the adb
  message framing against a local reference; the helper lifecycle/reconnect/reboot state machine; the status state
  machine; the flavour release-clean check. JVM / Robolectric, in `:app` and `:core`, plus `scripts/mutation-smoke.sh`
  entries for each new invariant.
- **Device (owner only, D19):** the full flow on the owner's phones — enable, pair on-device, start the helper, a live
  call with a consenting line, capture and injection judged by ear, reboot recovery, and a probe of what the phone
  supports. **Feasibility level** until, and only until, the G2-MEDIA three-device procedure (spec §19) is run on a
  fixed product configuration. A PASS on the owner's phone is **not** G2-MEDIA and **not** a sales claim.

## 9. Open owner decisions (carried to STATE / BACKLOG)

1. **Reboot re-enable: RESOLVED (owner, 2026-12-08) — automatic, like iTell.** After a reboot the app re-enables
   Wireless debugging itself via `WRITE_SECURE_SETTINGS` (which the user granted once, over adb, during setup) and
   reconnects, with a clear disclosure in onboarding/help and a switch to turn it off. The app still never performs the
   *first* enablement in code — the user does that. (The build keeps the off switch; the default is now "on/auto".)
2. **Distribution channel per brand: RESOLVED (owner, D40, 2026-12-09) — all three: `direct` APK, Google Play, and
   Cafe Bazaar/Myket.** The build must be packageable for each. **Honest risk, owner-boundary (not a code decision):**
   this self-ADB route guides the user to turn on Wireless debugging and uses `WRITE_SECURE_SETTINGS` + `app_process`
   as the shell user — a pattern **Google Play Developer Program Policy is very likely to reject** (device-/debug-abuse
   and the SMS/Call-Log sensitive-permissions review), with possible app or account removal. Google Play also needs the
   SMS/Call-Log **permissions declaration** + a **privacy policy** + the data-safety form. Cafe Bazaar / Myket policy
   for this pattern is **UNKNOWN** and must be checked before publishing there. So the capability presence is a
   per-channel build flag (component 8): shippable in all three as the owner asked, but easy to drop from a channel if
   that store's review requires it. The owner owns the submission and the policy consequences; the code does not decide
   this.
3. **Supported-phone list: RESOLVED (owner, D41, 2026-12-09) — no list.** The app must work out, automatically and per
   phone, whether call audio works, from what the helper offers (HELLO routes) and what actually opens in a real call
   (`Started`), never from an enumerated model allowlist. A phone is "supported" only once a route actually opened on
   *it*; the honest card states come from that live verdict (§7), not from a name. (Host model: `:selfadb`
   `service/CallAudioCapability` + `CapabilityProbe`.)
4. **Consent / recording law** per target market (owner + counsel; ADR-0011 owner decision 8).
5. **Final app IDs (D01):** still `com.example.simcompanion.*` placeholders until the owner decides.

## 10. Workstream steps (WS-SELFADB, maps to BACKLOG)

- **S1 — design.** This document + ADR-0011 Revision 1. *(this change)*
- **S2 — on-device pairing + ADB client**, host-tested (components 2–4 of §4). *Done on the host — §11.*
- **S3 — product helper + lifecycle service + reconnect across reboot** (components 5–6). *Done on the host — §12.*
- **S4 — audio path**: wire the helper's PCM frames into the existing Opus / `MediaSendQueue` / `CallAudioEngine` /
  LK1 MEDIA plumbing. *The bridge is done on the host (§12); the ten-line `CallAudioPort` adapter and the Android
  service that runs the lifecycle land with the product flavour in S5.*
- **S5 — onboarding flow** matching iTell's steps (enablement guide, QR/code pairing, SMS/call-log grants, honest
  states) + flavour packaging + the release-clean rule.
- **S6 — the product UI becomes the default** (D21 lift): the shell is the app, the debug/developer scaffolding is out
  of the shipping variants. *Done on the host — S6 as built, §6.*
- **S7 — device runs with the owner** (D19); then store-prep up to the owner-only boundary (§9 items 2–5).

## 11. S2 result (2026-12-08) — what is proven and what only the device can prove

**Built** (`apps/android/selfadb`, pure JVM, AUTOMATED_TEST_VERIFIED on the host):

- `crypto/Spake2` — BoringSSL's SPAKE2 (edwards25519, password-scalar hack on) ported to Kotlin over EdDSA-Java's
  ref10 arithmetic; `crypto/HkdfSha256`.
- `pair/` — `PairingSession` (client = Alice, server = Bob; exporter `"adb-label\0"`, 64 bytes, appended to the
  code), `PairingPacket` (6-byte header, 1..16384 payload), `PeerInfo` (8192 bytes), `PairingCipher` (HKDF →
  AES-128-GCM, little-endian counter nonces), `PairingQr` (`WIFI:T:ADB;S:…;P:…;;`, the format AOSP Settings
  `AdbQrCode` parses), `AdbMdns` service types.
- `key/` — `AdbPublicKey` (the 524-byte `android_pubkey` struct + `base64 label` line), `SelfSignedCertificate` (the
  AOSP `x509_generator` certificate, built with a small DER writer: Android has no public certificate builder).
- `tls/` — `AdbTls` (TLS 1.3 only, always present our one key, accept any adbd certificate or the connect-port one
  recorded on the first connect — `client/AdbConnectProof`, the "adb proof"),
  `SslSocketPairingChannel` (JSSE socket + injected exporter; on Android `SSLSockets.exportKeyingMaterial`).
- `client/` — `AdbMessage` (24-byte header codec), `AdbConnection`/`AdbStream` (CNXN → A_STLS → TLS → device CNXN;
  `exec:` streams with OKAY flow control; legacy AUTH refused as "not paired").

**Proven on the host:**

1. The real platform-tools `adb pair` (BoringSSL SPAKE2 as Alice) **paired with our pairing session** acting as adbd
   ("Successfully paired to 127.0.0.1:… [guid=adb-SCINTEROP-gw01]"); the key line it sent equals its `adbkey.pub`,
   and our encoder rebuilds that line from its private key file byte for byte; a wrong code fails on both sides.
2. The SPAKE2 vector pinned in `Spake2VectorTest` is reproduced by an **independent** Python implementation
   (`scripts/selfadb/spake2_reference.py --check`, plain integers, no shared code).
3. The real `adb connect` + `exec-out`/`shell` work against our test adbd (`FakeAdbd`: STLS, TLS 1.3 with client
   certificate, banner, streams) and an unknown key gets no device — and our `AdbConnection` passes the same flows
   against that fake (plus pinning, AUTH refusal, 300 KB through a `cat` stream).

**Only the device can prove (S7, with the owner):** that Conscrypt's `SSLSockets.exportKeyingMaterial` passes adb's
label with its trailing NUL unchanged; that the gateway reaches its own adbd pairing and connect ports on
`127.0.0.1` (or its own Wi-Fi address) and finds them with `NsdManager`; that Settings' "Pair device with QR code"
accepts our QR; whether adbd presents the **same** certificate on the pairing and connect ports (if yes, pinning it
is the "adb proof"; if not, the proof falls back to the paired-key check plus the local-only address); our client
against the real adbd (the fake is checked against the real adb host, not against adbd).

## 12. S3/S4 result (2026-12-08) — product helper, lifecycle, call bridge

**Design change from §4 (simpler and tighter): the helper has no socket.** The lab helper listens on 127.0.0.1 and
gates each connection by peer uid and a launch token. The product helper instead runs **on the app's own adb stream**:
the app opens `exec:export CLASSPATH='<base.apk>'; exec app_process / --nice-name=simcompanion-callaudio
…ProductHelperMain 1 2>/dev/null` over its paired TLS connection, and the helper speaks a framed protocol on its stdin
and stdout. Consequences: nothing on the phone listens for it (no port another app could reach, no token to leak); the
only way to talk to it is the adb session that only our paired key can open; when that stream closes (the app stops it,
the app dies, adbd or Wi-Fi goes) the helper reads end-of-file, releases the audio and exits — it never captures with
nobody listening. stderr goes to /dev/null because adbd merges it into stdout on a raw `exec:` stream.

**Built** (pure code in `apps/android/selfadb`, AUTOMATED_TEST_VERIFIED on the host; the Android part BUILD_VERIFIED):

- `helper/HelperWire` — frame = type u8 · length u32 BE · payload (≤ 64 KiB); fixed binary control records (HELLO with
  magic "SCAH", version, SDK, uid, pid and the routes on offer; START/STARTED/STOP/STOPPED; DOWN/UP 16-bit LE PCM;
  PING/PONG; BYE; FAULT). Strict decoding: an unknown type, a wrong length or an out-of-range value ends the session.
  Errors cross the wire as a kind (security, unsupported, no device…), never an exception message.
- `helper/HelperLaunch` — the one command the app ever asks adbd to run; every part is a constant except the APK path,
  which must be the installed `base.apk` under `/data/app/…` or `/mnt/expand/<uuid>/app/…`, closed character set, no
  `..`, single-quoted.
- `helper/HelperSession` — the helper side (HELLO, then START/STOP/UP/PING/BYE; one capture thread per START;
  STARTED says honestly which direction opened; all audio released whatever ends the session; refuses below Android 11
  with FAULT). `helper/HelperLink` — the app side: refuses anything whose first frame is not a valid HELLO from the
  shell uid at our version. `helper/HelperCallBridge` (S4) — one call's audio: tries the routes the helper offers,
  best first (interception API both ways on 13+, then the older routes), falls back route by route, and if no route
  opens injection it keeps the downlink and says injection is off; 20 ms frames re-chunked, each downlink frame paces
  one uplink frame (the lab's rule). This is the seam the product `CallAudioPort` adapter plugs into in S5.
- `service/CallAudioLifecycle` — the §7 card as a pure state machine with timers as effects: ACTIVE only on the
  helper's HELLO during a connect; backoff 1, 2, 4 … 60 s; a connect that hangs fails at 30 s; adbd forgetting our
  key → pairing record dropped, back to setup; NOT_SUPPORTED sticky. Re-enable only with the user's switch on, the
  WRITE_SECURE_SETTINGS grant, a pairing, and a system-caused "off" (restart, or Wi-Fi loss — told apart from the
  user's "off" by Wi-Fi, in either arrival order, with a 5 s grace); a re-enable that does not take effect in 20 s is
  not retried until the facts change.
- `apps/android/prodhelper` (Android library, not packed into any app variant yet) — `ProductHelperMain` (stdout kept
  for frames only; refuses any uid but shell, so never root), `AndroidHelperAudio` (the LAB-001 routes, H2–H4 measured;
  no probe/selftest), `ShellEnv` (the lab's shell context, logcat only).

**Proven on the host:** the app's adb client → test adbd `exec:` → the real `HelperSession` → synthetic audio, end to
end: HELLO checked, honest STARTED, 25 frames in order, uplink injected in order, PING/PONG, STOP, a second START,
and on close the helper exits and releases both directions; route fallback; injection-off fallback; no capture → the
call honestly has no audio; the adb connection dropping mid-call fails the call once and reports the link loss;
non-shell uid, an unsupported phone and a non-helper stream are refused. The lifecycle by scenario and by a 2 000-run
fuzz (ACTIVE only via a confirmed helper; a re-enable only when every condition holds; a connect only when it can
work). Planted bugs SA12–SA22 all caught. The S2 interop with the real platform-tools adb still passes.

**Only the device can prove (S7):** that `app_process` starts from the app's own `base.apk` over the self-paired
connection as the shell uid; that the routes open there as they did over USB in LAB-001 (H2–H4); end-to-end latency of
the adb stream on the phone; reconnect after a real restart and a real Wi-Fi loss, and the order Android reports them in.

## 13. S7 device result (2026-12-09) — the transport and the helper, proven on the gateway

Run with the owner present on the gateway (SM-A185N, Android 17), over USB adb, by a debug-only test app
`:selfadbprobe` (release disabled, never shipped, not part of `:app`) that drives the real `:selfadb` S2 code and the
real `:prodhelper` S3 helper. Evidence: `EV-SELFADB-PROBE-1`; TR #278–#279. **No call was placed — this proves the
self-ADB transport and the helper lifecycle, not call audio** (that is LAB-001 H2–H4 / G2-MEDIA, unchanged; G2-MEDIA
stays BLOCKED).

Proven on the device (the S2/S3 "only the device can prove" list of §11/§12, now answered):

- **Conscrypt exporter.** The gateway's `SSLSockets.exportKeyingMaterial` returns 64 bytes over the real pairing TLS
  1.3 session, and the trailing NUL in `adb-label\0` **changes** the output — so adb's label reaches BoringSSL
  byte-for-byte and the derived password matches adbd's. Pairing with the phone's own adbd succeeded; adbd returned
  its GUID.
- **Our client against the real adbd, as shell.** CNXN/STLS/TLS/CNXN then `exec:id → uid=2000(shell)
  context=u:r:shell:s0`, over both `127.0.0.1` and the phone's own IPv4.
- **`app_process` from our own `base.apk`.** `export CLASSPATH='<base.apk>'; exec app_process … ProductHelperMain 1`
  started the product helper as uid 2000; HELLO (protocol 1, sdk 37), five PING round trips 2.8–6.6 ms, one process
  owned by shell, gone within 1 s on BYE and on stream EOF. The capture/inject method lists it advertises match
  LAB-001; whether they carry audio needs a live call (unchanged).
- **NsdManager + Android 17 local-network rule.** Without `ACCESS_LOCAL_NETWORK` discovery silently returns nothing;
  with it the connect service is found. **S5 must declare `ACCESS_LOCAL_NETWORK` in the product flavour** and request
  it in onboarding (alongside `INTERNET` for the loopback socket and `WRITE_SECURE_SETTINGS` via `pm grant`).
- **Self-grant of `WRITE_SECURE_SETTINGS`.** The app granted itself the permission over its own paired adb connection
  (`pm grant`), so onboarding needs no computer for it.
- **Re-enable.** With Wireless debugging off the connect service disappears; the app put `adb_wifi_enabled=1` and
  reconnected as shell ~1.2 s later.

Two findings that change the design:

- **adbd uses a different certificate on the connect port than on the pairing port** (`same as at pairing=false` on
  every connect). So `AdbTls.ServerTrust.Pinned` must pin the **connect-port** certificate recorded on the first
  successful connect, never the pairing certificate. **Implemented (2026-12-09, host-tested):** `:selfadb`
  `client/AdbConnectProof` is the "adb proof" policy — trust-on-first-use for the connect port (`ServerTrust.Any` on
  the first connect, record the leaf's SPKI-SHA-256), then `ServerTrust.Pinned` on every later connect so the TLS
  handshake itself refuses a changed connect cert; `recordOrConfirm` returns RECORDED / CONFIRMED / MISMATCH, `forget`
  clears it on unpair. 5 unit + integration tests (two adbd identities standing in for the two ports), mutation
  SA23–SA25. The Android app's `Store` keeps the pin beside the adb key in Keystore-wrapped storage (wired in S5).
- **On this phone, `adb_wifi_enabled` survived both a Wi-Fi drop and a reboot** (see §5 device note). The reboot
  re-enable is therefore mostly the setting persisting; the app still keeps the re-enable for phones that clear it, and
  can only act after the owner's **first unlock** (not direct-boot aware — the probe could not even start while the
  just-booted phone was locked).
- **After-reboot-then-unlock, now confirmed (2026-12-09, «قفلش باز کردم تست کن»):** once the owner rebooted and then
  unlocked the phone, a second probe session (the probe had been uninstalled, so its key was gone and a fresh pairing
  was needed) found the connect service again (~0.2 s), paired in 451 ms and connected over loopback to **shell**
  (`exec:id → uid=2000(shell)`, 555 ms); the connect port again presented a different cert than the pairing port. So
  the self-ADB path gives shell again after a reboot once the phone has been unlocked once. (EV-SELFADB-PROBE-1,
  `probe-postreboot.log`.)

Still only the device can prove (owner, later): the routes carrying real call audio over the self-paired connection
(LAB-001 H2–H4 equivalent in the product path) and end-to-end latency during a live call; the same on more phone
models.

## 14. S7 product-app run (2026-12-12) — the product app sets up its own route, and what the phone taught us

Run with the owner on the gateway (Android 17, Samsung), over USB adb, with the **product** app this time:
`com.example.simcompanion.gateway`, direct debug of 9d3b5311 and then 82db4788, installed beside the `.dev` and
`.lab` apps. Evidence: `EV-SELFADB-S7-1`; TR #291–#293. **No call was placed; the iPhone is not paired with the product
app; G2-MEDIA stays BLOCKED.**

What worked: the product app, from its own page and its own code box, paired with the phone's adbd, connected over
TLS, granted itself `WRITE_SECURE_SETTINGS`, started `simcompanion-callaudio` as shell and showed "Ready on this
phone", "In testing" and the re-enable switch on. Settings lists the app as a paired device, "Currently connected".

What the run found (F1–F6) and what changes:

- **F1/F2 — no permission was asked.** Android 17's `ACCESS_LOCAL_NETWORK` and Android 13's `POST_NOTIFICATIONS`
  were declared but never requested, so the NSD search would have found nothing and the code notification would not
  show. **Fixed in 82db4788:** the pairing step asks for the missing ones first (`permissionsToAsk`), then posts the
  notification and opens Settings whatever the answer. Host tests + SA61–SA63; verified on the phone.
- **F3 — the Nearby devices group.** On this phone `ACCESS_LOCAL_NETWORK` is in the Nearby devices group: one "Allow"
  also granted `BLUETOOTH_CONNECT`/`BLUETOOTH_ADVERTISE`, and the product app's link service then started with no
  iPhone paired (LK1 discovering every ~30 s) beside the `.dev` app, whose link stayed READY. Open: should the
  product link service start at all with no pairing (BACKLOG).
- **F4 — the notification-reply path fails on this phone.** Settings' pairing dialog unregistered its pairing service
  ~6.7 s after it opened, as soon as the owner left Settings for the notification shade, **before** the code was
  sent; our 15 s search then found nothing and the app said "The pairing screen is not open". Twice. So the
  iTell-style "type the code in the notification" cannot be the main path on phones that close the dialog when it
  loses focus. **Design change:** the main path keeps Settings' dialog on screen and visible while the code is typed
  — 2Tell as a pop-up or split-screen window over Settings (that is how attempt C succeeded: both windows resumed,
  the dialog stayed open). The pairing step must guide the user into that layout, or launch Settings adjacent
  (`FLAG_ACTIVITY_LAUNCH_ADJACENT`, `ActivityOptions` launch bounds — to be checked on the device; public APIs only),
  and keep the notification only as a fallback for phones whose dialog survives the shade.
- **F5 — ANR in `CallAudioPairingReceiver`.** The receiver held the broadcast (`goAsync`) for the whole 15 s search;
  Android raised "Broadcast of Intent …PAIRING_CODE" ANRs both times. **Change:** the receiver only hands the code to
  short work outside the broadcast (a service or the call-audio service), with a test that the receiver returns at
  once, and a mutation entry.
- **F6 — three apps named "2Tell".** The owner could not tell the product, dev and lab apps apart and the lab app was
  in front once. Non-product variants get distinct labels ("2Tell Dev", "2Tell Lab"); removing the lab app from the
  phone is the owner's call.

Attempt C, for the record: Settings' Wireless debugging page full screen, 2Tell started as a pop-up window over it
(`am start --windowingMode 5`, `am task resize`), the harness opened "Pair device with pairing code", read the six
digits from a uiautomator dump into one shell variable (never printed, logged or stored) and typed them into 2Tell's
own box. adbd persisted the key about a second later and the app connected. That is the same thing a person does
with split screen; the harness only did the typing because the owner asked.

Still only the device can prove (owner, later): the pairing step's new guidance on this phone; a real call over the
product helper (G2-MEDIA, the 3-device procedure); reboot re-enable, Forget pairing and a Wi-Fi change with the
product app; pairing the iPhone with the product app (it replaces the `.dev` pairing — owner decision).

### 14.1 Follow-ups F3–F6 (2026-12-12, 4d6ca277 and 5e8f98ba; EV-SELFADB-S7-2, TR #294–#298)

- **F3, root cause corrected.** The product app's own log from the S7-1 run shows that its link service was started by
  `BootReceiver` "after app update" (the 82db4788 install), with the pairing state UNPAIRED. The receiver counted the
  trust file as "pairing stored", but the gateway writes that file at its first start (its own key), paired or not. The
  Nearby-devices grant only made the permission check pass. §14's wording ("the grant started the link service") is
  therefore incomplete; the hashed S7-1 record stays as it was. **Fixed:** a pairing counts only when a companion is
  PAIRED. **Device-verified** after an in-place update: the product app logs "start: after app update skipped: no pairing
  stored" and starts nothing, while the `.dev` app starts and reaches an authenticated READY with the iPhone.
- **F4, implemented, not device-verified.** The pairing step's button is now "Open Settings beside 2Tell". It starts
  Developer options with `FLAG_ACTIVITY_NEW_TASK | FLAG_ACTIVITY_LAUNCH_ADJACENT | FLAG_ACTIVITY_MULTIPLE_TASK` from the
  page's activity. `MULTIPLE_TASK` was added after a device probe: with `NEW_TASK` alone, Android brought Settings'
  existing task to the front, full screen, and the flag's reference requires `MULTIPLE_TASK` for a new instance of an
  existing activity. The code notification is posted only when Settings then covers the page (ON_STOP after the
  button, once per press); in split screen both windows stay resumed and no notification appears. The step's text says
  what to do if Settings fills the screen: open 2Tell beside it from Recents, as split screen or a pop-up window.
  **What the phone showed:** two `am start` probes from the shell, with 2Tell's page full screen, kept Settings full
  screen, both without and with `MULTIPLE_TASK`. A shell start has no launching activity, and Android calls the split
  "best effort" (device makers may override it), so this does not tell us what the app's own button does. That needs
  the pairing step with the owner (Forget pairing first). If the button also stays full screen on this phone, the
  Recents guidance becomes the main instruction and the button text changes.
- **F5, implemented.** The reply receiver stores the code in memory and schedules an expedited JobScheduler job, then
  returns at once. The job holds the route, pairs, answers once and finishes. It is not exported and needs
  `BIND_JOB_SERVICE`. Host tests and mutation entries (SA67–SA69) cover it. Not exercised on the phone: the reply only
  runs at the pairing step.
- **F6 / D43.** The development flavour is labelled "2Tell Dev" (the brand validator checks it). The lab app was
  uninstalled from the gateway and can be reinstalled from the 37c46a84 debug APK; its code keeps "2Tell".
- **Also seen:** an in-place update ends the helper process. The app starts it again when something holds the route:
  the Call audio row or page, or the link service once an iPhone is paired. A paired gateway's link service starts
  after an update or a boot, so with an iPhone paired the route comes back without opening the app (to confirm in the
  reboot run).

## Appendix A — iTell's iOS app, read from the device (2026-12-08)

Read from the owner's connected iPhone with `ideviceinstaller list --xml` (the `installation_proxy` service; no
jailbreak, no DDI; the app's own code was **not** touched — an App Store iOS binary is FairPlay-encrypted). Team ID and
device identifiers withheld. These are the app's **own declarations** (what iOS shows the user as permission prompts),
not inference:

- Bundle `com.itellapp.app`, "iTell" **v1.7 (build 15)**; **SignerIdentity "Apple iPhone OS Application Signing" →
  installed from the App Store**; **MinimumOSVersion 18.0**.
- `UIBackgroundModes = [bluetooth-central, voip, audio]`.
- Entitlement keys: `com.apple.developer.calling-app`, `com.apple.developer.messaging-app`,
  `com.apple.developer.networking.HotspotConfiguration`. **No** NetworkExtension/VPN entitlement.
- Usage strings (iTell's own words): local network — "iTell connects directly to your own Android phone over Wi-Fi …
  to keep calls going when Bluetooth is weak"; microphone — "only during calls you make or answer **through your
  Android phone**"; camera — "to scan the pairing code shown on your Android phone".

What this establishes (from the manifest, not guesswork):

1. **The iOS app is the companion to the Android phone.** Its mic/calls are "through your Android phone"; it has no
   mechanism to capture the iPhone's own cellular call (iOS exposes none to any App Store app). This matches our
   architecture and ADR-0006. We are not behind iTell on iOS — iTell's iPhone app is a companion too; the call-audio
   engine is the Android SIM phone (R9), which WS-SELFADB builds.
2. **Transport is BLE (central) primary + local Wi-Fi fallback**, directly to the Android phone — **no VPN tunnel on
   iOS** (unlike iTell's Android companion `com.itellapp.second`, which used VpnService+SOCKS5). This matches our LK1
   BLE link.
3. **The companion role is App-Store-eligible** (this build is store-signed).
4. **It keeps call audio alive with CallKit:** `voip`+`audio` background modes and the iOS 18
   `com.apple.developer.calling-app` capability. This bears directly on **SC1-F7** (CallKit refused our app on this
   iPhone): the path is **viable**; our gap is the correct iOS 18 calling-app capability + provisioning (owner's Apple
   Developer account), not a platform dead end. Needs iOS 18+. It also uses `com.apple.developer.messaging-app` (iOS 18
   default-messaging capability) for its SMS role.

No iTell code, artwork or branding was copied; only its declared capabilities were read.
