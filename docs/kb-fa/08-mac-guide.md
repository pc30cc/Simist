# راهنمای مک

همهٔ کارهای پروژه روی مک فقط داخل `~/simist-work` است.

| مسیر | چیست |
|---|---|
| `~/simist-work/SimCompanion-KB/` | **همین پایگاه دانش** |
| `~/simist-work/SimCompanion-KB/repo/` | نسخهٔ کامل مخزن (همهٔ کد، اسناد، مدارک، تاریخچه) |
| `~/simist-work/SimCompanion-KB/builds/` | میان‌بر به آخرین برنامه‌های ساخته‌شده (iOS و APK) |
| `~/simist-work/src-<commit>/` | کد هر ساخت |
| `~/simist-work/app-<commit>/` | برنامهٔ iOS امضاشدهٔ هر ساخت |
| `~/simist-work/logs/` | لاگ ساخت‌ها و اجراها (لاگ‌های گوشی فقط خطوط برنامهٔ خودمان) |
| `~/simist-work/rust`، `android-ndk` | ابزارهای جداشده (بدون نصب روی سیستم) |

## به‌روزرسانی پایگاه دانش
در ترمینال مک:

```bash
cd ~/simist-work/SimCompanion-KB/repo && git pull
```

پوشهٔ `دانش` (یا `docs/kb-fa` در مخزن) همین فایل‌هاست و با `git pull` به‌روز می‌شود.

## اسکریپت‌های مهم (در `repo/scripts/mac/`)
- `capture-lt1.sh` — ضبط لاگ‌های برنامه از هر دو گوشی (فقط خواندنی).
- `lk1-g1-run.sh` و `lk1-g1-report.py` — اجرای G1 با شما و بررسی آن.
- `build-secure-xcframework.sh`، `build-secure-android.sh` — ساخت کتابخانهٔ رمزنگاری.
هیچ اسکریپتی صفحه را قفل نمی‌کند.
