# المعمارية

يعتمد النظام حزم Rahma في src/nexus_zero_x وLangGraph وrepository وuv.lock. انتقلت خدمات Shorouq إلى services/payment وservices/ledger وservices/recovery. توسعت database/security لتضم أدوار ودوال PostgreSQL، ويتولى recovery تنسيق النسخ والتحقق من المضيف. بيانات PaySim خارج قاعدة العرض.

~~~mermaid
flowchart LR
 Payment -->|execute_transfer| Live[(PostgreSQL)]
 Agent -->|SELECT| Live
 Ledger -->|SELECT| Live
 Agent -->|MARK_COMPLETED| Preparation
 Preparation -->|dump and SHA-256| Sandbox
 Sandbox --> Evidence --> Human --> Worker
 Worker -->|execute_verified_recovery| Live
 Worker --> Restore
~~~

يفحص الوكيل طرفي المعاملة ومبلغها وقيديها. يسمح مسار التنفيذ بتصحيح الحالة فقط. يعاد التحقق من الدليل والدفتر أثناء قفل المعاملة، وتستهلك الموافقة مرة واحدة. تنفصل شبكتا live وsandbox، ولا يُمرّر Docker socket لأي خدمة.
