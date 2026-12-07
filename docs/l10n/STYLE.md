# Writing style for the D17 product screens, per language

Status: **DOCUMENTED** (step U0, 2026-12-06, under D21). Applies to the new product screens only (iOS `Shell.strings`,
`Shell.stringsdict`, `InfoPlist.strings`; Android `strings_shell.xml`). Terms come from `docs/l10n/GLOSSARY.md`;
what may be claimed comes from `docs/product/COPY-RULES.md`. Every non-English file is a draft until a native speaker
reviews it (`docs/l10n/REVIEW.md`); no language is recorded as complete before that review (spec §22: "Do not mark an
untranslated string catalog as completed localization").

## 1. All languages
- **Short sentences, second person**, plain words. Say what happens and what to do next. One idea per sentence.
- **No claims** (COPY-RULES section 2): no "full calling", no HD or quality words, no comparisons, no calls "on your
  iPhone". Call copy always says the call goes out on the Android phone's SIM and that, for now, you talk on the Android
  phone. Unverified features say "In testing".
- **No concatenation.** One catalogue entry per sentence. Values go in with positional placeholders (iOS `%1$@`,
  `%2$lld`; Android `%1$s`, `%1$d`), so a translation can reorder them. Never build a sentence from translated parts.
- **Plurals** through `Shell.stringsdict` and `<plurals>` with the language's CLDR categories (en/fa/tr/ur: one, other;
  ar: zero, one, two, few, many, other; zh-Hans/id: other). Never "1 message(s)".
- **No case transforms** in code (`.uppercased()`, `textCase(.uppercase)`, `toUpperCase`), so Turkish İ/ı and other
  scripts stay correct. Write the case you want in the string.
- **Numbers and dates** through locale formatters (counts, times, relative times, dates). Phone numbers, USSD codes,
  one-time codes and the pairing payload always stay in ASCII digits and left-to-right: an LTR environment in fields,
  and LRI…PDI isolates (U+2066 … U+2069) inside sentences. Persian, Arabic-Indic and Latin digits typed into the keypad
  are folded to ASCII for the number only; message text is never changed.
- **Direction of right-to-left text (ar, fa, ur).** The platform lays a text out in the direction of its first strong
  character (Android: Compose's default text direction in a right-to-left layout, TextView's FIRSTSTRONG_RTL), so a
  value that would start with a Latin word ("iPhone شما ...", "Bluetooth ...", "%1$d SIM ...") starts with U+200F
  RIGHT-TO-LEFT MARK (in Android XML `&#x200F;`), or is reworded to start with a word of the language. Code-like Latin
  inside a sentence (a version name such as `0.0.1-p00-dev`, a label such as "SIM 2") sits in an LRI…PDI isolate
  (`&#x2066;…&#x2069;`) and stays left to right; a `%n$s` argument always does. Left-to-right languages carry no
  right-to-left mark. `scripts/check-l10n.py` (class `direction`) and `ShellStringsTest` check this.
- **Names that stay as they are:** iPhone, Android, SIM, USSD, the app name (`app.name`, D01 placeholder).
- **Accessibility labels** are full words, never a code's digits or the QR text.
- **Layout safety:** no fixed text heights, no single-line truncation of titles, room for 30–40% longer text than
  English (Turkish and Indonesian often run longer; Urdu Nastaliq needs more line height).
- **Apostrophes:** in Android XML escape them (`\'`); in `.strings` files use straight or typographic apostrophes as
  the language prefers, consistently within the file.
- **Every translated file carries the draft header**
  `DRAFT 2026-12-06, machine-drafted for D17, NEEDS NATIVE REVIEW (<lang>)` in its first comment, and keeps it until a
  reviewer's row in `docs/l10n/REVIEW.md` says otherwise. In a `.strings` file that comment opens the file. In an XML
  file (`Shell.stringsdict`, which is a plist, and `strings_shell.xml`) nothing may come before the XML declaration
  `<?xml …?>`, not even a comment, so the first comment comes right after the declaration (before or after the plist
  `DOCTYPE`). `scripts/check-l10n.py` looks for the header in that first comment and accepts no later position.

## 2. English (source; `en`, Android `values`)
- One spelling throughout the table. The plan's English uses British spelling ("Open-source licences"), like the rest
  of the repository; the E01 copy review may switch the whole table to US spelling. Sentence case for titles and
  buttons ("Pair again", not "Pair Again").
- Use "Android phone" for the gateway and "this iPhone" when the iPhone is meant; on the Android screens "this phone"
  and "your iPhone".
- Contractions are fine ("Can't reach your Android phone").

## 3. Arabic (`ar`, Android `values-ar`, localeConfig `ar-EG`)
- **Modern Standard Arabic readable in Egypt** (our suggestion; whether to use Egyptian colloquial instead is an owner
  question). Second person; prefer forms without gender marking where Arabic allows (verbal nouns for buttons, such as
  «مسح» or «إقران»); the reviewer decides where a gendered imperative is needed.
