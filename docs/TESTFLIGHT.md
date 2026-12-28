# النشر على TestFlight

كل الخطوات تعمل من متصفح الهاتف، ولا تحتاج جهاز Mac.

## مرة واحدة

1. **معرّف التطبيق.** في [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list) أنشئ App ID باسم `com.malekalhamwe.nebula`، وفعّل فيه القدرة **Increased Memory Limit**. بدونها يتوقف الأرشيف عند التوقيع، ولا تتسع الذاكرة للنماذج الأكبر.
2. **سجل التطبيق.** في [App Store Connect](https://appstoreconnect.apple.com/apps) أنشئ تطبيقًا جديدًا بالمعرّف نفسه.
3. **الأسرار.** في هذا المستودع: Settings ثم Secrets and variables ثم Actions، وأضف الأسرار الأربعة بالأسماء المستخدمة في مشروع `nabra-ios`:

| الاسم | القيمة |
|---|---|
| `APPLE_TEAM_ID` | معرّف الفريق |
| `ASC_KEY_ID` | معرّف مفتاح App Store Connect |
| `ASC_ISSUER_ID` | معرّف الجهة المصدرة |
| `ASC_KEY_P8` | محتوى ملف المفتاح `.p8` كاملًا |

لا يعرض GitHub قيم الأسرار بعد حفظها، فستحتاج القيم الأصلية. يلزم أن يملك المفتاح دور Admin حتى ينشئ شهادة التوقيع.

إن أردت معرّفًا آخر، أضف متغيرًا باسم `APP_ID` في الصفحة نفسها.

## كل إصدار

من تبويب Actions اختر **TestFlight** ثم **Run workflow**. رقم البناء يزيد تلقائيًا. رقم الإصدار في `Config/App.xcconfig`.

يظهر البناء في TestFlight بعد معالجة Apple له.

## إجابات سيسألك عنها App Store Connect

- **التشفير:** معفى. التطبيق يستخدم HTTPS وتشفير النظام فقط، والإعلان موجود في `Info.plist`.
- **الخصوصية:** لا يجمع المطور أي بيانات. لا توجد تحليلات ولا حسابات.

## التثبيت دون TestFlight

ينتج كل بناء ناجح ملفًا باسم `Nebula-unsigned` في صفحة التشغيل. هو غير موقّع، ولا يُثبَّت قبل توقيعه بشهادتك.
