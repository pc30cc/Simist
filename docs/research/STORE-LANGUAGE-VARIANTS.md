# Store research: a Persian-only twin of the multilingual app

- **Question (owner).** Can we publish two apps from the same codebase with the same features, one Persian-only and
  one with all seven D28 languages (English, Arabic (Egypt), Simplified Chinese, Bahasa Indonesia, Persian, Turkish,
  Urdu), without the stores objecting?
- **Status:** research note, 2026-12-07. Decides nothing; changes no code. Background: ADR-0014 section 4 (Apple 4.3,
  Google Play Repetitive Content).
- **Outcome (owner decision D34, 2026-12-07, after this note):** «ترکی انگلیسی فارسی عربی کافیه», "Turkish, English,
  Persian, Arabic is enough". Both apps now ship English, Arabic, Persian and Turkish only; Simplified Chinese, Bahasa
  Indonesia and Urdu were removed (branch `claude/d34-languages`). The note below is kept as it was written, with the
  seven D28 languages.
- **Labels.** **[C]** confirmed in a source fetched on 2026-12-07 (section 5). **[I]** our inference. **[U]** unknown.
- **Limits.** `cafebazaar.ir`, `developers.cafebazaar.ir`, `myket.ir`, `developer.myket.ir` and `play.google.com`
  were refused by this session's network policy (proxy 403 or DNS failure in the fetch tool), so **no Cafe Bazaar or
  Myket page was read** and nothing below quotes them. A web search (not a fetch) gave page titles, URLs and a
  search-engine summary, listed in section 3 for the owner to check; all of it is [U].

## 1. Answer table

| Question | App Store | Google Play | Cafe Bazaar | Myket |
|---|---|---|---|---|
| Persian store listing (name, description) | **No.** Persian is not among the 50 App Store localizations [C] | **Yes:** `fa`, `fa-AE`, `fa-AF`, `fa-IR` [C] | [U] (not fetched) | [U] (not fetched) |
| Urdu store listing | **Yes:** Urdu, shortcode `ur-PK` [C] | **Yes:** `ur` [C] | [U] | [U] |
| Arabic (Egypt) listing | Only one "Arabic" (`ar-SA`); no Egyptian variant [C] | Only "Arabic – ar" [C] | [U] | [U] |
| Simplified Chinese, Indonesian, Turkish | Yes: `zh-Hans`, `id`, `tr` [C] | Yes: `zh-CN`, `id`, `tr-TR` [C] | [U] | [U] |
| Iran a store region | Iran is not among the 175 countries or regions in L1's table [C] | Not checked: `play.google.com` blocked [U] | Iranian store [I] | Iranian store [I] |
| Rule against near-identical apps | 4.3(a) "Don't create multiple Bundle IDs of the same app" [C] | Repetitive Content: "multiple apps with highly similar functionality, content, and user experience" [C] | [U] | [U] |
| Rule that names language-only variants | None in 4.3; only 2.4.5(ix), Mac App Store: all languages in one bundle [C] | None in the policy; the help pages steer language to translations of one app [C] | [U] | [U] |
| SMS / call-log rules | not asked | Permissions Declaration (ADR-0014 4.2, S12; not re-fetched here) | [U] | [U] |
| Account types, registration | not asked (ADR-0014 4.1, B4) | not asked (ADR-0014 4.2, B11–B13) | [U] | [U] |
| **Persian-only twin accepted?** | **Unlikely** [I] | **Unlikely; account risk** [I] | [U] | [U] |

## 2. Apple and Google: what the pages say

**Q1 Apple.** App Store localizations page (L1): "Your app's metadata appears to the customers, and you can localize it
in the following languages and locales: Arabic, Bangla, Catalan, Chinese (Simplified), Chinese (Traditional), Croatian,
Czech, Danish, Dutch, English (Australia), English (Canada), English (U.K.), English (U.S.), Finnish, French, French
(Canada), German, Greek, Gujarati, Hebrew, Hindi, Hungarian, Indonesian, Italian, Japanese, Kannada, Korean, Malay,
Malayalam, Marathi, Norwegian, Odia, Polish, Portuguese (Brazil), Portuguese (Portugal), Punjabi, Romanian, Russian,
Slovak, Slovenia, Spanish (Mexico), Spanish (Spain), Swedish, Tamil, Telugu, Thai, Turkish, Ukrainian, Urdu,
Vietnamese." [C] Persian/Farsi is absent [C]; Urdu is present (and listed for Pakistan and India) [C]. The API shortcode
table (L2) lists the same 50 with "Urdu ur-PK" and no `fa` [C]. Name and Subtitle are marked "Localized" (L3) [C];
Description "is required and can be localized" (L4) [C]. "You can use an app name for one app per localization." (L5)
[C]
- So a Persian-only iPhone app cannot have a Persian store listing; its name and description would have to be in one of
  the 50 languages [I]. Whether App Review accepts Persian text typed into, say, the English field is [U].
- The app's own screens can still be Persian (bundle localization is separate from store metadata) [I].

**Q2 Google Play.** Translate and localize your app (L7): "If you're adding your own translations, you can do so in the
following languages: … Persian – fa / Persian – fa-AE / Persian – fa-AF / Persian – fa-IR … Urdu – ur" [C], and "If a
user's language preference matches the translation languages you've added, they'll see the translated version of your
app." [C]

**Q5 Language-only variants.**
- Apple 4.3(a) (L6): "Don't create multiple Bundle IDs of the same app (…). If your app has different versions for
  specific locations, sports teams, universities, etc., consider submitting a single app and providing the variations
  using in-app purchase." [C] Language is not named; "etc." leaves it to App Review [I].
