# TRUST STORE iOS Companion (SwiftUI Source)

هذا المجلد يحتوي على الكود المصدري الكامل لتطبيق **TRUST STORE Companion** الخاص بأجهزة iPhone/iPad بلغة Swift / SwiftUI (يعمل على iOS 15+).

## الميزات المدمجة:
- مقصور أمنياً على حلقة `127.0.0.1:8765` (لا يستمع على شبكة الواي فاي المحلية).
- يقبل الاستيراد من التطبيق المكتبي عبر الترويسة المشفرة `X-TS-Token` (رمز الاقتران المعروض داخل التطبيق).
- يدعم بث واستيراد **الصور والفيديوهات (حتى 2 GB)** وإنشاء الألبومات تلقائياً داخل ألبوم الكاميرا.

## طريقة البناء والتوقيع التلقائي للمحل:
1. على جهاز Mac مع Xcode 15+ (مرة واحدة فقط لإنشاء الحزمة الخام):
   - أنشئ مشروع iOS App جديداً باسم `TrustStoreCompanion` بالمعرّف `com.truststore.companion`.
   - استبدل ملفات المشروع بـ:
     - `TrustStoreCompanionApp.swift`
     - `UsbHttpServer.swift`
     - `DeviceTelemetryView.swift`
     - `Info.plist`
   - اختر **Product → Archive → Distribute App → Debugging / Ad-Hoc** لتصدير `TrustStoreHelper.ipa`.
2. التوقيع والتثبيت التلقائي على أي جهاز iPhone داخل **TRUST STORE v3.0**:
   - ضع ملف `TRUST_STORE_Helper.ipa` في `App_v3/bin/TRUST_STORE_Helper.ipa` (أو اختر مساره من الواجهة).
   - احفظ شهادة المحل (`.p12` وكلمة السر و`.mobileprovision`) مرة واحدة داخل التبويب — يتم حفظها مشفرة محلياً بواسطة **Windows DPAPI**.
   - اضغط **«توقيع وتثبيت المساعد تلقائياً»**: يقوم النظام بتوقيع الحزمة بالذاكرة عبر `zsign` بدون كشف كلمة السر، ثم تثبيتها فوراً عبر `ideviceinstaller`.

## بناء الحزمة عبر GitHub Actions (بدون جهاز Mac)

سير العمل `.github/workflows/build-ios-companion.yml` يبني `TRUST_STORE_Helper.ipa` على `macos-latest` عند كل دفع إلى `main` أو عند التشغيل اليدوي.

1. افتح تبويب **Actions** في مستودع GitHub ← **Build iOS Companion IPA** ← **Run workflow**.
2. بعد نجاح المهمة نزّل الأثر **`TRUST_STORE_Helper-ipa`** من قسم **Artifacts** ثم فك ضغطه للحصول على `TRUST_STORE_Helper.ipa`.
3. انسخ الملف إلى `App_v3/bin/TRUST_STORE_Helper.ipa` في مساحة عمل TRUST STORE.
4. أعد تشغيل TRUST STORE؛ وأثناء أول استيراد USB سيكتشف تغيّر تاريخ الحزمة ويعيد تثبيت المساعد المحدّث.

**التوقيع:**
- بدون أي أسرار: تُبنى الحزمة **غير موقّعة** (unsigned)، وهذا هو الافتراضي لأن TRUST STORE يوقّعها بحساب Apple ID للمستخدم عند التثبيت عبر USB.
- لتوقيعها داخل CI: أضف الأسرار `IOS_CERTIFICATE_P12_BASE64` و`IOS_CERTIFICATE_PASSWORD` و`IOS_PROVISIONING_PROFILE_BASE64` و`IOS_TEAM_ID` (واختيارياً `IOS_SIGNING_IDENTITY`). إذا أضفت جزءاً منها فقط ستفشل المهمة برسالة واضحة بدل بناء حزمة خاطئة.

