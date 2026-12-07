# Brand assets in the apps (owner decision D35)

Source: the owner's brand pack `2Tell-Brand-v4.zip` (sha256 `1581a94c5d780bd532a0909528110e0ff2ec93ecb6dd6156e82c73ee018a8ad1`,
4 866 019 bytes), given by the owner on 2026-12-07. The whole pack is kept on the build Mac under `~/simist-work/brand/`;
only the files below are in this repository.

| Where | Files | From the pack |
|---|---|---|
| iPhone app icon | `apps/ios/App/SimCompanion/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png` (any appearance) and `AppIcon-1024-dark.png` (dark appearance, iOS 18+; earlier iOS shows the light one) | `01-App-Icon-iOS/D2-Infinity/light` and `…/dark`, `AppIcon-1024.png` (1024×1024, no alpha) |
| Android launcher icon | `apps/android/app/src/main/res/mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher*.png` and `mipmap-anydpi-v26/ic_launcher{,_round}.xml` (adaptive icon with background, foreground and monochrome layers for themed icons on Android 13+) | `02-App-Icon-Android/D2-Infinity/dark/res` |

- The owner chose the D2 "infinity" design (a phone and a message joined), light/dark automatic (D35). The E wordmark,
  the website logos and the large logos are not used in the apps.
- Brand colours stated in the pack: Navy `#0B1533`, Blue `#2F6BFF`, Mint `#0DB47D` (dark mode: Blue `#6C9BFF`, Mint
  `#3EEAB4`). The apps' colour tokens are not changed by D35 (ADR-0014 step S6).
- The identifiers stay the `com.example.simcompanion.*` placeholders (D01 open). D35 changed only the icon; the
  display names were "SIM Companion (dev)" then and are "2Tell" since owner decision D36 (iOS `CFBundleDisplayName`,
  Android `app_name`, the lab activity "2Tell Lab").
- Status: IMPLEMENTED; compiled by CI (Android lint and debug build, iOS simulator build); not yet seen on a phone.
