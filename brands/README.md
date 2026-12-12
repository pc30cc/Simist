# brands/ — one folder per brand (ADR-0014, step S1)

Status: **IMPLEMENTED** (the brand files and their validator only). Nothing reads this folder yet: every build is
today's placeholder build. Building another brand (`-Pbrand`, `SC_BRAND`) comes in later steps, which wait until the
owner wants a second brand (D33).

## What is here
- `placeholder/brand.json` is the **default brand**: today's identity (ADR-0003), the development default for every
  script, test, CI job and device run, never store-eligible and never shipped. Its values equal the repository's own
  files. Change `build.gradle.kts`, `project.yml`, `project-contacts.yml`, the entitlements, `ProvidedContacts.swift`,
  the Android app or lab name or the BLE UUIDs and PB1 prefix in `packages/protocol/constants.json` **together with**
  this file, never one without the other. The validator fails if they differ.
- A real brand (D01, still open) is added as `brands/<brand_id>/` next to it, with its own ids and its own link family.

## A brand folder

    brands/<brand_id>/brand.json
    brands/<brand_id>/icons/android/ic_launcher_foreground.png, ic_launcher_background.png, ic_launcher_monochrome.png  (432x432)
    brands/<brand_id>/icons/ios/AppIcon-1024.png  (1024x1024)
    brands/<brand_id>/icons/ios/CallKitTemplate.png  (optional; square, 40, 80 or 120 px)
    brands/<brand_id>/store/<lang>.json  (title, description; optional subtitle, short_description, keywords)

Nothing else. `colors.json` is refused until step S6 (it is checked against the design tokens of the UI merge).

`brand.json` (format `simcompanion-brand`, version 1; every key is required, no other key is allowed, `$comment` only
at the top):

| Key | Rule |
|---|---|
| `brand_id` | 3 to 16 of `a-z0-9`, starting with a letter; equals the folder name |
| `default` | true only for `placeholder` |
| `store_eligible` | never for the default brand, never with `com.example.` ids; when true, the owner items below must be there (else exit 4) |
| `name` | 2 to 30 characters, no control or direction characters, no `(dev)`; never contains, or is contained in, another brand's name (case-folded). Every build shows it as it is (D36): the iOS display name and the Android `app_name` in English and Persian are the name itself, the lab activity is `<name> Lab`, and the Android development flavour is `<name> Dev` (D43) |
| `android.application_id` | two or more segments of `[A-Za-z0-9_]`, each starting with a letter; it, its `.dev` id and (default brand only) its `.lab` id are unique across brands |
| `android.lab` | true only for the default brand (LAB-001) |
| `ios.bundle_id` | reverse DNS; it, `<bundle_id>.dev`, `<bundle_id>.dev.contacts` and the App Group `group.<bundle_id>` are unique across brands |
| `link.family_id` | empty (the default family) or 3 to 16 of `a-z0-9`; brands of one family have identical `link` sections |
| `link.qr_prefix` | derived, written out: `constants.json` `pairing.text_prefix` (`SCPB:`) for the default family, `SCPB-<FAMILY>:` otherwise |
| `link.ble` | four version-4 UUIDs of one base value, low byte of the first field `10`, `11`, `12`, `13` (the `constants.json` scheme); never the Bluetooth SIG base; never another family's; the default family's are `constants.json`'s |
| `account.base_url` | empty or an `https://` origin (ADR-0013); a host used by one brand only |
| `admin.public_domain` | empty or a lower-case host; one brand only |
| `admin.privacy_url`, `admin.support_url` | empty or `https://` URLs |
| `store.languages` | a subset of `en`, `ar`, `fa`, `tr` (D34), each once; a `store/<lang>.json` only for a listed language |

Icons are PNG files of the sizes above and never byte-equal (sha256) to another brand's.

**Never in a brand folder:** keystores, certificates, provisioning profiles, `.env` files, keystore passwords or key
aliases, team ids (`DEVELOPMENT_TEAM`, a Team ID prefixed identifier), `keychain-access-groups`, tokens or API keys.
Signing stays the owner's (spec §32): chosen in Xcode or passed at release time. The validator refuses these by file
name, by content and by the folder layout.

**Owner items of a store-eligible brand** (exit 4 while one is missing): the four icons, store text for every listed
language (at least one), `admin.privacy_url`, `admin.support_url`, `admin.public_domain`. A store-eligible brand is
the owner's to register, sign and publish (D19, D21); nothing here uploads or signs anything.

## The validator

    python3 -I scripts/brand/validate.py --all          # every brand, and the placeholder against today's files
    python3 -I scripts/brand/validate.py --brand <id>   # one brand (the others are read for the rules across brands)
    python3 -I scripts/brand/validate.py --self-test    # tests/fixtures/brands/: one bad brand per rule

Exit codes as every script here: 0 ok, 1 a check failed, 2 usage, 3 BLOCKED (`brands/` or a repository file the checks
read is missing), 4 needs owner. CI's host job runs `--all` and `--self-test`; the mutation smoke's `brand_suite`
runs both (entries BV*).

The self-test builds a synthetic repository from `tests/fixtures/brands/base/` (fictional brands under
`example.test`, fictional UUIDs, a fictional PB1 prefix `FXPB:`) and lays each `tests/fixtures/brands/cases/<case>/`
over it; `expect.json` names the exit code and the exact issue codes the case must produce, and every issue code must
have a case that fails for it.
