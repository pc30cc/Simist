# Translation review ledger (D17 product screens)

Status: **DOCUMENTED** (step U0, 2026-12-06, under D21). One row per app and language, plus the glossary. No language
is recorded as complete before a native speaker has reviewed it (spec §22). `scripts/check-l10n.py` (U4, U5) reads the
tables below and checks that every translated file whose row says `DRAFT_NEEDS_NATIVE_REVIEW`, `IN_REVIEW` or
`ACCEPTED_BY_OWNER` carries the draft header `DRAFT 2026-12-06, machine-drafted for D17, NEEDS NATIVE REVIEW (<lang>)`
in its first comment: at the top of a `.strings` file, and right after the XML declaration in `Shell.stringsdict` and
`strings_shell.xml`, where nothing may precede the declaration (`docs/l10n/STYLE.md` section 1).

Status values:
- `NOT_WRITTEN`: the file does not exist yet.
- `SOURCE`: the English source. Its copy review by a person is a separate column.
- `DRAFT_NEEDS_NATIVE_REVIEW`: written by the implementing session (machine-drafted), marked in its header. The
  shell's tables are shown only by the shell, which only a debug build can open. The iOS `InfoPlist.strings` drafts
  are bundled in every build configuration and give the system Bluetooth and camera prompts their text in Debug and
  Release, on the development screens too (`docs/product/DEV-UI-CONTRACT.md` section 7), so review them first. They
  stay bundled in Release: the owner keeps the app's languages as they are (D28, narrowed to four by D34; see
  "Languages" below).
- `IN_REVIEW`: a named native reviewer is working on it.
- `ACCEPTED_BY_OWNER`: the owner, a native speaker of the language, accepted the draft as it is on the given date and
  checks it in use, without a line-by-line review first (fa, owner decision D28, 2026-12-07: «ترجمه فارسی اوکیه خودم
  میبینم», "the Persian translation is OK, I will look at it myself"). No text changes with the acceptance. The files
  keep their draft header, because the text is still the machine draft; corrections the owner reports go in as in
  step 2 below, and the row moves to `REVIEWED` when he says his check is done. The Date cell starts with the drafting
  date (the header's), then the acceptance date.
- `REVIEWED`: a named native reviewer accepted it on the given date; the draft header is removed in the same commit.

The development strings (iOS `en.lproj` / `fa.lproj` `Localizable.strings`, Android `values` / `values-fa`
`strings.xml`) are not part of this ledger: they stay byte-identical (`docs/product/DEV-UI-CONTRACT.md`). The English
development tables generated for ar and tr (U4) are not translations and are not reviewed here.

Reviewer: who reviews ar and tr is an open owner question; both need a native reviewer before any store text (D34).
fa: accepted by the owner on 2026-12-07 (D28), who checks it in use.

Languages: exactly four, owner decision D34 of 2026-12-07 («ترکی انگلیسی فارسی عربی کافیه», "Turkish, English, Persian,
Arabic is enough"): English (en), Arabic (Egypt) (ar), Persian (fa) and Turkish (tr), bundled in Debug and Release.
D34 replaced D28, which had kept the seven languages of the owner's D17 request; Simplified Chinese (zh-Hans), Bahasa
Indonesia (id) and Urdu (ur) were then removed from both apps with their rows here (branch `claude/d34-languages`;
their drafts stay in the git history). fa is `ACCEPTED_BY_OWNER`; ar and tr stay `DRAFT_NEEDS_NATIVE_REVIEW`.

## iOS (apps/ios/App/SimCompanion/<lang>.lproj: Shell.strings, Shell.stringsdict, InfoPlist.strings)
| App | Language | lproj | Status | Reviewer | Date | Notes |
|---|---|---|---|---|---|---|
| iOS | en | en | SOURCE | — | — | Source; written in U4 (2026-12-06); English copy review by a person pending |
| iOS | ar | ar | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | Drafted in U4; Modern Standard Arabic readable in Egypt (owner question); six plural forms |
| iOS | fa | fa | ACCEPTED_BY_OWNER | owner (D28) | 2026-12-06 (drafted); 2026-12-07 (accepted) | Drafted in U4, beside the existing development Localizable.strings (unchanged); accepted as is by the owner on 2026-12-07 (D28), who checks it in use; no text changed; draft header kept until his check is done |
| iOS | tr | tr | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | Drafted in U4; "Linked" as "Bağlantı etkin" (glossary row) |

## Android (apps/android/app/src/main/res/<folder>/strings_shell.xml)
| App | Language | Folder | Status | Reviewer | Date | Notes |
|---|---|---|---|---|---|---|
| Android | en | values | SOURCE | — | — | Source; written in U5 (2026-12-06); English copy review by a person pending |
| Android | ar | values-ar | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | Drafted in U5; Modern Standard Arabic readable in Egypt (owner question); six plural forms |
| Android | fa | values-fa | ACCEPTED_BY_OWNER | owner (D28) | 2026-12-06 (drafted); 2026-12-07 (accepted) | Drafted in U5, beside the existing development strings.xml (unchanged); accepted as is by the owner on 2026-12-07 (D28), who checks it in use; no text changed; draft header kept until his check is done |
| Android | tr | values-tr | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | Drafted in U5; "Linked" as "Bağlantı etkin" (glossary row) |

## Glossary (docs/l10n/GLOSSARY.md)
| App | Language | File | Status | Reviewer | Date | Notes |
|---|---|---|---|---|---|---|
| both | en | GLOSSARY.md | SOURCE | — | — | English copy review by a person pending |
| both | ar | GLOSSARY.md | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | Modern Standard Arabic readable in Egypt (owner question) |
| both | fa | GLOSSARY.md | ACCEPTED_BY_OWNER | owner (D28) | 2026-12-06 (drafted); 2026-12-07 (accepted) | Accepted with the fa tables on 2026-12-07 (D28), checked in use. "Linked" re-drafted with پیوند, as the Persian development strings say for "link" (not متصل, the usual "connected"): the owner's check in use confirms it or not |
| both | tr | GLOSSARY.md | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | "Linked" re-drafted as the phrase "Bağlantı etkin" (not "Bağlı", the usual "connected"); Turkish uses bağlantı for both link and connection: reviewer decides |

## How a review is recorded
1. The reviewer reads the language's files in context (a debug build, or the optional U12 screenshot set that a person
   makes on their own Mac with `scripts/ci/ios-ui-screenshots.sh`; CI takes no screenshots, owner decision D28 of
   2026-12-07) and the glossary column.
2. Corrections go into the glossary first, then into the string tables, in one commit.
3. The row moves to `REVIEWED` with the reviewer's name or role (no contact details) and the date; the draft header is
   removed from that language's files in the same commit; `scripts/check-l10n.py` must still pass.
