# Primary-source register (spec §38)

Access date for all entries: **2026-12-03**. "Fetched" = content retrieved in this session
(by the integration lead or a research sub-agent whose report was reviewed). Quotes are
short excerpts. Nothing here proves our product works or will be approved.
Confidence: H/M/L. Status: DOCUMENTED (official source read) / UNVERIFIED / BLOCKED.

| Id | Source (official) | Page rev. | Claim relied on | Status | Conf. |
|----|-------------------|-----------|-----------------|--------|-------|
| S01 | developer.android.com/reference/android/media/MediaRecorder.AudioSource ; Manifest.permission#CAPTURE_AUDIO_OUTPUT | 2026-08-03 ; 2026-10-09 | VOICE_CALL / VOICE_DOWNLINK / VOICE_UPLINK: "requires the CAPTURE_AUDIO_OUTPUT permission. This permission is reserved for use by system components and is not available to third-party applications." CAPTURE_AUDIO_OUTPUT: "Not for use by third-party applications." | DOCUMENTED | H |
| S02 | developer.android.com/media/platform/sharing-audio-input | 2026-12-01 | "The app can capture the voice call if it is a privileged (pre-installed) app with permission CAPTURE_AUDIO_OUTPUT." Ordinary app during a call: capture is silenced/denied; accessibility capture is microphone input, not call audio. | DOCUMENTED | H |
| S03 | developer.android.com/reference/android/telecom/InCallService ; …/develop/connectivity/telecom/dialer-app ; TelecomManager ; RoleManager ; CompanionDeviceManager | 2026-09-16 ; 2026-11-19 ; 2026-08-28 ; 2026-08-28 ; 2026-09-16 | Default dialer "must fully implement the InCallService API and provide both an incoming call UI, as well as an ongoing call UI." Non-dialer InCallService access is documented for **companion apps of physical wearable devices** (MANAGE_ONGOING_CALLS, protection `signature\|appop`, + CompanionDeviceManager association). `Call.answer/reject/disconnect/playDtmfTone` exist on bound InCallService. TelecomManager `acceptRingingCall`/`endCall` deprecated in API 29 (ANSWER_PHONE_CALLS). `placeCall` needs CALL_PHONE. InCallService exposes only audio **routing**, no call-audio stream. ROLE_CALL_COMPANION absent from public RoleManager. | DOCUMENTED | M-H |
| S04 | itellapp.com/en/setup (competitor, vendor claim) | n/a | Vendor states setup requires Developer options + **Wireless debugging** + Wi-Fi; after pairing "iTell starts the call-audio helper… Leave Wireless debugging on"; "After a restart, iTell switches it on again by itself as soon as the phone reaches Wi-Fi." Vendor account only — not reproduced, not reverse-engineered. | DOCUMENTED (vendor claim) | H that this is what the page says |
| S05 | developer.apple.com/documentation/technotes/tn3115-bluetooth-state-restoration-app-relaunch-rules.md | 2025-09-15 ("Updated for iOS 26") | Force quit by user → relaunch **No** (note 5: "Starting in iOS 26 … only apps that use AccessorySetupKit to setup Bluetooth accessories will be relaunched"). Restart → relaunch yes but "not … until the device is unlocked for the first time". Relaunch only if waiting for a specific Bluetooth event. | DOCUMENTED | M (note-5 scope for a phone peer UNKNOWN) |
| S06 | Core Bluetooth background guide (archive) | archived | Background fundamentals; superseded by S05 where they differ. | NOT RE-READ | — |
| S07 | developer.apple.com/documentation/technotes/tn3111-ios-wifi-api-overview.md | 2025-08-29 | "iOS introduced support for Wi-Fi Aware in iOS 26. It's supported on iPhone 12 and later." Apple peer-to-peer Wi-Fi "only works between Apple devices." Non-Apple interop described as a "possibility". | DOCUMENTED | M |
| S08 | developer.android.com/develop/connectivity/wifi/wifi-aware | — | Not yet re-read (Wi-Fi Aware is P2). | UNVERIFIED | — |
| S09 | developer.android.com/develop/connectivity/bluetooth/profiles | 2026-11-16 | Only `BluetoothHeadset` proxy for HFP; nothing lets an app take the Hands-Free role. | DOCUMENTED | M-H |
| S10 | developer.apple.com/documentation/callkit/making-and-receiving-voip-calls.md | n/a | Incoming calls reported "in response to an external notification, such as a VoIP push"; "Call audio should not be started until the audio session is activated by the system." Reporting a CallKit call from a BLE wake is not explicitly documented either way. | DOCUMENTED | M |
| S11 | developer.apple.com/app-store/review/guidelines/ | — | Not yet re-read (needed before WP-F03). | UNVERIFIED | — |
| S12 | support.google.com/googleplay/android-developer/answer/10208820 | fetched 2026-12-03 | Exception table lists "Connected device companion apps that enable sending/receiving of SMS or calls" (e.g. smartwatch/automotive; SMS group incl. SEND/RECEIVE/READ_SMS; Call Log incl. READ_CALL_LOG, PROCESS_OUTGOING_CALLS) and "Cross-device synchronization or transfer of SMS or calls" (e.g. phone↔laptop; READ/RECEIVE/SEND_SMS; READ_CALL_LOG). Requires Permissions Declaration Form in Play Console. Announced change **effective 2027-01-27**: account verification via phone call no longer a permitted use case for READ_CALL_LOG (use Digital Credentials API). Listing ≠ approval for our app. | DOCUMENTED | H (text), approval UNKNOWN |
| S13–S16 | Cafe Bazaar Poolakey / Myket / Bazaar docs | — | Not re-read: commerce is Phase F. | DEFERRED | — |
| S17 | developer.android.com/develop/background-work/services/fgs/service-types (+ Android 15 behavior changes) | 2026-12-01 | `connectedDevice` FGS: FOREGROUND_SERVICE_CONNECTED_DEVICE + one of BLUETOOTH_CONNECT/ADVERTISE/SCAN granted (among others). `phoneCall` FGS requires MANAGE_OWN_CALLS or ROLE_DIALER; apps targeting 15+ may not start phoneCall FGS from BOOT_COMPLETED (connectedDevice not on that list). | DOCUMENTED | H |
| S18 | Oboe low-latency guidance | — | Not re-read (media pipeline only after G2-MEDIA). | DEFERRED | — |
| S19 | developer.android.com/reference/android/telephony/SmsManager ; Telephony.Sms.Intents ; Manifest.permission | 2026-08-03 | `createForSubscriptionId` (API 31) replaces deprecated `getSmsManagerForSubscriptionId`/`getDefault`; `divideMessage` + `sendMultipartTextMessage` (SEND_SMS). SMS_RECEIVED_ACTION goes to all receivers with RECEIVE_SMS; SMS_DELIVER_ACTION only to default SMS app. RECEIVE_SMS/SEND_SMS are **hard-restricted** (installer must allowlist). **Android 17:** OTP-bearing SMS withheld for 3 hours for apps targeting API 37 (WebOTP format for all apps); "connected device companion apps, etc., are exempted" — qualification mechanism not stated. | DOCUMENTED | H |
| S20 | developer.android.com/reference/android/bluetooth/BluetoothAdapter (+ BluetoothLeAdvertiser, BluetoothGattServer) | 2026-08-14 | `listenUsing(Insecure)L2capChannel` API 29, LE only, BLUETOOTH_CONNECT (target S+), app shares PSM. Advertising: "BLUETOOTH_ADVERTISE permission is always enforced". GATT server ops need BLUETOOTH_CONNECT. | DOCUMENTED | H |
| S21 | developer.apple.com/documentation/corebluetooth/cbl2capchannel.md | n/a | Exposes input/output streams + PSM; app handles PSM discovery; no message boundaries documented → needs our own stream framing. | DOCUMENTED | M |
| S22 | developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy.md | 2026-10-06 | First local-network access shows an alert; operation may be denied before the user answers; in background with undetermined privilege the system denies without alert. Android 17 adds ACCESS_LOCAL_NETWORK for apps targeting API 37. | DOCUMENTED | H |
| S23–S27 | Play Billing / StoreKit / App Store Server Notifications | — | Phase F. | DEFERRED | — |
| S28–S29 | code.claude.com memory / permissions | — | Followed: short CLAUDE.md, full spec in docs; no permission bypass configured. | NOT RE-READ | — |
| S30 | Noise Protocol Framework rev 34 (via github.com/noiseprotocol/noise_spec mirror; noiseprotocol.org blocked) | rev 34, 2018-07-11 | Patterns XK/KK/IK and psk modifiers; candidate only. | DOCUMENTED (mirror) | M |
| S31 | opus-codec.org | — | Deferred until G2-MEDIA. | DEFERRED | — |
| S32 | protobuf.dev proto3 guide | — | Host blocked here; relied on generator behaviour verified by compilation. | BLOCKED | — |
| S33 | mas.owasp.org/MASVS | — | Not yet read (E03). | UNVERIFIED | — |
| S34 | Android 16 KB page size | — | Only relevant once native libs are added (e.g. snow/UniFFI). | DEFERRED | — |
| S35 | Apple account deletion 5.1.1 | — | Phase F. | DEFERRED | — |

