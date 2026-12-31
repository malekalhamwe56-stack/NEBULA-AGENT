# Screen Control

تحكّم بالآيفون بصوتك: افتح التطبيقات، المس، اكتب، ومرّر. بالعربية والإنجليزية.

| الذكاء الاصطناعي | التكلفة | من يرى شاشتك |
|---|---|---|
| **محلي** (Sico-GUI 4B على الآيفون) | مجاني | لا أحد |
| **Claude** بمفتاح API خاص بك | حسب الاستخدام | Anthropic |
| **ChatGPT** (Skydive) | ضمن اشتراكك | OpenAI |
| **OpenRouter** | حسب الاستخدام | صانع النموذج |

يحتاج iOS 27 ونمط المطور. الذكاء المحلي يحتاج آيفون بذاكرة 8 غيغابايت وتنزيل 2.6 غيغابايت.

## البناء

يبني GitHub Actions التطبيق مع كل تغيير على هذا الفرع (`screen-control`)، ويوقّعه ويرفعه إلى TestFlight عند الدفع إلى الفرع `screen-control-testflight`. يستخدم أسرار Nebula نفسها: `APPLE_TEAM_ID` و`ASC_KEY_ID` و`ASC_ISSUER_ID` و`ASC_KEY_P8`.

على جهاز Mac: راجع [Docs/Development.md](Docs/Development.md).

## الأصل والرخصة

نسخة معدّلة من [Mobile Dive](https://github.com/PallavAg/mobile-dive) من PallavAg، برخصة [Apache 2.0](LICENSE). التغييرات مذكورة في [NOTICE](NOTICE). لا علاقة لـPallavAg بهذه النسخة.
