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


## Observability and External API Integration — Sentry

NEXUS ZERO X integrates Sentry for centralized error monitoring, performance tracing, and operational evidence retrieval by the autonomous AI recovery agent.

### Architecture

- Payment Service: monitors payment processing and database operations.
- Ledger Service: monitors ledger inspection and database operations.
- Secure Recovery Service: monitors recovery API operations.
- LangGraph Agent: monitors investigation execution and unexpected failures.
- Sentry REST API: provides read-only operational evidence through the `inspect_service_errors` Agent tool.

Operational evidence from Sentry supplements financial evidence. Recovery execution remains protected by independent sandbox validation, trusted evidence, authenticated human approval, and restricted database permissions.

### Prerequisites

- Docker Desktop with Docker Compose
- Python 3.13
- A Sentry organization and project
- A Sentry project DSN
- A Sentry internal integration token with `event:read` permission
- Existing NEXUS ZERO X database and Agent credentials

### 1. Configure Sentry

Create a Python project in Sentry and obtain its DSN.

Create an internal integration under Organization Settings → Custom Integrations. Grant read-only Issues & Events permission.

Add the following variables to the local `.env` file:

```dotenv
SENTRY_DSN=your_project_dsn
SENTRY_AUTH_TOKEN=your_read_only_token
```

Never commit credentials to version control.

### 2. Configure application defaults

Update `src/nexus_zero_x/core/config.toml`:

```toml
[observability]
environment = "development"
release = "nexus-zero-x@0.1.0"
traces_sample_rate = 1.0
api_base_url = "https://sentry.io"
organization = "your-organization-slug"
project = "your-project-slug"
```

Use the regional API hostname appropriate for your Sentry organization.

The centralized configuration module loads TOML defaults and supports runtime environment overrides.

The DSN is passed to monitored application services. The Sentry authentication token is passed only to the Agent.

### 3. Build and start the application

From the project root, after completing the normal database and environment setup:

```powershell
docker compose -p nexus-final build agent secure-recovery-service
docker compose -p nexus-final up -d --no-build
docker compose -p nexus-final ps
```

### 4. Verify application health

```powershell
Invoke-RestMethod http://127.0.0.1:18100/health
Invoke-RestMethod http://127.0.0.1:18101/health
Invoke-RestMethod http://127.0.0.1:18102/health
```

### 5. Verify Sentry authentication

```powershell
docker compose -p nexus-final run --rm --no-deps --entrypoint python agent -c "from nexus_zero_x.core.config import get_observability_settings; s=get_observability_settings(); print('DSN configured:', bool(s.sentry_dsn)); print('Token configured:', bool(s.sentry_auth_token))"
```

Both values should be `True`.

### 6. Verify the external Sentry REST API

```powershell
docker compose -p nexus-final run --rm --no-deps --entrypoint python agent -c "import asyncio; from nexus_zero_x.agent.sentry_client import fetch_service_errors; print(asyncio.run(fetch_service_errors('ledger')))"
```

A `SUCCESS` response indicates that the external API request completed. An empty issue list means no matching issues were returned.

`NOT_CONFIGURED` indicates a missing authentication token.

### 7. Run the end-to-end recovery demonstration

```powershell
.\scripts\demo.ps1 -Scenario RESTORE_MISSING_LEDGER
```

The Agent investigates the financial incident and can consult Sentry for additional operational evidence.

When prompted, review the trusted evidence and use the authenticated human approval workflow.

A successful demonstration ends with:

```text
PipelinePassed : True
FINAL DEMO VERIFIED: PASS
```

The existing Agent iteration limit is five.

### Security and Privacy

- Sentry access from the Agent is read-only.
- Sentry cannot authorize or execute financial recovery.
- Financial evidence remains authoritative.
- Human approval is mandatory before recovery execution.
- Sensitive headers, request bodies, credentials, financial records, and AI prompts must not be transmitted to Sentry.
- Use synthetic or opaque correlation identifiers for incident tracking.
- Missing Sentry credentials or temporary API failures must not bypass financial security controls.
- Full trace sampling is intended for controlled development and demonstration environments.

