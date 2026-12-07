# Glossary for the D17 product screens

Status: **DOCUMENTED** (step U0, 2026-12-06, under D21). English is the source. The six translated columns are
**DRAFT 2026-12-06, machine-drafted for D17, NEEDS NATIVE REVIEW (ar, zh-Hans, id, fa, tr, ur)**. None of them is
reviewed; the review state of each language is in `docs/l10n/REVIEW.md`. A reviewer may change any draft term; the
change then goes into this file first and into the string tables after.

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
- Arabic uses ي and ك (U+064A, U+0643). Persian and Urdu use ی and ک (U+06CC, U+06A9). Urdu uses ہ (U+06C1), ھ
  (U+06BE) and ے (U+06D2) where Urdu spelling needs them.
- Numbers, codes and phone numbers in examples stay in ASCII digits.
- "Linked" is never drafted with the language's usual word for "connected" (`docs/product/COPY-RULES.md` section 4):
  ar مرتبط (not متصل), zh-Hans 关联 (not 连接), id tertaut (not terhubung), fa پیوند (as the Persian development strings
  already say for "link"; not متصل), ur لنک (not منسلک). Turkish uses "bağlantı" for both "link" and "connection", so
  the draft is the phrase "Bağlantı etkin" rather than the plain status word "Bağlı"; the native reviewer decides
  (`docs/l10n/REVIEW.md`).

## Status and link words
| Key idea | English (source) | ar | zh-Hans | id | fa | tr | ur |
|---|---|---|---|---|---|---|---|
| Linked (status) | Linked | مرتبط | 已关联 | Tertaut | پیوند برقرار است | Bağlantı etkin | لنک شدہ |
| Not linked | Not linked | غير مرتبط | 未关联 | Tidak tertaut | پیوند برقرار نیست | Bağlantı yok | لنک نہیں |
| Using your saved pairing (detail under Linked) | Using your saved pairing | يستخدم الإقران المحفوظ | 正在使用已保存的配对 | Memakai pemasangan yang tersimpan | با جفت‌سازی ذخیره‌شده | Kayıtlı eşleştirme kullanılıyor | محفوظ شدہ جوڑا استعمال ہو رہا ہے |
| Looking for your Android phone | Looking for your Android phone | جارٍ البحث عن هاتف Android | 正在查找你的 Android 手机 | Mencari ponsel Android Anda | در جست‌وجوی گوشی Android شما | Android telefonunuz aranıyor | آپ کا Android فون تلاش ہو رہا ہے |
| Can't reach your Android phone | Can't reach your Android phone | تعذّر الوصول إلى هاتف Android | 无法连接你的 Android 手机 | Ponsel Android Anda tidak terjangkau | گوشی Android شما در دسترس نیست | Android telefonunuza ulaşılamıyor | آپ کے Android فون تک رسائی نہیں ہو رہی |
| Reconnecting | Reconnecting | جارٍ إعادة الربط | 正在重新关联 | Menautkan ulang | در حال برقراری دوبارهٔ پیوند | Bağlantı yeniden kuruluyor | دوبارہ لنک ہو رہا ہے |
| Link stopped on this iPhone (Stop on the development screens) | Link stopped on this iPhone | الربط متوقف على جهاز iPhone هذا | 此 iPhone 上的关联已停止 | Tautan dihentikan di iPhone ini | پیوند در این iPhone متوقف شده است | Bu iPhone'da bağlantı durduruldu | اس iPhone پر لنک رکا ہوا ہے |
| Checking with your Android phone (no status received yet) | Checking with your Android phone | جارٍ التحقق من هاتف Android | 正在向你的 Android 手机确认 | Memeriksa dengan ponsel Android Anda | در حال بررسی با گوشی Android شما | Android telefonunuz kontrol ediliyor | آپ کے Android فون سے تصدیق ہو رہی ہے |
| Works (pill) | Works | يعمل | 可用 | Berfungsi | کار می‌کند | Çalışıyor | کام کرتا ہے |
| In testing (pill) | In testing | قيد الاختبار | 测试中 | Dalam pengujian | در حال آزمایش | Test aşamasında | آزمائش میں |
| Not yet (pill) | Not yet | ليس بعد | 暂不可用 | Belum tersedia | هنوز نه | Henüz yok | ابھی نہیں |
| Not shared by your Android phone | Not shared by your Android phone | لا يشاركه هاتف Android | 你的 Android 手机未共享 | Tidak dibagikan oleh ponsel Android Anda | گوشی Android شما این را به اشتراک نمی‌گذارد | Android telefonunuz bunu paylaşmıyor | آپ کا Android فون یہ شیئر نہیں کرتا |

