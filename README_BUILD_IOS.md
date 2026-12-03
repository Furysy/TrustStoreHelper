# TRUST STORE iOS Companion (SwiftUI Source)

هذا المجلد يحتوي على الكود المصدري الكامل لتطبيق **TRUST STORE Companion** الخاص بأجهزة iPhone/iPad بلغة Swift / SwiftUI (يعمل على iOS 15+).

## الميزات المدمجة:
- مقصور أمنياً على حلقة `127.0.0.1:8765` (لا يستمع على شبكة الواي فاي المحلية).
- زر تفعيل مؤقت **«السماح باستيراد الوسائط عبر USB (10 دقائق)»** أو الترويسة المشفرة `X-TS-Token`.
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
   - ضع ملف `TrustStoreHelper.ipa` في `App_v3/bin/TrustStoreHelper.ipa` (أو اختر مساره من الواجهة).
   - احفظ شهادة المحل (`.p12` وكلمة السر و`.mobileprovision`) مرة واحدة داخل التبويب — يتم حفظها مشفرة محلياً بواسطة **Windows DPAPI**.
   - اضغط **«توقيع وتثبيت المساعد تلقائياً»**: يقوم النظام بتوقيع الحزمة بالذاكرة عبر `zsign` بدون كشف كلمة السر، ثم تثبيتها فوراً عبر `ideviceinstaller`.