### External APIs

NEXUS ZERO X uses Sentry REST API for operational incident investigation and Slack through n8n for incident notification, subject to completion and verification of the corresponding integrations.

### Stop the application

```powershell
docker compose -p nexus-final stop
```

Do not remove database volumes unless intentionally resetting the development environment.

### Future Observability Improvements

The current MVP focuses on centralized application error monitoring and read-only operational evidence retrieval through the Sentry REST API.

Future enhancements include:

- Transaction-level correlation between financial records and operational incidents.
- Distributed tracing across Payment, Ledger, Recovery, and AI Agent components.
- Incident-specific context and recovery stage tracking.
- Advanced PostgreSQL connection and query monitoring.
- Recovery pipeline and PowerShell orchestration monitoring.
- Automated incident grouping and failure-pattern analysis.
- Environment-specific performance sampling policies.

These enhancements will extend observability without compromising the existing financial validation, restricted permissions, sandbox isolation, or human approval mechanisms.

## External API Integration — Sentry

NEXUS ZERO X integrates Sentry for centralized application error monitoring and operational evidence retrieval by the autonomous LangGraph recovery agent.

### Features

- Shared observability configuration.
- Payment, Ledger, Recovery and Agent error reporting.
- Read-only Sentry REST API integration.
- Autonomous operational investigation through `inspect_service_errors`.
- Graceful handling of missing Sentry configuration.
- Operational evidence included in the Agent's investigation summary.

### Configuration

1. Create a Sentry project and obtain its DSN.
2. Create an authentication token with `event:read` permission.
3. Add the credentials to `.env`:

```dotenv
SENTRY_DSN=your_project_dsn
SENTRY_AUTH_TOKEN=your_read_only_token
```

4. Configure `src/nexus_zero_x/core/config.toml`:

```toml
[observability]
environment = "development"
release = "nexus-zero-x@0.1.0"
traces_sample_rate = 1.0
api_base_url = "https://de.sentry.io"
organization = "your-organization-slug"
project = "your-project-slug"
```

Use the API domain corresponding to your organization's region.

The DSN is provided to monitored services. The authentication token is provided only to the Agent.

### Build and Run

After completing the project's database initialization:

```powershell
docker compose -p nexus-final build agent secure-recovery-service
docker compose -p nexus-final up -d --no-build
```

### Verify External API Connectivity

```powershell
docker compose -p nexus-final run --rm --no-deps --entrypoint python agent -c "import asyncio; from nexus_zero_x.agent.sentry_client import fetch_service_errors; print(asyncio.run(fetch_service_errors('ledger')))"
```

A `SUCCESS` response confirms successful communication with Sentry.

### End-to-End Demonstration

```powershell
.\scripts\demo.ps1 -Scenario RESTORE_MISSING_LEDGER -WaitSeconds 1800
```

The Agent retrieves financial and operational evidence, requests the appropriate recovery action, and proceeds through sandbox validation and authenticated human approval.

Review the approval evidence and approve using the existing human approval procedure.

The successful regression test demonstrated autonomous Sentry tool invocation and complete secure recovery within four LLM iterations, under the existing five-iteration limit.

### Security

- Sentry access is read-only.
- Operational evidence does not authorize financial recovery.
- Transaction-level correlation is not verified in the current MVP.
- Sandbox validation and authenticated human approval remain mandatory.
- Credentials must not be committed to Git.
- Use synthetic financial data during demonstrations.
- Full performance trace sampling is intended for development.

### Future Improvements

- Transaction-level incident correlation.
- Distributed performance tracing.
- Advanced database monitoring.
- Recovery stage tracking.
- Historical failure-pattern analysis.
- Expanded automatic exception and external API outage testing.


[التصميم](ARCHITECTURE.md) · [نتائج الاختبار](TESTING.md) · [المهام](TASKS.md)


