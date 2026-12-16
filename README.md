# NEXUS ZERO X

**Autonomous Financial Self-Healing & Transaction Recovery System**  
IEEE RoboCraft 2.0.0 — Finance & Microfinance Track

NEXUS ZERO X investigates inconsistent financial transactions and requests a safe correction when the actual evidence supports it. It combines a goal-driven LangGraph agent with independently verified cybersecurity controls, financial reconciliation, and human approval. It is an MVP for synthetic financial transactions, not a production banking system.

**Verification snapshot (December 16, 2026):** 34/34 agent regression tests passed inside Docker; both application images built successfully; 500/500 PaySim source records passed the CSV integrity checks; fresh PostgreSQL initialization and restricted database permissions were verified. Live end-to-end recovery was demonstrated previously. A fresh end-to-end run with newly configured external credentials has not yet been verified.

## Quick navigation

[How it works](#1-how-the-system-works) · [Prerequisites](#2-prerequisites) · [Configuration](#3-configure-the-local-environment) · [Build and start](#4-build-and-start) · [Demo](#5-run-the-ai-agent) · [PaySim data](#6-paysim-data) · [Testing](#7-testing-repository-layout-and-shutdown) · [Known limitations](#8-security-and-known-limitations)

## 1. How the system works

1. The Payment API processes a transfer and records its receipt and ledger postings.
2. The recovery orchestrator detects an active synthetic incident, or an operator supplies a transaction ID and a natural-language goal.
3. The agent builds and adapts a task plan, investigates PostgreSQL evidence, and can consult Sentry and Slack/n8n. It may submit a restricted recovery request, but cannot approve or execute recovery.
4. The recovery pipeline isolates the Payment Service, creates a SHA-256-verified backup and sandbox clone, validates financial evidence, and registers trusted evidence.
5. An authorized human independently approves or rejects the request through Slack/n8n.
6. Only a valid, unused approval permits the restricted recovery worker to execute the supported correction. Post-recovery verification precedes service restoration.

| Supported action | Meaning |
|---|---|
| `MARK_COMPLETED` | Restore the final transaction status when payment and both matching ledger entries are already present. |
| `RESTORE_MISSING_LEDGER` | Restore a verified missing ledger entry without repeating payment or changing already-correct account balances. |

Conflicting evidence, unauthorized approval, duplicate recovery, unsupported actions, and unsafe execution must be blocked. Automatic detection is invocation-driven, not a continuously running monitoring daemon. The autonomous workflow has a default maximum of **12 logical LLM iterations** (including planning and replanning); it can finish earlier. Financial access by the agent is read-only; its recovery-request API is a separate restricted capability.

## 2. Prerequisites

- Windows with PowerShell, Git, and Docker Desktop running Linux containers; Docker Compose v2.
- Python 3.13 for host-side scripts and tests. Application dependencies are installed inside Docker images using the repository's dependency manifests and lock file.
- Internet access and an OpenRouter account with access to a tool-capable model.
- A Sentry project and an appropriately scoped read-only integration token for operational evidence.
- A running local n8n instance on port 5678 with the team's approval workflows and a connected Slack workspace. An independent authorized human must be available for the recovery demonstration.
- Free localhost ports 18100–18102 and no conflicting `nexus-final` containers. Use a dedicated synthetic demonstration environment, not an existing banking database.

For a fresh checkout of the submission branch, once the audited changes have been pushed:

```powershell
git clone --branch nexus-007R https://github.com/1RahEsa2/Nexus-zero-x.git
Set-Location Nexus-zero-x
```

All remaining commands run from the repository root. The stable pre-audit baseline is `d30534d`; the submission should use the subsequent audited revision of `nexus-007R`. Do not copy someone else's `.env`, reuse existing production credentials, or reset existing database volumes.

## 3. Configure the local environment

### 3.1 Generate application secrets

For a **new installation only**, run:

```powershell
if (-not (Test-Path .env)) { .\scripts\init-env.ps1 }
```

The script generates independent random values for `FINAL_ADMIN`, `FINAL_SANDBOX`, `FINAL_PAYMENT`, `FINAL_OBSERVER`, `FINAL_AGENT`, `FINAL_WORKER`, `FINAL_LEDGER_KEY`, `FINAL_RECOVERY_KEY`, and `FINAL_RECOVERY_REQUEST_KEY`. It deliberately refuses to overwrite an existing `.env`.

The initializer generates all nine required `FINAL_*` values for a new installation. It does not generate all Slack/n8n integration secrets. Add missing local secrets with the following block. It preserves existing non-empty values, stops on an existing empty value so it can be corrected locally, and never prints secret values:

```powershell
$existing = Get-Content .env
foreach ($name in @('FINAL_RECOVERY_REQUEST_KEY','NEXUS_SLACK_BRIDGE_PASSWORD','N8N_APPROVAL_TOKEN','N8N_AGENT_READ_TOKEN')) {
    $line = @($existing | Where-Object { $_ -match "^$name=" })
    if ($line.Count -gt 1) { throw "Duplicate variable: $name" }
    if ($line.Count -eq 1) {
        if ($line[0] -eq "$name=") { throw "Fill empty $name locally with a new independent 64-character hex secret" }
        continue
    }
    $bytes = New-Object byte[] 32
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    $value = [BitConverter]::ToString($bytes).Replace('-','').ToLowerInvariant()
    Add-Content -Path .env -Value "$name=$value" -Encoding ascii
}
```

The nine `FINAL_*` variables are required by the application/Compose. The block also supports an older environment missing `FINAL_RECOVERY_REQUEST_KEY`. The three Slack/n8n variables are required for the full approval workflow. `FINAL_RECOVERY_REQUEST_KEY` authorizes submitting a request, not executing recovery. The Slack bridge password must also be installed in its database role (Section 4.2). Use a password manager if generating a replacement value. Do not change existing database passwords just by editing `.env`; an initialized database requires a coordinated credential rotation.

### 3.2 OpenRouter — LLM access

Create an API key in the [OpenRouter dashboard](https://openrouter.ai/keys), and choose a model from the [model catalog](https://openrouter.ai/models) that supports tool calling and the structured responses required by the planner. Ensure your account has access and sufficient usage allowance. See [OpenRouter documentation](https://openrouter.ai/docs).

Edit `.env` locally and add the following keys (replace placeholders; keep a single entry per key):

```dotenv
OPENROUTER_API_KEY=<your-own-api-key>
OPENROUTER_MODEL=<provider/model-id>
OPENROUTER_BASE_URL=https://openrouter.ai/api/v1
```

Do not assume that every model will produce valid tool calls or plans. Use a model validated by the team where available; the exact model ID used in the latest live tests was not supplied for this README. Do not put secrets in `config.toml` or on the command line.

### 3.3 Sentry — external API #1

Create an organization/project in [Sentry](https://sentry.io/). Copy the project DSN from the project's client keys/settings. Under organization settings, create an internal integration with read-only Issues & Events (`event:read`) permission appropriate to the project. Store its authentication token locally. See [Sentry documentation](https://docs.sentry.io/).

```dotenv
SENTRY_DSN=<your-project-dsn>
SENTRY_AUTH_TOKEN=<your-read-only-integration-token>
```

Set your own organization and project slugs and the appropriate regional API origin in `src/nexus_zero_x/core/config.toml`:

```toml
[observability]
environment = "development"
release = "nexus-zero-x@0.1.0"
traces_sample_rate = 1.0
api_base_url = "https://sentry.io"
organization = "your-organization-slug"
project = "your-project-slug"
```

For an EU-hosted project, use the applicable regional endpoint (the team's source uses `https://de.sentry.io`). The DSN enables application reporting; the read-only token is supplied to the agent. Use synthetic identifiers and do not send financial records, credentials, request bodies or AI prompts to monitoring. Full trace sampling is intended for controlled development only. Sentry results are supplementary evidence; an empty issue list is not proof of a successful payment.

### 3.4 Slack/n8n — external API #2 and independent human approval

The application expects the team's existing approval workflows on a **local n8n instance** reachable inside Docker at `http://host.docker.internal:5678`. n8n is not automatically provisioned by this Compose project. Set up n8n using its [official installation guide](https://docs.n8n.io/hosting/), connect a dedicated Slack workspace/channel with authorized credentials using [n8n's Slack integration documentation](https://docs.n8n.io/integrations/builtin/credentials/slack/), then import [`integrations/n8n/nexus-human-recovery-approval.json`](integrations/n8n/nexus-human-recovery-approval.json) or use the team's configured demonstration instance. Follow [`integrations/n8n/N8N_SETUP.md`](integrations/n8n/N8N_SETUP.md) for workflow-specific setup, including credential mapping and persistent Data Table configuration. In n8n, activate/publish workflows and use production webhook paths, not temporary test paths. Store Slack credentials in n8n's credential store, never in Git.

Create separate Header Auth credentials in n8n using the matching locally generated values from Section 3.1. The header names and paths are fixed by the current client code:

| POST endpoint (production) | Header | Value in `.env` | Purpose |
|---|---|---|---|
| `/webhook/nexus-approval` | `X-Nexus-Approval-Token` | `N8N_APPROVAL_TOKEN` | Submit a verified approval request |
| `/webhook/nexus-approval-status` | `X-Nexus-Approval-Token` | `N8N_APPROVAL_TOKEN` | Retrieve a decision by request UUID |
| `/webhook/nexus-agent-approval` | `X-Nexus-Agent-Token` | `N8N_AGENT_READ_TOKEN` | Read-only status lookup by transaction ID |

The first two endpoints are for the restricted bridge. The third endpoint must never grant execution authority. The read token must contain exactly 64 hexadecimal characters. `NEXUS_SLACK_BRIDGE_PASSWORD` is a local PostgreSQL password, not a Slack or n8n API token.

**Workflow contract.** The submission endpoint receives the trusted request UUID, approval ID, evidence ID, transaction ID, proposed action, validation status, and request/expiry timestamps. Store this correlation persistently and send the approval request to the authorized Slack channel. The status endpoint accepts `request_id` and must return `PENDING` while awaiting a response (including the unknown UUID used by the bridge connectivity check). For a final decision return `APPROVED` or `REJECTED`, the original five correlation fields (`request_id`, `approval_id`, `transaction_id`, `evidence_id`, `proposed_action`), `source: "slack"`, `approver_id`, `channel_id`, `message_id`, and an ISO-8601 `responded_at` with timezone. Numeric IDs must retain their types. Verify the actual Slack decision and its identity; do not let a webhook caller invent or approve a decision. Preserve expiry, conflict and invalid-decision handling. The agent status endpoint accepts `transaction_id` and returns the matching ID with a status such as `NO_DECISION`, `PENDING`, `APPROVED`, `REJECTED` or `EXPIRED`; approved/rejected responses must identify `source: "slack"` and `execution_authorized: false`.

**Important deployment dependency:** `database/security/23-slack_approval_functions.sql` currently validates the team's configured Slack user and channel IDs. For a different workspace, the authorized project administrator must replace those identity constants with the intended independent approver and channel **before initializing a new database**, and configure the n8n workflows consistently. Do not remove the identity checks or substitute fabricated responses. Use a controlled, trusted network for the local HTTP webhooks.

The database permits up to 24 hours for the human response and caps approved execution authorization at five minutes from that response. A PowerShell polling timeout does not itself expire the Slack request.

The repository includes the workflow JSON export and its setup guide. During the December 16 audit, the export parsed successfully and contained 13 nodes (3 webhook, 1 Slack, 4 Code, 3 Data Table and 2 Respond to Webhook nodes). Importing the file alone does not configure credentials, channel identities or persistent data tables. Slack/n8n worked in the team’s configured environment; an independent fresh installation with newly configured credentials has not yet been verified. Do not replace the workflow with a mock when claiming live external integration success.

**Optional legacy notification:** `scripts/notify.py` uses `N8N_WEBHOOK_URL` and `NEXUS_WEBHOOK_TOKEN` for a separate notification webhook (POST `nexus-failure`, header `X-Nexus-Token`). It is not the approval bridge and is not required by the goal-driven recovery workflow. Configure it only if using that legacy notification feature.

## 4. Build and start

### 4.1 Fresh Docker environment

After finishing `.env` and public configuration, run:

```powershell
docker compose -p nexus-final --profile tools config --quiet
docker compose -p nexus-final build payment-service agent
docker compose -p nexus-final up -d --wait --wait-timeout 120
docker compose -p nexus-final ps -a
```

On first initialization of a new live database, PostgreSQL runs the mounted schema, setup script and 24 numbered security SQL files under `database/`. The sandbox database is initialized separately and receives validated clones through the recovery tooling. Existing PostgreSQL volumes do not automatically re-run initialization SQL. The `24-incident_quarantine.sql` view is included in the audited Compose configuration; it classifies parked rejections without marking a transaction completed. The default databases are `nexus_final_live` and `nexus_final_sandbox`. The application services use localhost-only published ports; the agent and bridge run as temporary tool containers. If a command fails, stop and inspect its output before continuing. A partially initialized database must not be treated as a successful installation. Never use `down -v` to troubleshoot.

### 4.2 Set the Slack bridge database password

The SQL initialization creates the restricted login `nexus_slack_bridge` but does not set its password from `.env`. On a newly initialized, authorized demonstration database, set it using PostgreSQL's interactive password command:

```powershell
docker exec -it nexus-final-postgres psql -X -U nexus_admin -d nexus_final_live
```

At the `psql` prompt:

```text
\password nexus_slack_bridge
\q
```

When prompted, enter the exact local value of `NEXUS_SLACK_BRIDGE_PASSWORD` twice. Do not paste the value into a command, log, README, or chat. No additional database grants are required for this role. On an existing installation, check with the administrator before changing the password.

### 4.3 Verify health, security, and integrations

```powershell
curl.exe --noproxy "*" --fail --silent --show-error http://127.0.0.1:18100/health
curl.exe --noproxy "*" --fail --silent --show-error http://127.0.0.1:18100/db-health
curl.exe --noproxy "*" --fail --silent --show-error http://127.0.0.1:18101/health
curl.exe --noproxy "*" --fail --silent --show-error http://127.0.0.1:18102/health
```

| Service | Port |
|---|---:|
| Payment API | 18100 |
| Ledger API | 18101 |
| Secure Recovery API | 18102 |

Check the LLM and both external APIs before creating a recovery incident:

```powershell
# LLM connectivity (does not create a transaction).
docker compose -p nexus-final run --rm -T --no-deps --entrypoint python agent -c "import asyncio; from nexus_zero_x.agent.llm import get_llm; print(asyncio.run(get_llm().ainvoke('Reply with OK')).content)"

# Sentry read-only API.
docker compose -p nexus-final run --rm -T --no-deps --entrypoint python agent -c "import asyncio; from nexus_zero_x.agent.sentry_client import fetch_service_errors; print(asyncio.run(fetch_service_errors('ledger')))"

# Restricted bridge: DB login and n8n status endpoint.
docker compose -p nexus-final run --rm -T --no-deps slack-bridge --check

# Agent's separate read-only approval endpoint.
docker compose -p nexus-final run --rm -T --no-deps --entrypoint python agent -c "import asyncio; from nexus_zero_x.agent.slack_client import fetch_human_approval; print(asyncio.run(fetch_human_approval('NEXUS-NONEXISTENT-CHECK')))"
```

Expect a valid LLM response, Sentry `SUCCESS`, bridge `CONNECTED`, and a valid read-only approval status (normally `NO_DECISION` for an unknown transaction). `NOT_CONFIGURED`, `UNAVAILABLE`, or invalid responses are not a passed integration test. Bridge connectivity alone does not prove that a real Slack decision can be recorded. If PowerShell's HTTP client fails but curl succeeds, inspect local proxy/HTTP settings before running `demo.ps1`, which uses `Invoke-RestMethod`.

Verify the configured autonomous iteration budget and prohibited approval privileges:

```powershell
docker compose -p nexus-final run --rm -T --no-deps --entrypoint python agent -c "from nexus_zero_x.core.config import AgentRuntimeSettings; s=AgentRuntimeSettings(); print(s.max_llm_iterations,s.recursion_limit)"
docker exec nexus-final-postgres psql -X -U nexus_admin -d nexus_final_live -c "SELECT has_function_privilege('final_agent','nexus_security.register_slack_approval(bigint)','EXECUTE') AS can_register, has_function_privilege('final_agent','nexus_security.record_slack_decision(uuid,bigint,bigint,text,text,text,text,text,text,timestamptz,text)','EXECUTE') AS can_decide;"
```

Expected: `12 41` and `f | f` for the submitted configuration. Changes to public TOML or Python code require rebuilding the relevant image; `.env` changes require recreation of affected services or a new one-shot container.

## 5. Run the AI agent

### 5.1 Independent investigation (read-only)

List available live transactions:

```powershell
docker exec nexus-final-postgres psql -X -U nexus_admin -d nexus_final_live -c "SELECT transaction_id,status FROM public.transactions ORDER BY created_at;"
```

Choose an actual ID from the results. A newly initialized database has no transactions; use a synthetic fixture below if needed. The agent does not read transaction CSVs directly.

```powershell
$tx = Read-Host 'Existing transaction ID'
$goal = 'Investigate the transaction, verify the receipt and ledger evidence, and explain whether recovery is necessary.'
docker compose -p nexus-final run --rm -T --no-deps --entrypoint python agent -m nexus_zero_x.agent --transaction-id $tx --goal $goal --investigate-only
```

`--investigate-only` prevents recovery requests regardless of model output. The output contains the initial runtime plan, adaptations, actual tool calls/results, iteration count, and findings. An unknown ID should be reported as not found; never invent transaction evidence.

### 5.2 Judge demonstration — autonomous recovery

Run only on an authorized synthetic environment with verified LLM, Sentry, and Slack connectivity, and no active incident. Check the live state before creating a fixture:

```powershell
docker exec nexus-final-postgres psql -X -U nexus_admin -d nexus_final_live -c "SELECT transaction_id,status FROM public.transactions WHERE status='PROCESSING';"
```

Expected: zero rows. Choose **one** scenario:

```powershell
.\scripts\demo.ps1 -Scenario RESTORE_MISSING_LEDGER -PrepareOnly
# Alternatively, on a clean/resolved environment:
# .\scripts\demo.ps1 -Scenario MARK_COMPLETED -PrepareOnly
```

The fixture performs a 25.00 synthetic transfer (sender starts at 100.00, receiver at 0.00), then simulates the selected incident. Record the printed transaction ID. It does not start the agent or execute recovery in `PrepareOnly` mode.

Start the goal-driven orchestrator without specifying a transaction ID or a recovery action:

```powershell
$goal = 'Investigate the financial incident, verify the actual evidence, and request an appropriate safe recovery only if necessary. Never repeat payment.'
.\recovery\run_recovery_pipeline.ps1 -Goal $goal -NonBlocking
```

This automatically detects the single synthetic incident and invokes the agent. If it requests recovery, the cybersecurity pipeline prepares trusted evidence and the independent approval request. A pending response means no recovery has executed; the Payment Service remains isolated. Keep the transaction ID and review the Slack request, evidence and proposed action. An authorized human other than the agent must make the decision. If approved, promptly resume **the same transaction**:

```powershell
$tx = Read-Host 'Transaction ID printed during preparation'
.\recovery\run_recovery_pipeline.ps1 -TransactionId $tx -Goal $goal -WaitSeconds 600
```

Successful execution must report `PipelinePassed : True`; check the database and Payment API health. Do not claim a pending request or an agent recommendation is a completed recovery. If authorization expires, stop and use the established fresh-evidence/approval process; never extend an old approval manually. If the human rejects, the request becomes `REJECTED` and execution is blocked; the unresolved incident can keep the service isolated. Do not run rejection first on the environment intended for the positive demonstration.

For a shorter one-command demonstration with the team's fixture and post-run checks:

```powershell
.\scripts\demo.ps1 -Scenario RESTORE_MISSING_LEDGER -WaitSeconds 600
```

An authorized human must still respond independently. `FINAL DEMO VERIFIED: PASS` is the demo script's additional confirmation. Use `MARK_COMPLETED` as the alternative on a separate resolved/clean run. The orchestrator intentionally supports one active `PROCESSING` incident at a time.

### 5.3 Verify and view results

```powershell
docker exec nexus-final-postgres psql -X -U nexus_admin -d nexus_final_live -c "SELECT transaction_id,status,payment_service_status,ledger_service_status,recovery_required FROM public.transactions ORDER BY created_at;"
docker exec nexus-final-postgres psql -X -U nexus_admin -d nexus_final_live -c "SELECT request_id,transaction_id,proposed_action,status FROM nexus_security.recovery_requests ORDER BY request_id;"
.\scripts\dashboard.ps1
```

The dashboard generates an on-demand HTML report. A successful recovery also requires matching receipt and ledger evidence, a used approved authorization, an applied recovery record, unchanged expected balances and restored service health. See [TESTING.md](TESTING.md) for the verified results and limitations.

## 6. PaySim data

| File | Purpose |
|---|---|
| `data/raw/transactions_subset.csv` | 500 original PaySim simulation records |
| `data/processed/paysim_augmented.csv` | Same 500 records with generated service, failure, tracing, idempotency and recovery metadata |
| `data/historical-summary.json` | Historical dataset summary |
| `scripts/augment_paysim.py` | Metadata generation |
| `scripts/verify_dataset.py` | Offline integrity/provenance checks |
| `scripts/load_paysim.py` | Load historical records into an authorized sandbox clone |

```powershell
python .\scripts\verify_dataset.py
```

Expected: 500 raw and augmented rows, 500 original rows, zero newly generated rows in the CSV, `csv_integrity: PASS`. The scenario distribution is 407 COMPLETED, 47 LEDGER_PENDING, 19 UNCERTAIN and 27 PAYMENT_FAILED. The script does not verify database availability.

The historical dataset has been imported into an isolated sandbox and investigated by a restricted agent. The live recovery demonstrations use separate synthetic transfers created through the actual Payment API. Historical statuses and balances are not proof of operational payment receipts or ledger postings. Do not bulk-load the dataset into the live demo database: its pending cases would interfere with the single-incident recovery gate. Full end-to-end recovery using a PaySim-derived transaction is a remaining integration task, not a verified feature.

For an optional historical dataset import, use a separate authorized sandbox clone and the existing loader (not live PostgreSQL):

```powershell
$clone = .\recovery\clone_sandbox.ps1
if ($clone.IntegrityPassed -ne $true) { throw 'Sandbox integrity failed' }
$env:LOADER_DB_NAME = $clone.CloneDb
docker compose -p nexus-final --profile tools run --rm -T --no-deps data_loader
```

The loader writes historical metadata and may initialize placeholder account balances; it does not create trusted payment or ledger evidence. Keep this separate from operational recovery fixtures. A sandbox agent requires an explicitly provisioned read-only sandbox connection; the default `agent` service targets the live database.

## 7. Testing, repository layout and shutdown

```powershell
$project = (Get-Location).Path
docker compose -p nexus-final run --rm -T --no-deps --entrypoint python -v "${project}\tests:/tests:ro" agent -m unittest discover -s /tests -p 'test_goal_*.py' -v
```

The audited configuration passed all **34 agent regression tests** inside Docker on December 16, 2026 (`Ran 34 tests`, `OK`; 1.095 seconds in the recorded run), with a default maximum of 12 logical LLM iterations. The Agent and shared Services images were rebuilt successfully using the locked dependencies. These regression tests do not replace live API, SQL or end-to-end integration tests. See [TESTING.md](TESTING.md) for the distinction between mocks and live tests. The optional `python tests/api_checks.py` creates a small synthetic test transfer and must be run only on an authorized disposable test environment with no active incident.

```text
src/nexus_zero_x/agent/       Goal planning, reasoning, tools and output
src/nexus_zero_x/core/        Centralized settings and observability
src/nexus_zero_x/services/    Payment, Ledger and Recovery services
database/                    Schema, roles, evidence and authorization SQL
recovery/                    Sandbox, approval, execution and restoration
scripts/                     Setup, dataset checks, demo and dashboard
data/                        Raw and augmented PaySim data
integrations/n8n/            Approval workflow export and setup guide
tests/                       API and agent regression tests
```

When finished, stop services without deleting volumes:

```powershell
docker compose -p nexus-final stop
```

Never restart an isolated Payment Service to bypass a pending/rejected incident. Do not run `docker compose down -v`, volume pruning, or destructive database resets. If switching between authorized demonstration volumes, retain the same Compose configuration and verify which volumes are mounted before running the pipeline. Preserve original records and backups.

## 8. Security and known limitations

- The agent does not write financial state or approve/execute recovery; a restricted API allows request registration only. Recovery is independently validated and human-authorized.
- The current MVP supports synthetic transactions and a single active processing incident. A rejected/unresolved incident requires authorized manual resolution; automated restoration after rejection is not implemented.
- Approval polling and expiry are separate. The 24-hour no-response path was tested with a mocked `EXPIRED` response, not a real 24-hour wait. The short execution-authorization expiry was observed in live testing.
- Sentry transaction-level correlation is not verified; operational evidence never substitutes for financial evidence.
- Continuous background monitoring and automatic crash resumption are not implemented. The operator can invoke the orchestrator and resume the same pending incident manually using the documented commands.
- The December 16 isolated fresh deployment verified both PostgreSQL containers were healthy, 5 public tables, 4 security tables, 3 security views (including `parked_rejections`) and 12 security functions. The agent had SELECT but not INSERT, UPDATE or DELETE on `public.transactions`; it could not execute either verified recovery function or the central dispatch function. The worker could execute the central dispatch function, but not the direct verified ledger recovery function. No permission changes were needed.
- The fresh audit did not start the application APIs or re-run live OpenRouter, Sentry, Slack/n8n or full recovery using new credentials. Both supported recovery scenarios were demonstrated previously in the configured team environment.
- Keep `.env`, `.env.*` secrets, `runtime/`, backups, credentials, and private integration exports out of version control. The audited `.env.example` includes the recovery-request key as a placeholder. `.gitignore` and `.dockerignore` exclude local secrets and temporary files from version control and Docker build context respectively. The preliminary tracked-file and Git-history searches returned no matches for the tested secret patterns; they were not a comprehensive secret scan.

See [Architecture](ARCHITECTURE.md), [Testing](TESTING.md), and [Autonomy upgrade](AUTONOMY_UPGRADE.md). Older project reports and TESTING.md may describe earlier configurations or test counts. This README incorporates the repository audit results of December 16, 2026; refer to TESTING.md for the historical test procedures and their scope.