## Additional sources fetched

| Id | Source | Claim |
|----|--------|-------|
| X01 | developer.android.com/build/releases/gradle-plugin (AGP 9.5.0, Oct 2026) | AGP 9.5: max API 37; Gradle ≥ 9.6.0; SDK Build Tools ≥ 36.0.0; JDK ≥ 17. |
| X02 | developer.android.com/build/migrate-to-built-in-kotlin | AGP 9 has built-in Kotlin; don't apply `org.jetbrains.kotlin.android`; declared KGP version aligns AGP's Kotlin. |
| X03 | developer.android.com/google/play/requirements/target-sdk (2026-12-01) | "Starting August 31 2026: New apps and app updates must target Android 16 (API level 36) or higher." |
| X04 | developer.apple.com/support/upcoming-requirements | Since 2026-04-28 uploads must be built with Xcode 26+ and the iOS 26 SDK. |
| X05 | developer.android.com API levels table | Android 17 = API 37 is the newest stable release. |
| X06 | github.com/mcginty/snow (tags, advisories via git/crates.io) | snow 0.10.3 (2026-12-01); Trail of Bits audit (Jan 2024); RUSTSEC-2024-0011 fixed 0.9.5; RUSTSEC-2026-0626 / GHSA-hxgq-9wwm-g797 (handshake-error rollback) fixed 0.10.2 / 0.9.7. |
| X07 | crates.io uniffi | uniffi 0.33.0 (2026-11-25), MPL-2.0; "a long way from 1.0". |
| X08 | developer.apple.com CryptoKit HPKE | HPKE available from iOS 17 (one-shot; not a session protocol). |

## Rules
Recheck sources at the start of the work package that relies on them and before any store
submission. When documentation and device behaviour differ, record both with configuration.
