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
  stay bundled in Release: the owner keeps the seven languages as they are (D28, see "Languages" below).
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
development tables generated for ar, zh-Hans, id, tr and ur (U4) are not translations and are not reviewed here.

Reviewer: who reviews ar, zh-Hans, id, tr and ur is an open owner question. fa: accepted by the owner on 2026-12-07
(D28), who checks it in use.

Languages: exactly the seven the owner listed in his D17 request: English (en), Arabic (Egypt) (ar), Simplified
Chinese (zh-Hans), Bahasa Indonesia (id), Persian (fa), Turkish (tr) and Urdu (ur). On 2026-12-07 (D28) the owner kept
them as they are: none is added or removed, and all seven stay bundled as they are now, in Debug and Release
(«نه فقط همون زبان هایی که قبلا بهت گفتم», "no, only the languages I told you before"). fa is `ACCEPTED_BY_OWNER`;
ar, zh-Hans, id, tr and ur stay `DRAFT_NEEDS_NATIVE_REVIEW`.

## iOS (apps/ios/App/SimCompanion/<lang>.lproj: Shell.strings, Shell.stringsdict, InfoPlist.strings)
| App | Language | lproj | Status | Reviewer | Date | Notes |
|---|---|---|---|---|---|---|
| iOS | en | en | SOURCE | — | — | Source; written in U4 (2026-12-06); English copy review by a person pending |
| iOS | ar | ar | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | Drafted in U4; Modern Standard Arabic readable in Egypt (owner question); six plural forms |
| iOS | zh-Hans | zh-Hans | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | Drafted in U4; "Linked" as 已关联 (glossary row) |
| iOS | id | id | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | Drafted in U4 |
| iOS | fa | fa | ACCEPTED_BY_OWNER | owner (D28) | 2026-12-06 (drafted); 2026-12-07 (accepted) | Drafted in U4, beside the existing development Localizable.strings (unchanged); accepted as is by the owner on 2026-12-07 (D28), who checks it in use; no text changed; draft header kept until his check is done |
| iOS | tr | tr | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | Drafted in U4; "Linked" as "Bağlantı etkin" (glossary row) |
| iOS | ur | ur | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | Drafted in U4; Urdu letters ی ک ہ ھ ے; "Linked" as لنک شدہ (glossary row) |

## Android (apps/android/app/src/main/res/<folder>/strings_shell.xml)
| App | Language | Folder | Status | Reviewer | Date | Notes |
|---|---|---|---|---|---|---|
| Android | en | values | SOURCE | — | — | Source; written in U5 (2026-12-06); English copy review by a person pending |
| Android | ar | values-ar | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | Drafted in U5; Modern Standard Arabic readable in Egypt (owner question); six plural forms |
| Android | zh-Hans | values-b+zh+Hans | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | Drafted in U5; "Linked" as 已关联 (glossary row) |
| Android | id | values-in | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | Drafted in U5; Android reads Locale `id` from values-in |
| Android | fa | values-fa | ACCEPTED_BY_OWNER | owner (D28) | 2026-12-06 (drafted); 2026-12-07 (accepted) | Drafted in U5, beside the existing development strings.xml (unchanged); accepted as is by the owner on 2026-12-07 (D28), who checks it in use; no text changed; draft header kept until his check is done |
| Android | tr | values-tr | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | Drafted in U5; "Linked" as "Bağlantı etkin" (glossary row) |
| Android | ur | values-ur | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | Drafted in U5; Urdu letters ی ک ہ ھ ے; "Linked" as لنک شدہ (glossary row) |

## Glossary (docs/l10n/GLOSSARY.md)
| App | Language | File | Status | Reviewer | Date | Notes |
|---|---|---|---|---|---|---|
| both | en | GLOSSARY.md | SOURCE | — | — | English copy review by a person pending |
| both | ar | GLOSSARY.md | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | Modern Standard Arabic readable in Egypt (owner question) |
| both | zh-Hans | GLOSSARY.md | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | "Linked" re-drafted as 已关联 (not 已连接, the usual "connected"; COPY-RULES section 4): confirm it reads naturally |
| both | id | GLOSSARY.md | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | |
| both | fa | GLOSSARY.md | ACCEPTED_BY_OWNER | owner (D28) | 2026-12-06 (drafted); 2026-12-07 (accepted) | Accepted with the fa tables on 2026-12-07 (D28), checked in use. "Linked" re-drafted with پیوند, as the Persian development strings say for "link" (not متصل, the usual "connected"): the owner's check in use confirms it or not |
| both | tr | GLOSSARY.md | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | "Linked" re-drafted as the phrase "Bağlantı etkin" (not "Bağlı", the usual "connected"); Turkish uses bağlantı for both link and connection: reviewer decides |
| both | ur | GLOSSARY.md | DRAFT_NEEDS_NATIVE_REVIEW | — | 2026-12-06 (drafted) | "Linked" re-drafted as لنک شدہ (not منسلک, the usual "connected"): confirm the loan word reads naturally. "Saved pairing" re-drafted 2026-12-07 as محفوظ شدہ جوڑا, and "Your iPhone is saved on this phone" as محفوظ کر لیا گیا ہے (review HC2-2): the bare adjective محفوظ reads first as "safe / secure", a security claim the status copy must not make (COPY-RULES section 2, RA-001); confirm the participle reads as "saved" |

## How a review is recorded
1. The reviewer reads the language's files in context (a debug build, or the optional U12 screenshot set that a person
   makes on their own Mac with `scripts/ci/ios-ui-screenshots.sh`; CI takes no screenshots, owner decision D28 of
   2026-12-07) and the glossary column.
2. Corrections go into the glossary first, then into the string tables, in one commit.
3. The row moves to `REVIEWED` with the reviewer's name or role (no contact details) and the date; the draft header is
   removed from that language's files in the same commit; `scripts/check-l10n.py` must still pass.