- Letters ي and ك (U+064A, U+0643), never Persian ی/ک. Use ة and ى correctly; no tatweel (ـ) for styling.
- Digits for counts, times and dates follow the locale (ar-EG formats Arabic-Indic digits by default); whether Egypt
  should see Western digits is an owner question. Phone numbers and codes stay ASCII.
- Plurals: all six CLDR categories (zero, one, two, few, many, other) in every plural entry, even where two share text.
- Arabic punctuation: ، ؛ ؟ and the Arabic quotation marks « ».
- RTL: the layout mirrors; numbers and Latin words inside a sentence keep their own direction through isolates.

## 4. Simplified Chinese (`zh-Hans`, Android `values-b+zh+Hans`)
- Full-width punctuation (，。？！：；「」 or “”), no spaces between Han characters.
- A space between Han characters and Latin words or numbers (iPhone、Android、SIM), as Apple's and Google's zh-Hans
  interfaces write it ("你的 Android 手机").
- "你" (not "您") for a friendly, consistent tone; reviewers may change it in the glossary for the whole table.
- Short labels: two-character labels may wrap but must never be truncated.
- No plural forms: one `other` entry.

## 5. Bahasa Indonesia (`id`, Android `values-in`, localeConfig `id`)
- Concise and polite: "Anda" for "you", imperative verbs for buttons ("Pindai", "Pasangkan lagi").
- Avoid English loan words when a common Indonesian word exists ("ponsel", not "phone"; "pengaturan", not "settings"),
  except the never-translated names.
- No plural forms: one `other` entry; no reduplication tricks for plurals in fixed text.

## 6. Persian (`fa`, Android `values-fa`)
- Letters ی and ک (U+06CC, U+06A9), never Arabic ي/ك. Use the zero-width non-joiner (U+200C) where Persian spelling
  needs it (می‌شود، جفت‌سازی، پیام‌ها).
- Digits follow the locale (Persian digits in counts, times and dates); phone numbers and codes stay ASCII.
- Polite plural "شما" for "you"; neutral formal register as in the existing development strings in `fa.lproj`.
- Terms consistent with the existing Persian development strings where the meaning is the same (e.g. «جفت‌سازی»).
- Persian punctuation: ، ؛ ؟ and « ».
- Plurals: one, other.

## 7. Turkish (`tr`, Android `values-tr`)
- Formal "siz" forms ("telefonunuz"), imperative for buttons ("Tara", "Yeniden eşleştir").
- **No case transforms**; write İ/ı exactly. Suffixes on proper nouns take an apostrophe ("iPhone'unuz"); write
  "Android telefonunuz" rather than a suffix on "Android".
- Plurals: one, other (Turkish uses the singular noun after numbers; the `one`/`other` split is still filled).

## 8. Urdu (`ur`, Android `values-ur`)
- Letters ی ک ہ ھ ے as Urdu spells them (U+06CC, U+06A9, U+06C1, U+06BE, U+06D2), never Arabic ي/ك or Persian-only
  forms where Urdu differs.
- Nastaliq-safe: no fixed heights, no clipping; Android applies line height × 1.25 for ar/fa/ur; iOS uses Dynamic Type
  without `lineLimit(1)` on titles.
- Polite "آپ" for "you".
- English technical loans are common in Urdu phone UIs (اسکین، سیٹ اپ); prefer the form a native reviewer marks as
  natural.
- Plurals: one, other.

## 9. Checks (when the string tables exist)
- `python3 -I scripts/check-l10n.py` (U4 for iOS, U5 for Android): key parity across the seven languages, placeholder
  count/type/order parity, CLDR plural categories, no empty values, valid syntax, Android apostrophe escaping, draft
  headers against `docs/l10n/REVIEW.md` (in the first comment; in XML files right after the XML declaration),
  Arabic-script letter variants per language, no English left in a translation except an allowlist (SIM, USSD,
  iPhone, Android), the English deny-list from COPY-RULES, and the direction of each value (section 1: ar, fa and ur
  values start right to left, `%n$s` and "Latin word + number" isolated, isolates closed; LTR languages start left to
  right).
- Linux `ShellCatalogTests` (U4): every `ShellKey` in all seven `Shell.strings`.
- Robolectric `ShellStringsTest` (U5): every `shell_` id resolves in all seven locales, including Locale `id` →
  `values-in` and zh-CN / zh-SG → `values-b+zh+Hans`; plural quantities; RTL layout direction for ar, fa and ur, the
  app's `android:supportsRtl`, every ar/fa/ur value right to left by `TextDirectionHeuristics.FIRSTSTRONG_RTL` (and
  every other value left to right), and the version name and "SIM 2" kept in order inside right-to-left text.