## Devices and pairing
| Key idea | English (source) | ar | zh-Hans | id | fa | tr | ur |
|---|---|---|---|---|---|---|---|
| Android phone | Android phone | هاتف Android | Android 手机 | ponsel Android | گوشی Android | Android telefon | Android فون |
| iPhone | iPhone | iPhone | iPhone | iPhone | iPhone | iPhone | iPhone |
| this phone (on the Android screens) | this phone | هذا الهاتف | 此手机 | ponsel ini | این گوشی | bu telefon | یہ فون |
| pair (verb, button) | Pair | إقران | 配对 | Pasangkan | جفت کردن | Eşleştir | جوڑا بنائیں |
| pairing (noun) | pairing | الإقران | 配对 | pemasangan | جفت‌سازی | eşleştirme | جوڑا بنانا |
| pair again | Pair again | أعِد الإقران | 重新配对 | Pasangkan lagi | دوباره جفت کنید | Yeniden eşleştir | دوبارہ جوڑا بنائیں |
| pairing code (the QR the Android phone shows) | pairing code | رمز الإقران | 配对码 | kode pemasangan | کد جفت‌سازی | eşleştirme kodu | جوڑا بنانے کا کوڈ |
| scan | Scan | مسح ضوئي | 扫描 | Pindai | اسکن | Tara | اسکین کریں |
| set up | Set up | إعداد | 开始设置 | Siapkan | راه‌اندازی | Kur | سیٹ اپ کریں |
| forget this phone | Forget this phone | نسيان هذا الهاتف | 忘记此手机 | Lupakan ponsel ini | فراموش کردن این گوشی | Bu telefonu unut | یہ فون بھول جائیں |
| SIM card | SIM card | شريحة SIM | SIM 卡 | kartu SIM | سیم‌کارت | SIM kart | SIM کارڈ |
| battery | Battery | البطارية | 电池 | Baterai | باتری | Pil | بیٹری |
| signal | Signal | الإشارة | 信号 | Sinyal | سیگنال | Sinyal | سگنل |

## Features and screens
| Key idea | English (source) | ar | zh-Hans | id | fa | tr | ur |
|---|---|---|---|---|---|---|---|
| Calls (tab) | Calls | المكالمات | 通话 | Panggilan | تماس‌ها | Aramalar | کالز |
| Contacts (tab) | Contacts | جهات الاتصال | 联系人 | Kontak | مخاطبان | Kişiler | رابطے |
| Messages (tab) | Messages | الرسائل | 信息 | Pesan | پیام‌ها | Mesajlar | پیغامات |
| Settings (tab) | Settings | الإعدادات | 设置 | Pengaturan | تنظیمات | Ayarlar | ترتیبات |
| Keypad | Keypad | لوحة الأرقام | 拨号键盘 | Papan tombol | صفحه‌کلید | Tuş takımı | کی پیڈ |
| call history | call history | سجل المكالمات | 通话记录 | riwayat panggilan | سابقهٔ تماس‌ها | arama geçmişi | کال ہسٹری |
| call audio | call audio | صوت المكالمة | 通话音频 | audio panggilan | صدای تماس | arama sesi | کال کی آواز |
| copied data | Copied data | البيانات المنسوخة | 已复制的数据 | Data yang disalin | داده‌های کپی‌شده | Kopyalanan veriler | کاپی شدہ ڈیٹا |
| sample phone (demo mode) | Sample phone | هاتف تجريبي | 示例手机 | Ponsel contoh | گوشی نمونه | Örnek telefon | نمونہ فون |
| made-up data (in the sample banner) | made-up data | بيانات وهمية | 虚构数据 | data rekaan | داده‌های ساختگی | uydurma veriler | فرضی ڈیٹا |
| Exit (leave the sample phone) | Exit | خروج | 退出 | Keluar | خروج | Çık | باہر نکلیں |
| guided tour | Guided tour | جولة إرشادية | 引导浏览 | Tur panduan | گشت راهنما | Rehberli tur | رہنما ٹور |
| help | Help | المساعدة | 帮助 | Bantuan | راهنما | Yardım | مدد |
| Preview (the iPhone's tag 3) | Preview | معاينة | 预览 | Pratinjau | پیش‌نمایش | Önizleme | پیش منظر |
| new design | New design | التصميم الجديد | 新设计 | Desain baru | طراحی جدید | Yeni tasarım | نیا ڈیزائن |
| development screens | Development screens | شاشات التطوير | 开发界面 | Layar pengembangan | صفحه‌های توسعه | Geliştirme ekranları | ڈیولپمنٹ اسکرینز |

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
| Pair step 1 (iPhone setup; the gateway shortcut and button names) | On your Android phone, touch and hold the 2Tell icon, choose New design (preview), then tap Pair an iPhone. |

The translations of the fixed sentences are written with the string tables (U4, U5) and follow these terms.

## Not used
| Word or phrase | Why |
|---|---|
| "encrypted", "secure", and their translations, as a status | Owner question pending (RA-001 limits secure-link claims) |
| "Connected" as the status word, and its usual translation (متصل, 已连接, terhubung, Bağlı, منسلک) | Part of a phrase BACKLOG quotes from the reference screens; "Linked" is ours, in every language (rules above) |
| "sample data" with "Leave" | Quoted from the reference screens; ours is "Sample phone · made-up data" with "Exit" |
| "Trouble pairing? Share log" | Quoted from the reference screens; ours is "Pairing help" |
| "Step 1 of 2" | Quoted from the reference screens; ours is "Setup 1 of 2" |
| "full calling", "HD", "unlimited" | `docs/product/COPY-RULES.md` section 2 |
| "gateway", "companion", "LK1", "Noise", "GATT", "L2CAP" | Internal words |
