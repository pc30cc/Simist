# AccessorySetupKit (ASK), the iPhone companion and the Android 17 gateway: what the documentation settles and what must be tested

Research date: 2026-12-05. Documentation only. No code, repository or settings were changed, and nothing was sent to anyone.
Status: DOCUMENTED (research record by a research sub-agent of the coordinator; the coordinator re-fetched TN3115 on
2026-12-05 and confirmed its table and note 5 as quoted in section 5; the other quotes are the sub-agent's). Nothing
here was run on a phone. Referenced from ADR-0009 "Not decided here".
This report does **not** recommend adopting ASK. It sets out what the sources prove and what they leave open.

Citation keys in brackets ([D3], [F7], ...) refer to section (c), which has every quote and URL.

## How the sources were obtained (and what could not be fetched)

- **Apple developer documentation:** fetched as JSON from `developer.apple.com/tutorials/data/documentation/...json` and read in full. This covers the ASK framework, every ASK class, member and enum page linked from them (about 160 pages), the four `NSAccessorySetup*` Info.plist key pages, TN3115, and the relevant Core Bluetooth pages. The quotes are exact.
- **TN3115 predecessor:** Apple's archived QA1962 (2017) was fetched from developer.apple.com/library/archive.
- **TN3115 2022 revision:** the version from before the 2025-09-15 update **could not be fetched**. The Wayback Machine is unreachable from this environment. Statements about what that revision said are therefore not made.
- **WWDC transcripts:** read from developer.apple.com/videos for WWDC24 10203 "Meet AccessorySetupKit", WWDC24 10123 "What's new in privacy", WWDC25 228 "Supercharge device connectivity with Wi-Fi Aware" (the only WWDC25 session that covers ASK, and only for Wi-Fi Aware) and WWDC26 369 "Find your accessory with Bluetooth Channel Sounding" (it only says the accessory must be set up with ASK first).
- **Apple Developer Forums:**
  - Tag pages were fetched directly.
  - Thread pages redirect plain HTTP clients to a human-verification page, so threads were read through a page-rendering fetch tool instead. The forum quotes below are that tool's text rendering of the page. Re-check the wording in a browser before quoting it outside the project.
  - Forum posts are Apple staff statements, not reference documentation. They are labelled as such.
- **Apple sample code:** "Setting up and authorizing a Bluetooth accessory" **could not be downloaded** (the asset host is blocked here). Its descriptor code is known only from the article and from a quotation in forum thread 797137.
- **Android:** the reference pages on developer.android.com were fetched. AOSP Bluetooth module source (`refs/heads/main` on android.googlesource.com) was read for default address behaviour. AOSP main is not necessarily identical to the Android 17 OEM build on the gateway phone.
- **Bluetooth Core spec:** not fetched. Where a statement depends on the spec's advertising-data format, it is marked "unverified here".

---

## Headline findings

1. **The premise about TN3115 note 5 is not what the live technote says.**
   - In the live TN3115 (rev. 2025-09-15, fetched today), note 5 is attached to "App Force Quit by the user — **No** (see note 5)" and "Control Center Bluetooth button toggled — **Yes** (see note 5)". It reaches "Airplane Mode toggled" only indirectly, through note 3 ("Also, see note 5").
   - The **"Device restarted" row reads "Yes (see note 4)"** and does not reference note 5 [D16].
   - An Apple engineer stated that note 5 "only pertains to the specific cases where Note 5 is referred to" (force quit and the Control Center toggle). They added: "this is not a case of apps losing the capability to relaunch, but a case of apps gaining the capability to relaunch in cases where they weren't able to before, if they use AccessorySetupKit" [F1].
   - Conclusion: nothing found in Apple's documentation or staff posts says that a non-ASK app is no longer relaunched after an iPhone restart on iOS 26+. **On the documentation, ASK is not needed for relaunch after a restart** (after first unlock, note 4). It is needed for relaunch after a force quit, and per the literal table, after a Control Center Bluetooth toggle.
2. **ASK matching by a 128-bit custom service UUID alone, without a company ID, is documented.** Sources: the `ASDiscoveryDescriptor` reference [D2], Apple's WWDC24 demo [W1] and an Apple engineer [F6]. One sentence in the "Discovering and configuring accessories" article contradicts it [D3]. Apple's own WWDC demo used **"a phone simulating pink dice"** as the accessory [W1, D22]. Discovery of the gateway is therefore plausible, but not proven for an Android phone.
3. **The likely blocker is identity across address rotation without LE bonding.**
   - An Apple engineer: "in case you did not pair with your accessory (BLE Pairing, SMP Protocol), there's no way for iOS to track your device across address rotations" [F7].
   - Android third-party apps cannot choose a public or static advertising address. Anything other than `ADDRESS_TYPE_DEFAULT` needs `BLUETOOTH_PRIVILEGED`, which is "Not for use by third-party applications" [A1–A3].
   - AOSP's default is a resolvable private address (RPA) rotated every 7–15 minutes [A5–A9].
   - In an ASK app, CoreBluetooth "will only work with accessories discovered that way" [F4].
   - Taken together, an ASK-authorized but unbonded gateway may become unreachable after its first address rotation. **No document states what ASK does in this case, so it must be tested.** The fix Apple's statements point to is LE pairing (`.bluetoothPairingLE`), which the current design deliberately does not use.
4. **ASK is all-or-nothing per app.**
   - The "using AccessorySetupKit" state "is triggered by the declaration of ASK by adding it to the Info.plist and does not wait for it to be actively used" [F5].
   - "AccessorySetupKit and original CoreBluetooth actions are mutually exclusive" [F4].
   - "The CBCentralManager state will only become poweredOn when your app has paired accessories" [W1].
   - So a "debug-only picker path next to the QR flow" cannot live in the same build as the current flow without changing that flow's CoreBluetooth behaviour. The experiment in (b) therefore uses a separate debug-only app target with its own bundle ID.
5. **Two findings that matter whether or not ASK is adopted:**
   - **Restore identifier in scene-based apps:** in apps that adopt `UISceneDelegate`, `launchOptions` is always nil. The restore identifier must be persisted by the app and passed on every launch [D18].
   - **`CBPeer.identifier` on iOS 27:** an Apple DTS engineer confirms that `CBPeer.identifier` of a non-bonded peripheral can change, including after an iOS 27 reboot or update. It is "not intended to be a truly fixed identifier", and Apple has "never documented" when it changes [F9].
   - With a rotating, unbonded gateway, reconnection after a restart should therefore not depend on a stored peripheral identifier. A pending scan for the service UUID is what TN3115's "waiting for a specific Bluetooth event" covers [D16, D21]. The companion's current code was not reviewed for this report.

---

## 1. Can an ASDiscoveryDescriptor match a generic BLE peripheral by a 128-bit service UUID alone? Info.plist keys, OS versions, picker image and name

**Verdict:**
- Service-UUID-only matching: **settled by docs**, with one conflicting sentence; confirm on device.
- Info.plist keys required: **settled by docs**.
- Whether empty company-ID or names arrays are accepted: **unclear in docs**.
- Picker name and image mandatory: **settled by docs**.

**Matching by service UUID alone:**
- The `ASDiscoveryDescriptor` reference table says one of `bluetoothServiceUUID` or `bluetoothCompanyIdentifier` is required and nothing else ("Provide at least one UUID or manufacturer ID to filter."). Name substring and data blobs are listed as "Optional" [D2].
- The "Discovering and configuring accessories" article's own sample sets only `bluetoothServiceUUID` [D3]. The WWDC24 demo did the same: "the discovery descriptor needs to have its bluetoothServiceUUID set as the GATT service UUID advertised by the dice" [W1].
- **The conflict:** the same article later says each descriptor "needs to have a `bluetoothCompanyIdentifier` or `bluetoothServiceUUID`, **and at least one of** the following accessory identifiers": name substring, manufacturer blob and mask, service-data blob and mask, or SSID [D3].
- An Apple engineer restated the reference rule: "either `bluetoothServiceUUID` **OR** `bluetoothCompanyIdentifier` is required". They added: "The service UUID needs to be advertised for AccessorySetupKit to detect it. Having it in the GATT table is not enough" [F6].
- A developer report (thread 797137, not Apple) says the picker only worked after *removing* `bluetoothNameSubstring`.
- Another developer report (thread 788416) says adding manufacturer data to the advertisement stopped a service-UUID-only descriptor from matching, until a company ID was added (iOS 18 era) [F16]. The gateway advertises only the service UUID, so this is noted only as a regression risk.

**Info.plist keys:**
- `NSAccessorySetupKitSupports`: an array containing `Bluetooth` and/or `WiFi` [D4].
- "If you use the `Bluetooth` value in your array, also add" `NSAccessorySetupBluetoothCompanyIdentifiers`, `NSAccessorySetupBluetoothNames` and `NSAccessorySetupBluetoothServices` [D4, D3].
- `NSAccessorySetupBluetoothServices` accepts "a 16- or 128-bit UUID that represents either a Bluetooth Special Interest Group (SIG)-registered service or a custom service" [D5].
- Crash rule: "If your app tries to discover Bluetooth accessories during setup without supplying these keys and values, or uses identifiers, names, or services that it doesn't include in its information property list, the app crashes" [D3].
- Docs do not say whether the company-ID and names keys may be **empty arrays** for a service-UUID-only app, or may be omitted. This is unclear and must be tested.
- A developer report (797137, not Apple) says a lower-case UUID string in the plist caused a crash when `CBUUID(...).uuidString` (upper case) did not match exactly. Unverified; test with the exact `uuidString` form.
- Not needed for this gateway: `NSBluetoothAlwaysUsageDescription` is covered in Q4. The proximity-pairing key `NSAccessorySetupProximityServices` belongs to a separate Apple specification and needs a company ID [D23].

**Minimum OS versions** (from each page's availability metadata):

| API | First iOS |
|---|---|
| The framework and the four plist keys | 18.0 |
| `bluetoothNameSubstringCompareOptions` | 18.2 |
| `.bluetoothHID` | 18.4 |
| `ASPickerDisplaySettings`, `discoveryTimeout` (`.short`, `.medium`, `.long`), `updateAuthorization`, Wi-Fi Aware properties | 26.0 |
| `ASDiscoveredAccessory`, `ASDiscoveredDisplayItem`, `updatePicker(showing:)`, `finishPickerDiscovery`, `ASPickerDisplaySettings.options`, `.unbounded` timeout | 26.1 |

- No ASK page lists anything introduced in iOS 27.
- The companion's deployment target (iOS 26) covers everything except the custom-filtering path, which needs `if #available(iOS 26.1, *)`.

**Picker name and image:**
- Both are mandatory, non-optional initializer parameters: `init(name: String, productImage: UIImage, descriptor: ASDiscoveryDescriptor)` [D8].
- Apple's guidance: the image sits in "a container box of 180 by 120 in point size" [W1].
- Any `UIImage` compiles, for example an SF Symbol. A forum sample uses `UIImage(systemName:)`.

## 2. Other match properties, their OS versions, and restricting the picker to the one paired gateway

**Verdict:**
- The property list and OS versions: **settled by docs**.
- That blob and mask can narrow the picker to one device: **settled by an Apple staff statement**.
- Whether it works with this gateway's advertising (service data in the scan response; Android size limits): **must be tested on device**.

| Property | Since | Notes |
|---|---|---|
| `bluetoothServiceUUID` (`CBUUID`) | iOS 18.0 | Required, unless a company ID is given [D2] |
| `bluetoothCompanyIdentifier` | 18.0 | 16-bit SIG company ID; the project has none |
| `bluetoothNameSubstring` | 18.0 | Needs a service UUID or company ID |
| `bluetoothNameSubstringCompareOptions` | 18.2 | |
| `bluetoothManufacturerDataBlob` / `Mask` | 18.0 | Needs a company ID, so not usable here [D2] |
| `bluetoothServiceDataBlob` / `Mask` | 18.0 | Needs `bluetoothServiceUUID`. "provide both the data and mask. These properties should have the same length and be less than or equal to the size of the advertised payload" [D2] |
| `bluetoothRange` (`.default`, `.immediate`) | 18.0 | ".immediate": "This range means that an accessory is right next to the device running your app" [D11] |
| `supportedOptions`: `.bluetoothPairingLE`, `.bluetoothTransportBridging` (18.0), `.bluetoothHID` (18.4) | 18.0 | See Q3 |
| `ASPickerDisplayItem.setupOptions`: `.rename`, `.confirmAuthorization`, `.finishInApp` | 18.0 | |
| `ASPickerDisplaySettings.discoveryTimeout` | 26.0 | "Default is 30 seconds" [D15] |
| `filterDiscoveryResults` with `ASDiscoveredAccessory.bluetoothAdvertisementData` and `bluetoothRSSI`, then `updatePicker(showing:)` | 26.1 in practice | The option's page says 18.0, but the event payload types and `options` are 26.1 [D15] |

**Restricting the picker to the paired gateway with a QR-carried tag:**
- An Apple engineer, answering a rotating-address case, said the service or manufacturer data blob and mask can select "the exact payload you're looking for". They added: "If you use the right combination, the AccessorySetupKit UI will only show you devices that are in that specific mode" [F8].
- A QR-delivered tag is known to the app *before* it calls `showPicker`. It can therefore go into `bluetoothServiceDataBlob` / `Mask` under the gateway's 128-bit UUID. Data blobs are not plist-declared, only service UUIDs, company IDs and names are [D3], so a per-pairing value is allowed.
- From iOS 26.1, `filterDiscoveryResults` also lets the app inspect `bluetoothAdvertisementData` itself and show only the matching gateway [D3, D15].
- Constraints the docs do **not** resolve:
  - **Size.** Android legacy advertising data is limited to 31 bytes [A10], and Android adds 3 flag bytes for connectable advertising [A11]. Using the standard AD format (unverified here): a complete 128-bit UUID list takes 18 bytes and a 128-bit-UUID service-data element takes 18 + N bytes. A tag cannot fit in the same advertising packet as the UUID list. It fits only in the scan response (N ≤ 13 bytes) or in extended advertising.
  - **Scan response and extended advertising.** No ASK document says whether service data in the scan response, or extended advertising, is evaluated. In thread 788416 an Apple engineer only suggested checking whether fields moved between ADV_IND and SCAN_RSP [F16]. Must be tested.
  - **Duplicate names.** Apple staff: "If 2 discovered accessories have the same OTA name ... we will only show one item, and whichever accessory was discovered last would be the one we connect to" [F10]. Several gateways with the same name would collapse unless filtered.
  - **Privacy (design note, not from Apple).** A static per-pairing tag in the advertisement makes the gateway trackable regardless of its RPA.
  - **Discovery cap.** "AccessorySetupKit limits the number of accessories it exposes for discovery" [D3].

## 3. Identity across address rotation; bonding; Android address defaults

**Verdict:**
- What identifies an `ASAccessory` (`bluetoothIdentifier`), and that ASK does not *require* bonding: **settled by docs**.
- That iOS cannot follow an unbonded peripheral across RPA rotation: **settled by an Apple staff statement** (forum), not stated in reference docs.
- What `retrievePeripherals`, reconnect and relaunch actually do in an ASK app after the gateway rotates: **must be tested on device**.
- Android: app cannot choose the address type: **settled by docs** (Android reference plus AOSP source).
- Android's default (RPA) and 7–15 minute rotation: **settled for AOSP**; **must be confirmed on the actual phone**.

**What identifies an ASAccessory:**
- `bluetoothIdentifier: UUID?` — "The accessory's unique Bluetooth identifier, if any." and "Use this identifier to establish a connection to the accessory" [D9].
- WWDC24 calls it "a Bluetooth identifier of the CBPeripheral" and retrieves the peripheral with it [W1].
- **Stability (Apple DTS, forum):** "ASAccessory.bluetoothIdentifier expected to stay the same across device reboots and iOS updates for as long as the accessory remains authorized?" was answered "Yes".
  - Bluetooth on/off does not change it.
  - "Reset Network Settings" or forgetting the accessory will.
  - On reinstalling the app: "I don't think this will but I'm not certain" [F9].
  - None of this is in reference docs.

**Bonding:**
- ASK offers LE pairing as an *option*. `.bluetoothPairingLE` is described as "The accessory supports Bluetooth Low Energy pairing" [D10].
- `.confirmAuthorization`: "If the accessory supports `bluetoothPairingLE`, then the app needs to start pairing by accessing a protected GATT characteristic" [D10].
- WWDC24: "The accessory picker will show various Bluetooth-pairing UI if your accessory requires a more secure pairing method" [W1].
- Apple's sample descriptor sets no pairing option [D3, W1]. ASK neither performs nor requires bonding unless asked to.
- Developer report, unanswered (thread 844967): with `.bluetoothPairingLE` the picker connects, bonds and disconnects before `.accessoryAdded` [F19].

**Rotation without bonding:**
- Apple staff: "There should be no difference between the RPA and SDA address when connecting. The only difference may be if your accessory rotates its address after setting up with AccessorySetupKit, and in case you did not pair with your accessory (BLE Pairing, SMP Protocol), there's no way for iOS to track your device across address rotations (as defined by the BT LE Privacy and address generation)" [F7].
- Also: "The bluetooth spec privacy methods, like the RRA, make it impossible to differentiate a legit address rotation of the same device, vs a second device advertising with similar payload" [F8].
- A developer saw a **second, failing picker entry** when the address changed while the picker was open [F8].
- Apple's proximity-pairing specification (a different mechanism, cited only to show Apple's model) requires accessories in setup mode to use "the public address or a random static address and shall not rotate the advertisement for the duration of the setup process. After pairing, the accessory should switch to a resolvable address" [D23]. Resolvable addresses are expected only once bonding has supplied the key to resolve them. The gateway cannot follow that guidance (see Android below).
- **Inference, not documented:** combine "If ASK is involved CBCentralManager will only work with accessories discovered that way" [F4] and "Only accessories paired with your app will be returned in the scan results" [W1] with [F7].
  - After the gateway's next rotation, the authorized `bluetoothIdentifier` may no longer correspond to anything iOS can see.
  - A scan for the service UUID may return nothing.
  - State restoration may never fire for that accessory.
  - Whether ASK instead re-matches the gateway by its descriptor is **not documented**. This is the decisive test (experiment Step 4).
- **Not ASK-specific:** Apple DTS: "CBPeer.identifier is not intended to be a truly fixed identifier and it will change under a variety of conditions"; Apple has "never documented" when. On iOS 27 it changed after reboot and OS update for a non-bonded peripheral [F9]. The docs say only: "The first time a local manager encounters a peer, the system assigns the peer a UUID" [D19].

**Android advertising address:**
- **Third-party apps cannot choose it.** `startAdvertising` "Requires the `BLUETOOTH_PRIVILEGED` permission only when `settings.getOwnAddressType()` is different from `AdvertisingSetParameters.ADDRESS_TYPE_DEFAULT`" [A1]. `startAdvertisingSet` has the same rule [A2]. `BLUETOOTH_PRIVILEGED` is "Not for use by third-party applications" [A3].
- **The selector is a hidden system API.** The public `AdvertisingSetParameters.Builder` reference lists no own-address-type setter [A4]. In AOSP, `ADDRESS_TYPE_DEFAULT`, `ADDRESS_TYPE_PUBLIC`, `ADDRESS_TYPE_RANDOM` and `ADDRESS_TYPE_RANDOM_NON_RESOLVABLE` and `setOwnAddressType` are `@hide @SystemApi` [A5]. When it was added (API level) was not established; it is irrelevant because apps cannot use it.
- **Default behaviour in AOSP main:**
  - `ADDRESS_TYPE_DEFAULT` = "Advertise own address type that corresponds privacy settings of the device" [A5].
  - The native layer maps `-1` to `RESOLVABLE_RANDOM` [A6], which is honoured when the host's address policy is resolvable [A7].
  - That policy is set when LE privacy is enabled. `bluetooth.core.gap.le.privacy.enabled` defaults to `true` [A8, A9].
- **Rotation in AOSP main:** "Default to 7 minutes minimum, 15 minutes maximum for random address refreshing; device can override" [A8].
- **The gateway phone's actual behaviour (OEM build, sysprops, controller) must be confirmed with an HCI capture** (Step 0).

## 4. After ASK setup: Bluetooth permission, CBCentralManager scope, mixing with existing CoreBluetooth, background and state restoration

**Verdict:**
- No Bluetooth permission prompt: **settled by docs**.
- Whether `NSBluetoothAlwaysUsageDescription` is still required in the plist: **unclear in docs**.
- CBCentralManager limited to ASK accessories: **settled** by WWDC plus Apple staff.
- No mixing with ordinary CoreBluetooth discovery, apart from one-time migration: **settled by Apple staff**.
- Background mode and restoration in ASK apps: no ASK-specific rule beyond TN3115 note 5 (**unclear in docs**); **must be tested**.

**Bluetooth permission:**
- "Because the app discovered the device with AccessorySetupKit, connecting to the device won't invoke the TCC or other alerts that the system normally shows" [D3].
- "Since we declared AccessorySetupKit support in our Info.plist, unlike previous versions of iOS, people will not be asked for permission to use Bluetooth" [W1].
- The `NSBluetoothAlwaysUsageDescription` page still says "This key is required if your app uses the device's Bluetooth interface" [D20]. No ASK page says whether an ASK-only app may omit it.

**Scope of CBCentralManager:**
- "The CBCentralManager state will only become poweredOn when your app has paired accessories." and "Only accessories paired with your app will be returned in the scan results" [W1].
- "After pairing the camera, the Pal About app can connect to it via Bluetooth, but cannot discover devices that have never been paired to the app" [W2].
- Apple staff: "If ASK is involved CBCentralManager will only work with accessories discovered that way" [F4].

**Mixing with the existing CoreBluetooth flow:**
- Apple staff: "AccessorySetupKit and original CoreBluetooth actions are mutually exclusive." and "it is going to be either Accessory Setup Kit to discover accessories, or CoreBluetooth scanning" [F4].
- The ASK state "is triggered by the declaration of ASK by adding it to the Info.plist and does not wait for it to be actively used". CBPeripheralManager authorization is then impossible [F5]. This matters only if the companion uses the peripheral role.
- The only bridge is one-time migration with `ASMigrationDisplayItem`, keyed by a `CBPeer.identifier` [D3]. "Don't initialize a CBCentralManager before migration is complete. If you do, your callback handler receives an error and the picker fails to appear" [D3].
- Since iOS 26.4, migration can happen without UI [F15].
- For a gateway whose peripheral identifier is not stable [F9], migration has nothing reliable to migrate from (inference). Apple DTS says migration after an identifier change "probably" does not work [F9].
- Known issue: picker activity turned CBCentralManager `poweredOff` until relaunch. Staff called it an iOS 18 issue fixed in iOS 26; developers still reported it on iOS 26.2 and 26.3 [F4].

**Background mode and state restoration:**
- No ASK page mentions `bluetooth-central`, restoration or relaunch. Only TN3115 note 5 links them [D16].
- Apple DTS: "Force quitting will not cause Bluetooth State Restoration to relaunch an app *unless* your app uses AccessorySetupKit and is running on iOS 26 and above" [F3].
- Another DTS engineer: "My understanding, per TN3115, is that AccessorySetupKit will relaunch force-quit apps" [F2]. In that thread the developer reported it did **not** work after a force quit; the thread is unresolved.
- Apple staff on what drives restoration: "Bluetooth state restoration is driven by accessory communication" [F12].
- For scene-based apps, the restore identifier must be persisted by the app [D18]. This applies with or without ASK.

## 5. TN3115 note 5: rows, Apple's explanation, and whether non-ASK apps lose relaunch after a restart

**Verdict:**
- The rows and the meaning of note 5: **settled by docs**, plus an Apple staff clarification.
- Any statement that non-ASK apps are no longer relaunched after a restart on iOS 26+: **none found**. The table says "Yes (see note 4)" and staff say no capability was lost.
- How the Control Center row behaves for non-ASK apps on iOS 26/27: **unclear in docs**; **must be tested**.

Live table, verbatim (TN3115, rev. 2025-09-15) [D16]:

| App or Device State | Will the app be relaunched? |
|---|---|
| App suspended in memory | (see note 1) |
| App removed from memory | **Yes** |
| App crashed | **Yes** |
| App Force Quit by the user | **No** (see note 5) |
| Bluetooth power toggled | **No** (see note 2) |
| Control Center Bluetooth button toggled | **Yes** (see note 5) |
| Airplane Mode toggled | **Yes** (see note 3) |
| Device restarted | **Yes** (see note 4) |

Notes:
- Note 3: "Only if Bluetooth is not toggled with Airplane Mode. Users may configure the Airplane Mode switch to not toggle Bluetooth. Also, see note 5."
- Note 4: "If the device requires a passcode to unlock, apps will not be relaunched until the device is unlocked for the first time after a restart."
- Note 5: "Starting in iOS 26 and iPadOS 26, only apps that use AccessorySetupKit to setup Bluetooth accessories will be relaunched."

How to read it:
- **Rows that cite note 5:** Force Quit and Control Center directly; Airplane Mode only through note 3. **"Device restarted" does not cite note 5.**
- **Apple staff interpretation** [F1]: note 5 "only pertains to the specific cases where Note 5 is referred to, namely: if the app Force Quit by the user; Control Center Bluetooth button toggled. An app that was force quit was never able to be relaunched before. iOS 26 actually adds the capability for such apps to be launched if they opt in to use AccessorySetupKit."
- **History of the restart row:** relaunch after restart has been "YES (see notes)" since iOS 11 [D17], and is "Yes (see note 4)" today.
- **Open point:** read literally, "Yes (see note 5)" on the Control Center row means only ASK apps are relaunched after a Control Center toggle. Apple's "gaining, not losing" wording does not address that row explicitly. One unanswered developer report says a non-ASK app got no background discovery after a Control Center toggle followed by a restart [F18].
- **Precondition from the same technote:** "your app will be relaunched and restored if and only if it's waiting for a specific Bluetooth event or action (like scanning, connecting, or a subscribed notification characteristic ...), and the corresponding Bluetooth event has occurred" [D16]. With an unbonded, rotating gateway and iOS 27 identifier churn [F9], a pending *connect* to a stored peripheral may never complete. A pending service-UUID *scan* is the event that can still occur [D21]. To be confirmed on device (Step 1).

## 6. Effect on the QR pairing flow

**Verdict:**
- Picker presentation, what it shows, and reuse on later launches: **settled by docs**.
- Ordering relative to the QR scan: **not prescribed by docs** (design choice).
- Removal: **settled by docs** (API and Settings). The iOS 26 confirmation dialog is known only from forum reports.
- App deletion or reinstall: **unclear in docs**; **must be tested**.
- A phone acting as the accessory: **unclear in docs**; **must be tested**.

**What the user sees:**
- A system sheet over the app, run "in a separate process"; the picker "slides on top of the app" [W1].
- It requires the foreground: `pickerRestricted` is "The picker can't be used because the app is in the background" [D12].
- It shows the app-supplied product image and name, plus "the hardware name the accessory advertises over the air" [W1].
- Apple staff on that hardware name: the system first uses a non-empty name from the advertisement payload. "if none, we fall back to the GAP name of the accessory, which could also be empty because it's only available to us after we've connected to it" [F10].
- For an Android gateway that advertises no local name, whether the phone's Bluetooth device name appears must be tested.
- The picker gives up after the default 30 s discovery timeout, configurable from iOS 26 [D15].

**Order relative to the QR scan:**
- Not prescribed.
- Apple recommends "showing people enough context about adding a new accessory before you show the picker" and binding `showPicker` "to a button, so that the setup experience is always user-initiated" [W1].
- If a QR-delivered tag is used to filter (Q2), the QR must be scanned first, because the descriptor is built before `showPicker`.
- The Noise handshake runs after `.accessoryAdded` or `.pickerDidDismiss`, over CoreBluetooth as today. ASK "takes care of discovery and authorization, while the communication is still handled with CoreBluetooth" [W1].

**Later launches:**
- "When the session activates, its `accessories` array contains any accessories previously authorized for the app" [D3]. No picker is needed again.
- Whether the gateway is still *reachable* after rotation is Q3.

**Removal:**
- `removeAccessory(_:completionHandler:)` "Removes an accessory" [D13].
- `accessoryRemoved` "is sent when the accessory was removed from the system, either by the user or your app" [W1].
- Users can rename, toggle per-app access, or remove the accessory under Settings › Privacy & Security › Accessories [W1]. "Forgetting the device removes the accessory and its permissions entirely" [W2].
- On iOS 26, `removeAccessory` shows a confirmation pop-up. This is a developer report [F17]. Apple DTS acknowledged a localization bug in that pop-up [F14].

**App deletion and reinstall:**
- No document covers it.
- One developer reports "After deleting the app, the accessory authorization list is cleared". Apple DTS replied: "Why would you be able to migrate an accessory at all after your app had been deleted?" [F13].
- Apple DTS is "not certain" whether `bluetoothIdentifier` survives a reinstall [F9].
- Must be tested (Step 7).

**A phone acting as the accessory:**
- Apple staff: "AccessorySetupKit currently does not support setting up connections between Apple devices, it is designed to allow connections to accessories" [F11].
- Nothing addresses non-Apple phones.
- Apple's own sample uses an iOS app, `ASKSampleAccessory`, that "simulates Bluetooth dice" on a second iPhone, and the WWDC demo ran on "a phone simulating pink dice" [D22, W1]. A software peripheral on a phone works at least in Apple's sample.
- No ASK requirement found (MFi, company ID, certification) that a phone cannot meet for service-UUID matching.
- The **conflicts that remain** are the address and bonding behaviour (Q3) and the over-the-air name shown in the picker.

## 7. Apple forum or staff reports of ASK with a phone or software peripheral as the accessory, or with rotating addresses without bonding

**Verdict:** no report found of ASK with an **Android** phone as the accessory. Reports involving software peripherals and rotating addresses exist and are cited below. Anything beyond them **must be tested on device**.

- **Search coverage:**
  - The forum tag listing for AccessorySetupKit exposes only about 48 recent threads (3 pages).
  - The Core Bluetooth tag listing was scanned for 3 pages.
  - Two site-restricted web searches found no Android or phone-as-accessory threads.
  - The search is not exhaustive.
- **Software peripheral on a phone:** Apple's sample and WWDC24 demo, as above [D22, W1].
- **Rotating addresses, unbonded:**
  - Thread 762977: an RPA accessory "neither succeeds nor fails" to connect after ASK setup. Apple staff gave the "no way for iOS to track your device across address rotations" explanation [F7].
  - Thread 760526: duplicate and failing picker entries when the address changes during the picker; staff "impossible to differentiate" [F8].
  - Thread 851067: non-bonded `CBPeer.identifier` changes across iOS 27 reboots and updates; Apple DTS recommends ASK or "Embed enough information in the accessory itself that you're able to identify after you retrieve it via scanning" [F9].
- **Other relevant reports:**
  - ASK pairing breaks an existing CBCentralManager [F4].
  - CBPeripheralManager unavailable in ASK apps [F5].
  - Force-quit relaunch not observed by one developer [F2].
  - Removal pop-up [F14, F17].

---

## (a) Summary table

| # | Question | Verdict | Key sources |
|---|---|---|---|
| 1 | Match by 128-bit service UUID alone; plist keys; OS versions; picker name and image | **Settled by docs**: service UUID alone is enough (reference table, sample, staff), though one article sentence conflicts. `NSAccessorySetupKitSupports`=[Bluetooth] plus the three Bluetooth keys "also add"; using undeclared values crashes. iOS 18.0+ (filtering 26.1). Name and image are mandatory. **Unclear**: whether empty company-ID and names arrays are accepted. **Test**: an actual match against the Android gateway. | D2, D3, D4–D8, W1, F6 |
| 2 | Other properties; restricting to the one paired gateway | **Settled by docs**: name substring (18.0, compare options 18.2), manufacturer blob and mask (needs a company ID, so not usable), service-data blob and mask (with the service UUID), range `.immediate`, `supportedOptions`, `setupOptions`, timeout (26.0), app-side filtering (26.1). Staff: blob and mask can restrict the picker to one mode or device. **Test**: tag in the scan response or extended advertising (31-byte legacy limit), and whether ASK evaluates it. | D2, D3, D11, D15, F8, F10, A10, A11 |
| 3 | Identity across rotation; bonding; Android address | **Settled by docs**: `bluetoothIdentifier` identifies the accessory; bonding is optional (`.bluetoothPairingLE`). **Settled by Apple staff (forum)**: without SMP pairing iOS cannot track a peripheral across address rotations; `bluetoothIdentifier` is stable while authorized. **Settled (Android docs and AOSP)**: apps cannot pick public, static or RPA (`BLUETOOTH_PRIVILEGED`); the AOSP default is an RPA rotated every 7–15 min. **Test**: reconnect, scan and relaunch in ASK after a rotation; the gateway phone's real address and rotation. | D9, D10, D19, D23, F7, F8, F9, A1–A9 |
| 4 | Permission; CBCentralManager scope; mixing; background and restoration | **Settled**: no Bluetooth prompt (docs, WWDC); CBCentralManager only `poweredOn` once paired and only sees ASK accessories (WWDC, staff); ASK and plain CoreBluetooth discovery are mutually exclusive, the ASK state comes from the plist alone, CBPeripheralManager unavailable (staff); migration only via `ASMigrationDisplayItem`; scene apps must persist the restore UID (docs). **Unclear**: whether `NSBluetoothAlwaysUsageDescription` is still required. **Test**: restoration and relaunch behaviour in ASK. | D3, D18, D20, W1, W2, F2–F5, F12, F15 |
| 5 | TN3115 note 5 | **Settled by docs and staff**: note 5 is on Force Quit ("No") and Control Center ("Yes"), and on Airplane Mode only via note 3. **"Device restarted: Yes (see note 4)" — no note 5.** Staff: apps *gain* force-quit relaunch with ASK; none lose it. No Apple statement found that non-ASK apps lose relaunch after a restart. **Unclear and to test**: Control Center row for non-ASK apps; actual restart relaunch on iOS 27 with this gateway. | D16, D17, F1, F3, F18 |
| 6 | Effect on the QR flow | **Settled by docs**: foreground-only system sheet with app image and name plus the OTA name (staff: advertised name, else GAP name); no picker on later launches (`session.accessories`); removal via API or Settings (`accessoryRemoved`). Order relative to the QR is not prescribed; a QR tag filter implies QR first. **Unclear and to test**: behaviour on delete or reinstall; what name the Android gateway shows; the iOS 26 removal pop-up (forum). No found ASK requirement excludes a non-Apple phone; staff exclude only Apple-to-Apple. | D3, D12, D13, D15, W1, W2, F9–F11, F13, F14, F17 |
| 7 | Reports with phones or software peripherals, or rotating addresses without bonding | **None found for Android.** Apple's own sample and demo use an iPhone as a software peripheral. Staff threads on RPA without pairing (762977, 760526) and on non-bonded identifier churn (851067). **Test on device.** | D22, W1, F7, F8, F9 |

**Proven:**
- The documentation does not require ASK for Bluetooth relaunch after an iPhone restart. It is relevant to force quit and, as written, the Control Center toggle.
- ASK can, by its documented API, match a service-UUID-only peripheral.
- ASK changes CoreBluetooth behaviour for the whole app as soon as it is declared in the Info.plist.
- An Android app cannot make its advertising address non-rotating.
- Apple engineers state that iOS cannot follow an unbonded peripheral across rotations.

**Not proven:**
- That ASK works with this Android gateway at all.
- What ASK does after the gateway's address rotates.
- Whether relaunch works in either mode on iOS 27 with this gateway.
- Delete or reinstall behaviour.
- Whether a QR-derived service-data tag is matched.

---

## (b) Minimal on-device experiment

**Ground rules:**
- **Separate probe target.** Build a separate debug-only target, for example "Companion ASK Probe", with its **own bundle ID** and its own Info.plist. The existing companion target, its Info.plist, its pairing records, keys and data-protection classes stay unchanged. Reasons:
  - The ASK state is triggered by the plist declaration alone [F5].
  - It is mutually exclusive with ordinary CoreBluetooth discovery [F4].
  - CBCentralManager stays non-`poweredOn` until an ASK accessory exists [W1].
  - A same-bundle-ID debug build would also share the existing app's container and keychain.
- **Probe and production pairing.** The probe may reuse the QR-scanning code to read a test QR. It never uses production pairing keys. Where the gateway needs the Noise handshake to keep a link up, create a **separate test pairing** on the gateway for the probe and delete it afterwards.
- **Logging.** Unified logging only: `os.Logger`, for example subsystem `probe.ask`. No new files, so no protection classes are involved. Collect with Console.app or `sysdiagnose`.
  - Install Apple's "Bluetooth for iOS" and "AccessorySetupKit for iOS" logging profiles from https://developer.apple.com/bug-reporting/profiles-and-logs/, as Apple staff instruct in [F4].
  - On the gateway, capture an HCI snoop log from Android developer options. That option is not covered by the fetched docs; alternatively use an external BLE sniffer.
- **Record for every run:** iPhone model and iOS build, gateway model and Android build, app builds, and wall-clock timestamps.
- **Gateway changes.** None are needed for Steps 0–5 and 7–8. Step 6 needs a gateway debug build and the owner's approval.

**Steps:**

0. **Gateway address facts (Q3, Android part).** Run the gateway as today and capture advertising for at least 40 minutes.
   - Log the advertiser address, the TxAdd (public or random) flag, and whether it is a resolvable private address (top two bits 0b01 per the Core spec; unverified here). Log the time of every change.
   - Also log what happens on advertiser stop and start, and on a gateway Bluetooth off and on.
   - *Pass (premise confirmed):* random resolvable address, changing roughly every 7–15 min.
   - *If instead public or static and not rotating:* the identity risk in Step 4 largely disappears. Note this.
1. **Baseline: today's companion without ASK (Q5, decides whether ASK is needed for restart).**
   - Use the unchanged companion. Add launch logging only if missing: `os_log` at process start, in scene connection, and in `centralManager(_:willRestoreState:)` with the dictionary keys and restored peripherals.
   - Run each case with the companion waiting on a gateway event (subscribed notification, pending connect, and service-UUID scan, each noted). Then trigger the event from the gateway.
     - (a) "Fast App Termination" developer setting, the termination path Apple DTS suggests [F2].
     - (b) iPhone restart, then first unlock.
     - (c) iPhone restart without unlock (expect no relaunch until unlock).
     - (d) Force quit (expect no relaunch).
     - (e) Control Center Bluetooth toggle.
     - (f) Airplane Mode with Bluetooth left on.
   - Also log the gateway's `CBPeripheral.identifier` before and after reboot, and after a confirmed gateway rotation from Step 0.
   - *Pass for (b):* relaunch observed after first unlock. That shows ASK is not needed for the restart case on this iOS 27 build.
   - *Fail for (b)* with a pending service-UUID scan: keep the sysdiagnose. This would contradict TN3115 and [F1].
2. **ASK discovery by service UUID only (Q1, Q6, Q7).**
   - Probe plist variant A: `NSAccessorySetupKitSupports`=[Bluetooth] and `NSAccessorySetupBluetoothServices`=[the gateway UUID exactly as `CBUUID(string:).uuidString` returns it]. Variant B: A plus empty `NSAccessorySetupBluetoothCompanyIdentifiers` and `NSAccessorySetupBluetoothNames`.
   - Build each variant once with and once without `NSBluetoothAlwaysUsageDescription`. Include `UIBackgroundModes`=`bluetooth-central`.
   - Descriptor: `bluetoothServiceUUID` only. Display item: name "Gateway (test)" and an SF Symbol image. Show the picker from a button.
   - Log every `ASAccessoryEvent` (type, time), any `ASError` code, `displayName`, `bluetoothIdentifier` and `state`. Take a screenshot of the picker to record the name shown under the image.
   - *Pass:* the gateway is listed, `.accessoryAdded` arrives with a non-nil `bluetoothIdentifier`, and no Bluetooth alert appears.
   - *Fail:* empty picker or timeout, or a crash. Record which plist variant.
   - Repeat with `bluetoothRange = .immediate` and note the distance at which the gateway appears.
3. **Use after setup (Q4).**
   - After `.pickerDidDismiss`, create a `CBCentralManager` with a persisted restore UID using Apple's scene-app pattern [D18]. Log state transitions.
   - Call `retrievePeripherals(withIdentifiers: [bluetoothIdentifier])`, connect, discover services, subscribe to the gateway's notify characteristic, and run the handshake with the **test** pairing if required.
   - Call `scanForPeripherals(withServices: [uuid])`. Log every discovery, with its `identifier` and whether it equals `bluetoothIdentifier`.
   - Watch for the `poweredOff` issue in [F4].
   - *Pass:* GATT works, and the scan returns the gateway with the same identifier.
4. **Identity across rotation, unbonded (decisive for Q3).**
   - Cancel the connection and keep the gateway advertising. Using the Step 0 capture, wait for at least one confirmed rotation.
   - Re-activate the session and log:
     - `session.accessories` (still authorized? same `bluetoothIdentifier`?);
     - the `retrievePeripherals` result;
     - a connect attempt with a 60 s timeout;
     - any service-UUID scan discoveries, with identifiers;
     - whether a new picker lists the gateway again as a new accessory.
   - Repeat across an iPhone reboot.
   - *Pass (ASK usable unbonded):* reconnect succeeds after rotation by either route.
   - *Fail:* no discovery or connection while the gateway advertises, which is what [F7] predicts. That would show ASK is **not usable with today's unbonded gateway**. Stop unless the owner wants Step 6b.
5. **Relaunch in the ASK probe (Q4, Q5).** Repeat Step 1 cases (a)–(f) with the probe. Do it once shortly after setup (before any rotation) and once after a rotation.
   - Log launch, `willRestoreState` keys and restored identifiers.
   - *Pass:* relaunch after force quit (note 5) and after restart plus first unlock.
   - Compare with Step 1 to see exactly what ASK adds on iOS 27.
6. **Optional; needs a gateway debug build and owner approval.**
   - **6a. Service-data tag (Q2).** The gateway adds service data of up to 13 bytes under the same 128-bit UUID in the **scan response**. The probe sets `bluetoothServiceDataBlob` / `Mask` from a tag in a test QR. Use two gateways, or a deliberately wrong tag.
     - On iOS 26.1+, also try `filterDiscoveryResults` and log `bluetoothAdvertisementData`: is the service data visible?
     - *Pass:* only the gateway with the matching tag is listed, and a wrong tag lists nothing.
   - **6b. LE bonding (Q3).** The gateway exposes one characteristic with `PERMISSION_READ_ENCRYPTED` [A12]. The probe uses `supportedOptions = [.bluetoothPairingLE]`. Log the pairing UI on both phones, then repeat Steps 4 and 5.
     - *Pass:* reconnect and relaunch work after rotation.
     - This introduces LE bonding, which the current design does not use. It tests feasibility only.
7. **Removal and reinstall (Q6).**
   - (a) Call `removeAccessory`. Log the confirmation dialog (text, language), the completion error, `accessoryRemoved`, and the CBCentralManager state afterwards.
   - (b) In Settings › Privacy & Security › Accessories, toggle the app's access off and on, then remove the accessory. Log the events at the next activation.
   - (c) Delete and reinstall the probe. Log `session.accessories` at `.activated`, and compare `bluetoothIdentifier` with the value logged earlier (unified logs survive app deletion).
   - (d) After removal, check whether the picker finds the gateway again.
   - Pass and fail here just document the behaviour, because the docs are silent.
8. **Coexistence and cleanup.**
   - With the probe holding an authorization, run the unchanged companion's QR and reconnect flow and confirm it is unaffected.
   - Then remove the accessory, delete the probe and delete the test pairing on the gateway.

**Mapping from steps to open points:**

| Open point | Settled by |
|---|---|
| Q1 match and plist | Step 2 |
| Q2 tag | Step 6a |
| Q3 Android address | Step 0 |
| Q3 rotation | Step 4 (and 6b) |
| Q4 permission and scope | Steps 2–3 |
| Q4/Q5 relaunch | Steps 1 and 5 |
| Q6 UI | Step 2 |
| Q6 removal and reinstall | Step 7 |
| Q7 | Steps 2–4 together |

---

## (c) Quotes and URLs used

**Apple documentation**

- **[D1]** AccessorySetupKit (framework; iOS 18.0+): "Use AccessorySetupKit to discover and configure Bluetooth or Wi-Fi accessories with images and names provided by the app. Allow seamless, privacy-preserving user consent and control for Bluetooth, Wi-Fi, and Local Network permissions." — https://developer.apple.com/documentation/accessorysetupkit
- **[D2]** ASDiscoveryDescriptor — https://developer.apple.com/documentation/accessorysetupkit/asdiscoverydescriptor
  - Table: "Required | bluetoothServiceUUID or bluetoothCompanyIdentifier | (none) | Provide at least one UUID or manufacturer ID to filter."
  - "Optional | bluetoothNameSubstring | bluetoothServiceUUID or bluetoothCompanyIdentifier | ..."
  - "Optional | bluetoothManufacturerDataBlob and bluetoothManufacturerDataMask | bluetoothCompanyIdentifier | ..."
  - "Optional | bluetoothServiceDataBlob and bluetoothServiceDataMask | bluetoothServiceUUID | When using UUID service data filters, provide both the data and mask. These properties should have the same length and be less than or equal to the size of the advertised payload. The bluetoothServiceUUID identifies the service associated with the data."
  - "set its value to ASDiscoveryDescriptor.Range.immediate to limit discovery of Bluetooth accessories to those within the immediate proximity of the device running your app."
- **[D3]** Discovering and configuring accessories — https://developer.apple.com/documentation/accessorysetupkit/discovering-and-configuring-accessories
  - "If you add `Bluetooth` to the list of supported protocols, you also need to add the following keys and values to your app's information property list: NSAccessorySetupBluetoothCompanyIdentifiers ... NSAccessorySetupBluetoothNames ... NSAccessorySetupBluetoothServices"
  - "If your app tries to discover Bluetooth accessories during setup without supplying these keys and values, or uses identifiers, names, or services that it doesn't include in its information property list, the app crashes. This only affects use of AccessorySetupKit discovery and selection; you can use other services and properties on the accessory after the person using the app selects it."
  - Sample: `descriptor.bluetoothServiceUUID = CBUUID(string: MY_ACCESSORY_UUID_STRING)`
  - "Each display item's descriptor, a property of type ASDiscoveryDescriptor, needs to have a bluetoothCompanyIdentifier or bluetoothServiceUUID, and at least one of the following accessory identifiers: bluetoothNameSubstring; A bluetoothManufacturerDataBlob and bluetoothManufacturerDataMask set to the same length; A bluetoothServiceDataBlob and bluetoothServiceDataMask set to the same length; Either ssid or ssidPrefix ..."
  - "For Bluetooth accessories, the accessory identifiers you use in display items need to match the values you supply in the app's information property list."
  - "When multiple devices match a given identifier, the picker shows a separate item for each unique device."
  - "When the session activates, its accessories array contains any accessories previously authorized for the app"
  - "Don't initialize a CBCentralManager before migration is complete. If you do, your callback handler receives an error and the picker fails to appear."
  - "AccessorySetupKit limits the number of accessories it exposes for discovery."
  - "Because the app discovered the device with AccessorySetupKit, connecting to the device won't invoke the TCC or other alerts that the system normally shows when using these system frameworks."
- **[D4]** NSAccessorySetupKitSupports: possible values "Bluetooth", "WiFi"; "If you use the `Bluetooth` value in your array, also add the following keys and values to your information property list: NSAccessorySetupBluetoothCompanyIdentifiers, NSAccessorySetupBluetoothNames, NSAccessorySetupBluetoothServices" — https://developer.apple.com/documentation/bundleresources/information-property-list/nsaccessorysetupkitsupports
- **[D5]** NSAccessorySetupBluetoothServices: "Each value is a 16- or 128-bit UUID that represents either a Bluetooth Special Interest Group (SIG)-registered service or a custom service." — https://developer.apple.com/documentation/bundleresources/information-property-list/nsaccessorysetupbluetoothservices
- **[D6]** NSAccessorySetupBluetoothCompanyIdentifiers: "Each identifier is a two-byte UUID that represents a company identifier as registered on the Bluetooth SIG website and database." — https://developer.apple.com/documentation/bundleresources/information-property-list/nsaccessorysetupbluetoothcompanyidentifiers
- **[D7]** NSAccessorySetupBluetoothNames: "Each entry is a full or partial name which the accessory advertises and helps AccessorySetupKit identify it." — https://developer.apple.com/documentation/bundleresources/information-property-list/nsaccessorysetupbluetoothnames
- **[D8]** `init(name: String, productImage: UIImage, descriptor: ASDiscoveryDescriptor)` — https://developer.apple.com/documentation/accessorysetupkit/aspickerdisplayitem/init(name:productimage:descriptor:)
- **[D9]** bluetoothIdentifier: "The accessory's unique Bluetooth identifier, if any." / "Use this identifier to establish a connection to the accessory." — https://developer.apple.com/documentation/accessorysetupkit/asaccessory/bluetoothidentifier
- **[D10]** Pairing options:
  - bluetoothPairingLE: "The accessory supports Bluetooth Low Energy pairing." — https://developer.apple.com/documentation/accessorysetupkit/asaccessory/supportoptions/bluetoothpairingle
  - confirmAuthorization: "If the accessory supports bluetoothPairingLE, then the app needs to start pairing by accessing a protected GATT characteristic." — https://developer.apple.com/documentation/accessorysetupkit/aspickerdisplayitem/setupoptions-swift.struct/confirmauthorization
- **[D11]** Range.immediate: "This range means that an accessory is right next to the device running your app." — https://developer.apple.com/documentation/accessorysetupkit/asdiscoverydescriptor/range/immediate
- **[D12]** ASError.Code.pickerRestricted: "The picker can't be used because the app is in the background." — https://developer.apple.com/documentation/accessorysetupkit/aserror/code/pickerrestricted
- **[D13]** Session accessories and removal:
  - removeAccessory(_:completionHandler:): "Removes an accessory." — https://developer.apple.com/documentation/accessorysetupkit/asaccessorysession/removeaccessory(_:completionhandler:)
  - accessories: "An array of previously-selected accessories for this application." — https://developer.apple.com/documentation/accessorysetupkit/asaccessorysession/accessories
- **[D15]** Picker display settings and custom filtering:
  - ASPickerDisplaySettings (iOS 26.0); discoveryTimeout: "Custom timeout for picker. Default is 30 seconds." — https://developer.apple.com/documentation/accessorysetupkit/aspickerdisplaysettings
  - ASDiscoveredAccessory (iOS 26.1): "When your app's picker uses the filterDiscoveryResults option, you receive ASAccessoryEventType.accessoryDiscovered events that contain this type." — https://developer.apple.com/documentation/accessorysetupkit/asdiscoveredaccessory
- **[D16]** TN3115: Bluetooth State Restoration app relaunch rules (rev. 2025-09-15) — https://developer.apple.com/documentation/technotes/tn3115-bluetooth-state-restoration-app-relaunch-rules (JSON: https://developer.apple.com/tutorials/data/documentation/technotes/tn3115-bluetooth-state-restoration-app-relaunch-rules.json)
  - Rows: "App Force Quit by the user | No (see note 5)"; "Control Center Bluetooth button toggled | Yes (see note 5)"; "Airplane Mode toggled | Yes (see note 3)"; "Device restarted | Yes (see note 4)".
  - Note 3: "Only if Bluetooth is not toggled with Airplane Mode. Users may configure the Airplane Mode switch to not toggle Bluetooth. Also, see note 5."
  - Note 4: "If the device requires a passcode to unlock, apps will not be relaunched until the device is unlocked for the first time after a restart."
  - Note 5: "Starting in iOS 26 and iPadOS 26, only apps that use AccessorySetupKit to setup Bluetooth accessories will be relaunched."
  - "your app will be relaunched and restored if and only if it's waiting for a specific Bluetooth event or action (like scanning, connecting, or a subscribed notification characteristic, and for peripheral apps, actively advertising), and the corresponding Bluetooth event has occurred."
- **[D17]** QA1962 (2017): "Device restarted YES (see notes) If the device requires a passcode to unlock, apps will not be relaunched until the device is unlocked for the first time after a restart" (iOS 10 column: "NO"). — https://developer.apple.com/library/archive/qa/qa1962/_index.html
- **[D18]** Restore identifier in scene-based apps:
  - CBCentralManagerOptionRestoreIdentifierKey: "In scene-based apps that adopt UISceneDelegate, `launchOptions` is always `nil` on launch, so `UIApplicationLaunchOptionsBluetoothCentralsKey` is not available to deliver identifiers. Persist the UID yourself (for example, in UserDefaults) and pass it to init(delegate:queue:options:) on every launch." — https://developer.apple.com/documentation/corebluetooth/cbcentralmanageroptionrestoreidentifierkey
  - Also: https://developer.apple.com/documentation/corebluetooth/central-manager-state-restoration-options
- **[D19]** CBPeer.identifier: "The first time a local manager encounters a peer, the system assigns the peer a UUID, represented by a new UUID object." — https://developer.apple.com/documentation/corebluetooth/cbpeer/identifier
- **[D20]** NSBluetoothAlwaysUsageDescription: "This key is required if your app uses the device's Bluetooth interface." — https://developer.apple.com/documentation/bundleresources/information-property-list/nsbluetoothalwaysusagedescription
- **[D21]** scanForPeripherals(withServices:options:): "Your app can scan for Bluetooth devices in the background by specifying the `bluetooth-central` background mode. To do this, your app must explicitly scan for one or more services by specifying them in the `serviceUUIDs` parameter." — https://developer.apple.com/documentation/corebluetooth/cbcentralmanager/scanforperipherals(withservices:options:)
- **[D22]** Setting up and authorizing a Bluetooth accessory (sample): "`ASKSampleAccessory` simulates Bluetooth dice, while `ASKSample` highlights how to use AccessorySetupKit to onboard the accessory." / "Two devices running iOS 18 or iPadOS 18 or later." — https://developer.apple.com/documentation/accessorysetupkit/setting-up-and-authorizing-a-bluetooth-accessory
- **[D23]** Accessory Proximity-Triggered Pairing Specification R1.1, §4.2: "When an accessory is in setup mode, it shall advertise using the public address or a random static address and shall not rotate the advertisement for the duration of the setup process. After pairing, the accessory should switch to a resolvable address." — https://developer.apple.com/download/files/Accessory-Proximity-Triggered-Pairing-Specification.pdf

**WWDC**

- **[W1]** WWDC24 10203 "Meet AccessorySetupKit" — https://developer.apple.com/videos/play/wwdc2024/10203/
  - "Since we declared AccessorySetupKit support in our Info.plist, unlike previous versions of iOS, people will not be asked for permission to use Bluetooth. The CBCentralManager state will only become poweredOn when your app has paired accessories."
  - "Only accessories paired with your app will be returned in the scan results."
  - "To discover our dice, the discovery descriptor needs to have its bluetoothServiceUUID set as the GATT service UUID advertised by the dice."
  - "Here on the desk I have a phone simulating pink dice."
  - "The accessory picker will show various Bluetooth-pairing UI if your accessory requires a more secure pairing method, such as numeric comparison and passkey entry."
  - "the hardware name the accessory advertises over the air"
  - "The accessory picker shown on top of your app runs in a separate process."
  - "AccessorySetupKit takes care of discovery and authorization, while the communication is still handled with CoreBluetooth and NetworkExtension"
  - "accessoryRemoved is sent when the accessory was removed from the system, either by the user or your app."
  - "In Privacy & Security settings, the Accessories row is the new home for all accessories managed through AccessorySetupKit ... People can modify the accessory name, toggle the access of its paired apps, or remove it from the system."
  - "The accessory picker offers a container box of 180 by 120 in point size to house your product image."
  - "we recommend showing people enough context about adding a new accessory before you show the picker. And if possible, bind the showPicker call to a button"
- **[W2]** WWDC24 10123 "What's new in privacy": "After pairing the camera, the Pal About app can connect to it via Bluetooth, but cannot discover devices that have never been paired to the app." / "Forgetting the device removes the accessory and its permissions entirely." — https://developer.apple.com/videos/play/wwdc2024/10123/
- **Context only:**
  - WWDC25 228: "AccessorySetupKit is for accessory makers to quickly onboard their accessory." — https://developer.apple.com/videos/play/wwdc2025/228/
  - WWDC26 369: "ensure your accessory is paired and set up, using AccessorySetupKit, and connected through Core Bluetooth." — https://developer.apple.com/videos/play/wwdc2026/369/

**Apple Developer Forums** (Apple staff unless noted; text as rendered by the fetch tool)

- **[F1]** Thread 806013 (Apple Staff, Engineer, Nov '25): "You seem to have misunderstood. That note, Note 5, only pertains to the specific cases where Note 5 is referred to, namely: if the app Force Quit by the user; Control Center Bluetooth button toggled. An app that was force quit was never able to be relaunched before. iOS 26 actually adds the capability for such apps to be launched if they opt in to use AccessorySetupKit. So, this is not a case of apps losing the capability to relaunch, but a case of apps gaining the capability to relaunch in cases where they weren't able to before, if they use AccessorySetupKit." — https://developer.apple.com/forums/thread/806013
- **[F2]** Thread 840468 (DTS Engineer, Aug '26): "The default behavior of CoreBluetooth is that it would not relaunch apps that have been force-quit." / "My understanding, per TN3115[1], is that AccessorySetupKit will relaunch force-quit apps." The developer reported no relaunch after force quit (unresolved). The engineer also suggests the "Fast App Termination" developer setting. — https://developer.apple.com/forums/thread/840468
- **[F3]** Thread 844477 (DTS Engineer, Sep '26): "Force quitting will not cause Bluetooth State Restoration to relaunch an app unless your app uses AccessorySetupKit and is running on iOS 26 and above." — https://developer.apple.com/forums/thread/844477
- **[F4]** Thread 811101 (Apple Staff, Engineer, Jan '26) — https://developer.apple.com/forums/thread/811101
  - "This is indeed by design. AccessorySetupKit and original CoreBluetooth actions are mutually exclusive."
  - "Other than that, it is going to be either Accessory Setup Kit to discover accessories, or CoreBluetooth scanning. If ASK is involved CBCentralManager will only work with accessories discovered that way."
  - Second reply: the second-setup `poweredOff` issue "was a known issue with iOS 18, but has since been fixed in iOS 26". It also points to the Bluetooth and AccessorySetupKit logging profiles. Developer reply: still reproduces on iOS 26.2 and 26.3.
- **[F5]** Thread 797137 (Apple Staff, Engineer, Aug '25): "The "while using AccessorySetupKit" state is triggered by the declaration of ASK by adding it to the Info.plist and does not wait for it to be actively used. Unfortunately it is not possible to use CBPeripheralManager (rather, to acquire the authorization when you do so) if the app has opted in to use ASK." — https://developer.apple.com/forums/thread/797137
- **[F6]** Thread 821020 (Apple Staff, Engineer, Mar '26): "ASDiscoveryDescriptor documentation does say either bluetoothServiceUUID OR bluetoothCompanyIdentifier is required. The service UUID needs to be advertised for AccessorySetupKit to detect it. Having it in the GATT table is not enough, if not being advertised. Otherwise, your bluetoothNameSubstring + bluetoothServiceUUID should be working." — https://developer.apple.com/forums/thread/821020
- **[F7]** Thread 762977 (Apple Staff, Engineer, Sep '24): "There should be no difference between the RPA and SDA address when connecting. The only difference may be if your accessory rotates its address after setting up with AccessorySetupKit, and in case you did not pair with your accessory (BLE Pairing, SMP Protocol), there's no way for iOS to track your device across address rotations (as defined by the BT LE Privacy and address generation)." — https://developer.apple.com/forums/thread/762977
- **[F8]** Thread 760526 (Apple Staff, Engineer, Jul '24) — https://developer.apple.com/forums/thread/760526
  - "The bluetooth spec privacy methods, like the RRA, make it impossible to differentiate a legit address rotation of the same device, vs a second device advertising with similar payload."
  - "The mask will tell us what bits to look at (0 means we dont care, 1 means we look at that bit), and the blob is the data you're looking for ... If you use the right combination, the AccessorySetupKit UI will only show you devices that are in that specific mode."
  - Developer, not Apple: a rotated address added "a second entry ... to the picker" that then fails with "Cannot Add Accessory".
- **[F9]** Thread 851067 (DTS Engineer, Oct '26) — https://developer.apple.com/forums/thread/851067
  - "CBPeer.identifier is not intended to be a truly fixed identifier and it will change under a variety of conditions."
  - "ASK provides a much stabler accessory reference and is our recommend discovery/management API."
  - "We've never documented this."
  - "1. Move to AccessorySetupKit. 2. Embed enough information in the accessory itself that you're able to identify after you retrieve it via scanning."
  - Asked whether bluetoothIdentifier stays the same across reboots and iOS updates while authorized: "Yes." "Turning bluetooth On/Off won't, but I believe "Reset Network Settings" or forgetting the accessory will." On reinstall: "I don't think this will but I'm not certain."
  - On migration after the identifier changed: "No, probably not. However, there's no real downside in trying."
- **[F10]** Thread 830536 (Apple Staff, Engineer, Jun '26) — https://developer.apple.com/forums/thread/830536
  - "If 2 discovered accessories have the same OTA name (the label shown below the image asset), we will only show one item, and whichever accessory was discovered last would be the one we connect to when user taps set up."
  - "For a bluetooth accessory, we first check if there's a valid, non-empty string for the name from your BLE advertisement payload, if none, we fall back to the GAP name of the accessory, which could also be empty because it's only available to us after we've connected to it."
- **[F11]** Thread 830602 (Apple Staff, Engineer, Jun '26): "AccessorySetupKit currently does not support setting up connections between Apple devices, it is designed to allow connections to accessories. For connections between Apple devices you can continue using the CoreBluetooth API directly without using AccessorySetupKit." — https://developer.apple.com/forums/thread/830602
- **[F12]** Thread 830688 (Apple Staff, Engineer, Jun '26): "Bluetooth state restoration is driven by accessory communication" — https://developer.apple.com/forums/thread/830688
- **[F13]** Thread 842974 — https://developer.apple.com/forums/thread/842974
  - Developer, not Apple: "After deleting the app, the accessory authorization list is cleared."
  - DTS Engineer, Aug '26: "Why would you be able to migrate an accessory at all after your app had been deleted?"
- **[F14]** Thread 836024 (DTS Engineer, Aug '26), about the removal pop-up not being localized: "the engineering team is aware of the issue and investigating." — https://developer.apple.com/forums/thread/836024
- **[F15]** Thread 842777 (DTS Engineer, Aug '26): "There was a change made in 26.4 that allowed accessories to migrate without presenting any UI." — https://developer.apple.com/forums/thread/842777
- **[F16]** Thread 788416 — https://developer.apple.com/forums/thread/788416
  - Developer, not Apple: adding manufacturer data to the advertisement stopped a service-UUID-only descriptor from matching until a company ID was added.
  - Apple staff suggested checking ADV_IND versus SCAN_RSP and extended advertising.
- **[F17]** Thread 806229 (developer, not Apple, unanswered): "in iOS 26, a new confirmation dialog now appears when calling `removeAccessory()`" — https://developer.apple.com/forums/thread/806229
- **[F18]** Thread 859591 (developer, not Apple, unanswered): didDiscover not delivered in the background after a Control Center Bluetooth toggle followed by a restart. — https://developer.apple.com/forums/thread/859591
- **[F19]** Thread 844967 (developer, not Apple, unanswered): with `.bluetoothPairingLE`, "ASK goes through a connection and disconnection cycle before calling `.accessoryAdded`". — https://developer.apple.com/forums/thread/844967

**Android**

- **[A1]** BluetoothLeAdvertiser.startAdvertising: "Requires the Manifest.permission.BLUETOOTH_PRIVILEGED permission only when settings.getOwnAddressType() is different from AdvertisingSetParameters.ADDRESS_TYPE_DEFAULT." — https://developer.android.com/reference/android/bluetooth/le/BluetoothLeAdvertiser
- **[A2]** BluetoothLeAdvertiser.startAdvertisingSet: "Requires the Manifest.permission.BLUETOOTH_PRIVILEGED permission when parameters.getOwnAddressType() is different from AdvertisingSetParameters.ADDRESS_TYPE_DEFAULT or parameters.isDirected() is true." (same URL as A1)
- **[A3]** Manifest.permission.BLUETOOTH_PRIVILEGED: "Allows applications to pair bluetooth devices without user interaction, and to allow or disallow phonebook access or message access. Not for use by third-party applications." — https://developer.android.com/reference/android/Manifest.permission
- **[A4]** The public AdvertisingSetParameters.Builder methods are setAnonymous, setConnectable, setDiscoverable, setIncludeTxPower, setInterval, setLegacyMode, setPrimaryPhy, setScannable, setSecondaryPhy and setTxPowerLevel. There is no own-address-type setter. — https://developer.android.com/reference/android/bluetooth/le/AdvertisingSetParameters.Builder and https://developer.android.com/reference/android/bluetooth/le/AdvertisingSetParameters
- **[A5]** AOSP AdvertisingSetParameters.java — https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/framework/java/android/bluetooth/le/AdvertisingSetParameters.java
  - "Advertise own address type that corresponds privacy settings of the device. @hide */ @SystemApi public static final int ADDRESS_TYPE_DEFAULT = -1;"
  - setOwnAddressType: "If used to set address type anything other than ADDRESS_TYPE_DEFAULT, then it will require BLUETOOTH_PRIVILEGED permission ... @hide */ @SystemApi"
- **[A6]** AOSP system/main/shim/le_advertising_manager.cc: "// Matching the ADDRESS_TYPE_* enums from Java ... case -1: config.requested_advertiser_address_type = AdvertiserAddressType::RESOLVABLE_RANDOM;" — https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/system/main/shim/le_advertising_manager.cc
- **[A7]** AOSP system/gd/hci/le_advertising_manager.cc: "(3) if the host supports RPAs, then the requested type will always be honored" — https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/system/gd/hci/le_advertising_manager.cc
- **[A8]** AOSP system/main/shim/acl_api.cc, ACL_ConfigureLePrivacy — https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/system/main/shim/acl_api.cc
  - "is_le_privacy_enabled ? hci::LeAddressManager::AddressPolicy::USE_RESOLVABLE_ADDRESS : hci::LeAddressManager::AddressPolicy::USE_PUBLIC_ADDRESS"
  - "/* Default to 7 minutes minimum, 15 minutes maximum for random address refreshing; device can override. */"
- **[A9]** AOSP system/gd/hci/acl_manager/le_impl.h: "constexpr bool kEnableBlePrivacy = true;" and "static const std::string kPropertyEnableBlePrivacy = "bluetooth.core.gap.le.privacy.enabled";" — https://android.googlesource.com/platform/packages/modules/Bluetooth/+/refs/heads/main/system/gd/hci/acl_manager/le_impl.h
- **[A10]** AdvertiseCallback.ADVERTISE_FAILED_DATA_TOO_LARGE: "Failed to start advertising as the advertise data to be broadcasted is larger than 31 bytes." — https://developer.android.com/reference/android/bluetooth/le/AdvertiseCallback
- **[A11]** startAdvertisingSet, advertiseData parameter: "If the advertisement is connectable, three bytes will be added for flags." — https://developer.android.com/reference/android/bluetooth/le/BluetoothLeAdvertiser
- **[A12]** Service data and encrypted permissions:
  - AdvertiseData.Builder.addServiceData(ParcelUuid, byte[]): "Add service data to advertise data." — https://developer.android.com/reference/android/bluetooth/le/AdvertiseData.Builder
  - BluetoothGattCharacteristic.PERMISSION_READ_ENCRYPTED: "Characteristic permission: Allow encrypted read operations" — https://developer.android.com/reference/android/bluetooth/BluetoothGattCharacteristic

**Not fetched or unverified:**
- The TN3115 2022 revision.
- The Bluetooth Core specification (the AD-structure sizes and RPA bit format above are marked unverified).
- Apple's ASK sample project archive (download host blocked).
- The Android "Bluetooth HCI snoop log" developer option (not covered by any fetched page).
