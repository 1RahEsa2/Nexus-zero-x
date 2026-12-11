# NEXUS ZERO X

مشروع IEEE RoboCraft Finance لفحص التحويلات واسترداد حالة المعاملة بعد تحقق الدفتر وموافقة بشرية.
## التشغيل على Windows

تحتاجون Docker Desktop مع Linux containers وPowerShell. تُبنى خدمات Python 3.13 بقائمتي uv.lock وrequirements-services.txt. حفظت المكونات في src/nexus_zero_x، والبيانات في data، والأدوار في database/security، ومسار الاسترداد في recovery، وأدوات العرض في scripts.

على جهاز جديد، بعد التحقق من خلو اسم nexus-final والمنافذ 18100 إلى 18102، نفذوا داخل هذا المجلد:

~~~powershell
./scripts/init-env.ps1
docker compose -p nexus-final config -q
docker compose -p nexus-final build payment-service agent
docker compose -p nexus-final up -d postgres sandbox-db payment-service ledger-service secure-recovery-service
python tests/api_checks.py
./scripts/demo.ps1
./scripts/dashboard.ps1
~~~

ملف .env الحالي محلي وسري. عند مشاركة المشروع استبعدوا .env وruntime. للتحقق من جلسة قائمة، استخدموا docker compose -p nexus-final ps -a قبل بدء حالة جديدة. لا تعيدوا تشغيل الدفع أثناء انتظار الموافقة.

يحوّل العرض 1.25 بين حسابين اصطناعيين، ثم يحاكي فقدان الحالة النهائية بعد تسجيل القيدين. تتطلب الموافقة مراجعة nexus_security.pending_approval_requests بدور nexus_human_approver. بعد الموافقة عبر authenticated_approval يمكن تشغيل recovery/execute_recovery.ps1 -ApprovalId برقم الطلب الفعلي. تعرض scripts/dashboard.ps1 النتائج عند الطلب في dashboard.html.

يدعم scripts/notify.py إنشاء حمولة محلية. يتطلب الإرسال الصريح --send وN8N_WEBHOOK_URL وNEXUS_WEBHOOK_TOKEN. إعداد n8n هو POST nexus-failure مع X-Nexus-Token. أقترح Slack للإشعار وGoogle Sheets لتسجيل الحوادث. يشترط [دليل RoboCraft](https://robocraft.ras-ju.com/en/guide) استدعاء أداتين خارجيتين فعليًا، ولا يؤكد احتساب OpenRouter بحد ذاته.

[التصميم](ARCHITECTURE.md) · [نتائج الاختبار](TESTING.md) · [المهام](TASKS.md)