- Apple 2.4.5(ix) (L6), which applies to "Apps distributed via the Mac App Store": "Apps must contain all language and
  localization support in a single app bundle." [C] This is the only fetched store rule that names languages; it does
  not cover iPhone apps by its wording [C], but it shows Apple's view that languages belong in one app [I].
- Google Repetitive Content (L8): "We don't allow apps that merely provide the same experience as other apps already on
  Google Play." Example: "Creating multiple apps with highly similar functionality, content, and user experience." [C]
  The Spam policy text does not mention language or translation [C].
- Google custom store listings (L9): "To deliver store listing and app content based on the user's language preference
  (or language preference-market pairs), consider adding translations for your app." [C]
- Google enforcement (L10): "Repeated or serious violations (…) will result in termination of individual or related
  Google Play Developer accounts." [C]
- Android 13 per-app languages (L11): "A centralized location where users can select a preferred language for each app."
  [C]
- **Reading [I]:** a Persian-only build is a strict subset of the multilingual app (same features, same Persian UI).
  Nothing in either store exempts language variants, so a reviewer is likely to see the twin as "multiple Bundle IDs of
  the same app" (Apple) and as "highly similar functionality, content, and user experience" (Google).

## 3. Cafe Bazaar and Myket (Q3, Q4): not fetched

Every question (duplicate apps, SMS and call-log apps, personal or company accounts and registration documents) is
**[U]** for both stores. A web search returned these pages by title; the owner, or a later session that may reach
these hosts, should read them:
- Cafe Bazaar: publishing rules `https://developers.cafebazaar.ir/fa/app-publish-guidelines/rules`, printable version
  `https://developers.cafebazaar.ir/en/app-publish-guidelines/app-publish-guidelines-print/`, Content
  `…/en/app-publish-guidelines/rules/content`, Users Privacy `…/rules/privacy`, Deceptive Behavior
  `…/rules/deceptive-behavior`, sign-up `https://developers.cafebazaar.ir/fa/guidelines/getting-started/sign-up`,
  contract `…/fa/guidelines/getting-started/contract`.
- Myket: Content Publishing Policy `https://myket.ir/kb/en/pages/content-publishing-policy-2/`, Developer Distribution
  Agreement `https://myket.ir/kb/en/pages/developer-distribution-agreement/`, App Functionality
  `https://myket.ir/docs/en/publishing-rules/publishing/app-performance/`, developer panel guide
  `https://myket.ir/kb/pages/developer-panel-guide-fa/`.
- Search summaries (not the pages) suggested that both stores discourage duplicate content, that Myket mentions SMS
  sending and calling without the user's confirmation, and that Bazaar offers personal (شخص) and company (شرکت)
  accounts with national-ID documents. **All [U]: unverified; do not rely on them.**

## 4. Bottom line for the owner

A Persian-only twin of the multilingual app is **unlikely to be accepted on the App Store** [I] (4.3(a) [C]; Persian is
not an App Store listing language and Iran is not an App Store region [C], so the twin would gain almost nothing there
[I]) and **unlikely on Google Play** [I] (Repetitive Content [C]), where repeated or serious violations can end the
account and accounts Google relates to it [C]. For **Cafe Bazaar and Myket** we have no fetched text; the answer is
unknown until their rules are read [U].

**Safer alternative [I]:** one app per store with all seven languages. The UI follows the device language, with an
in-app or Android 13 per-app language choice so Persian can be picked [C for the Android feature]; on Google Play add
a `fa-IR` store listing [C that it exists] and, if needed, a custom store listing per country; on the App Store use the
listing languages Apple offers. If a Persian-first presentation is wanted in Iranian stores, give the same
multilingual app a Persian listing there, rather than a second app in any one store.

## 5. Sources (all fetched 2026-12-07)

| Id | Source | Fetched with |
|---|---|---|
| L1 | Apple, App Store Connect Help, App Store localizations, https://developer.apple.com/help/app-store-connect/reference/app-information/app-store-localizations | curl |
| L2 | Apple, Managing metadata in your app by using locale shortcodes, https://developer.apple.com/documentation/appstoreconnectapi/managing-metadata-in-your-app-by-using-locale-shortcodes (read as JSON from `/tutorials/data/…json`) | curl |
| L3 | Apple, Required, localizable, and editable properties, https://developer.apple.com/help/app-store-connect/reference/app-information/required-localizable-and-editable-properties | curl |
| L4 | Apple, Platform version information, https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information | curl |
| L5 | Apple, Add a new app, https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app | curl |
| L6 | Apple, App Review Guidelines ("Last Updated: October 16, 2026"), https://developer.apple.com/app-store/review/guidelines/ | curl |
| L7 | Google, Play Console Help, Translate and localize your app, https://support.google.com/googleplay/android-developer/answer/9844778?hl=en | curl |
| L8 | Google, Play Console Help, Spam, https://support.google.com/googleplay/android-developer/answer/9899034?hl=en | curl |
| L9 | Google, Play Console Help, Create custom store listings, https://support.google.com/googleplay/android-developer/answer/9867158?hl=en | curl |
| L10 | Google, Play Console Help, Enforcement Process, https://support.google.com/googleplay/android-developer/answer/9899234?hl=en | curl |
| L11 | Android Developers, Per-app language preferences ("Last updated 2026-12-03 UTC"), https://developer.android.com/guide/topics/resources/app-languages | curl |

**Not fetched (blocked by the session's network policy):** every `cafebazaar.ir` and `myket.ir` page above;
`https://play.google.com/supported-locations` (so whether Google Play serves Iran is [U]).
