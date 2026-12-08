# Glossary for the D17 product screens

Status: **DOCUMENTED** (step U0, 2026-12-06, under D21). English is the source. The three translated columns are
**DRAFT 2026-12-06, machine-drafted for D17, NEEDS NATIVE REVIEW (ar, fa, tr)**; Persian is accepted by the owner as
it is (D28) and checked in use, Arabic and Turkish need a native reviewer. The review state of each language is in
`docs/l10n/REVIEW.md`. A reviewer may change any draft term; the change then goes into this file first and into the
string tables after. The columns of Simplified Chinese, Bahasa Indonesia and Urdu were removed with those languages
(owner decision D34, 2026-12-07; they stay in the git history).

Scope: the new product screens only (iOS `Shell` table, Android `strings_shell.xml`). The development strings keep
their own wording and are not translated further.

## Rules
- These terms are our own. Phrases that `docs/BACKLOG.md` quotes from the reference app's screens are not used word
  for word (`docs/product/COPY-RULES.md` section 9).
- **Never translated:** "iPhone", "Android", "SIM" (in "SIM card"), "USSD", "Bluetooth" (may be written in the local
  script only where the platform's own UI in that language does so; reviewers decide), the app name.
- **App name:** one key, `app.name`: "2Tell" (owner decision D36; it was the placeholder "SIM Companion" before).
  It is not translated or transliterated in any language; Turkish adds suffixes after an apostrophe (2Tell'i,
  2Tell'de, 2Tell'in, 2Tell'e). Identifiers stay placeholders (D01 open).
- **"Gateway" and "companion" are internal words** and never appear in product copy. The iPhone screens say "your
  Android phone"; the Android screens say "this phone" and "your iPhone".
- Arabic uses ي and ك (U+064A, U+0643). Persian uses ی and ک (U+06CC, U+06A9). Neither uses the Urdu letters ہ
  (U+06C1), ھ (U+06BE) or ے (U+06D2).
- Numbers, codes and phone numbers in examples stay in ASCII digits.
- "Linked" is never drafted with the language's usual word for "connected" (`docs/product/COPY-RULES.md` section 4):
  ar مرتبط (not متصل), fa پیوند (as the Persian development strings already say for "link"; not متصل). Turkish uses
  "bağlantı" for both "link" and "connection", so the draft is the phrase "Bağlantı etkin" rather than the plain status
  word "Bağlı"; the native reviewer decides (`docs/l10n/REVIEW.md`).

## Status and link words
| Key idea | English (source) | ar | fa | tr |
|---|---|---|---|---|
| Linked (status) | Linked | مرتبط | پیوند برقرار است | Bağlantı etkin |
| Not linked | Not linked | غير مرتبط | پیوند برقرار نیست | Bağlantı yok |
| Using your saved pairing (detail under Linked) | Using your saved pairing | يستخدم الإقران المحفوظ | با جفت‌سازی ذخیره‌شده | Kayıtlı eşleştirme kullanılıyor |
| Looking for your Android phone | Looking for your Android phone | جارٍ البحث عن هاتف Android | در جست‌وجوی گوشی Android شما | Android telefonunuz aranıyor |
| Can't reach your Android phone | Can't reach your Android phone | تعذّر الوصول إلى هاتف Android | گوشی Android شما در دسترس نیست | Android telefonunuza ulaşılamıyor |
| Reconnecting | Reconnecting | جارٍ إعادة الربط | در حال برقراری دوبارهٔ پیوند | Bağlantı yeniden kuruluyor |
| Link stopped on this iPhone (Stop on the development screens) | Link stopped on this iPhone | الربط متوقف على جهاز iPhone هذا | پیوند در این iPhone متوقف شده است | Bu iPhone'da bağlantı durduruldu |
| Checking with your Android phone (no status received yet) | Checking with your Android phone | جارٍ التحقق من هاتف Android | در حال بررسی با گوشی Android شما | Android telefonunuz kontrol ediliyor |
| Works (pill) | Works | يعمل | کار می‌کند | Çalışıyor |
| In testing (pill) | In testing | قيد الاختبار | در حال آزمایش | Test aşamasında |
| Not yet (pill) | Not yet | ليس بعد | هنوز نه | Henüz yok |
| Not shared by your Android phone | Not shared by your Android phone | لا يشاركه هاتف Android | گوشی Android شما این را به اشتراک نمی‌گذارد | Android telefonunuz bunu paylaşmıyor |

## Devices and pairing
| Key idea | English (source) | ar | fa | tr |
|---|---|---|---|---|
| Android phone | Android phone | هاتف Android | گوشی Android | Android telefon |
| iPhone | iPhone | iPhone | iPhone | iPhone |
| this phone (on the Android screens) | this phone | هذا الهاتف | این گوشی | bu telefon |
| pair (verb, button) | Pair | إقران | جفت کردن | Eşleştir |
| pairing (noun) | pairing | الإقران | جفت‌سازی | eşleştirme |
| pair again | Pair again | أعِد الإقران | دوباره جفت کنید | Yeniden eşleştir |
| pairing code (the QR the Android phone shows) | pairing code | رمز الإقران | کد جفت‌سازی | eşleştirme kodu |
| scan | Scan | مسح ضوئي | اسکن | Tara |
| set up | Set up | إعداد | راه‌اندازی | Kur |
| forget this phone | Forget this phone | نسيان هذا الهاتف | فراموش کردن این گوشی | Bu telefonu unut |
| SIM card | SIM card | شريحة SIM | سیم‌کارت | SIM kart |
| battery | Battery | البطارية | باتری | Pil |
| signal | Signal | الإشارة | سیگنال | Sinyal |

## Features and screens
| Key idea | English (source) | ar | fa | tr |
|---|---|---|---|---|
| Calls (tab) | Calls | المكالمات | تماس‌ها | Aramalar |
| Contacts (tab) | Contacts | جهات الاتصال | مخاطبان | Kişiler |
| Messages (tab) | Messages | الرسائل | پیام‌ها | Mesajlar |
| Settings (tab) | Settings | الإعدادات | تنظیمات | Ayarlar |
| Keypad | Keypad | لوحة الأرقام | صفحه‌کلید | Tuş takımı |
| call history | call history | سجل المكالمات | سابقهٔ تماس‌ها | arama geçmişi |
| call audio | call audio | صوت المكالمة | صدای تماس | arama sesi |
| copied data | Copied data | البيانات المنسوخة | داده‌های کپی‌شده | Kopyalanan veriler |
| sample phone (demo mode) | Sample phone | هاتف تجريبي | گوشی نمونه | Örnek telefon |
| made-up data (in the sample banner) | made-up data | بيانات وهمية | داده‌های ساختگی | uydurma veriler |
| Exit (leave the sample phone) | Exit | خروج | خروج | Çık |
| guided tour | Guided tour | جولة إرشادية | گشت راهنما | Rehberli tur |
| help | Help | المساعدة | راهنما | Yardım |
| Preview (the iPhone's tag 3) | Preview | معاينة | پیش‌نمایش | Önizleme |
| new design | New design | التصميم الجديد | طراحی جدید | Yeni tasarım |
| development screens | Development screens | شاشات التطوير | صفحه‌های توسعه | Geliştirme ekranları |

## Fixed sentences (one catalogue entry each, never assembled from parts)
| Key idea | English (source) |
|---|---|
| Call note (keypad, recents, call screen) | Calls go out on your Android phone's SIM. For now you talk on the Android phone. |
| Call audio row | Call audio on this iPhone: not yet. You talk on the Android phone. |
| Sample banner | Sample phone · made-up data |
| Sample banner, accessibility label | Sample phone with made-up data. Exit sample phone |
| Sample action result | Sample phone: nothing was sent |
| Copying note | In this test build, copying starts by itself once the phones are linked. Copies stay only in this app's memory, and closing the app removes them. |
| Emergency | For emergencies use this iPhone's own Phone app. |
| Device details not available | Not shared by this version yet |
| Pair step 1 (iPhone setup; the gateway app and button names) | On your Android phone, open 2Tell, then tap Pair an iPhone (owner handover 2026-12-08: the icon opens the new design). |

The translations of the fixed sentences are written with the string tables (U4, U5) and follow these terms.

## Not used
| Word or phrase | Why |
|---|---|
| "encrypted", "secure", and their translations, as a status | Owner question pending (RA-001 limits secure-link claims) |
| "Connected" as the status word, and its usual translation (متصل, Bağlı) | Part of a phrase BACKLOG quotes from the reference screens; "Linked" is ours, in every language (rules above) |
| "sample data" with "Leave" | Quoted from the reference screens; ours is "Sample phone · made-up data" with "Exit" |
| "Trouble pairing? Share log" | Quoted from the reference screens; ours is "Pairing help" |
| "Step 1 of 2" | Quoted from the reference screens; ours is "Setup 1 of 2" |
| "full calling", "HD", "unlimited" | `docs/product/COPY-RULES.md` section 2 |
| "gateway", "companion", "LK1", "Noise", "GATT", "L2CAP" | Internal words |
