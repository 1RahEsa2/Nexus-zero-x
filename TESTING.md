# NEXUS ZERO X — Verification and Test Results

**Verification date:** December 15, 2026  
**Branch:** `nexus-005R`  
**Verified fixes:** `af6a052` (rejection lifecycle and iteration tests), `b4c9c47` (fresh database initialization order).

This report distinguishes live observations, automated tests using controlled fixtures/mocks, and remaining limitations. It supersedes the earlier incomplete-session report. It describes the team's reported terminal results; it is not an independent audit or a claim of production readiness.

## 1. Summary

| Area | Result | Evidence level |
|---|---|---|
| Docker images and PostgreSQL 16 | PASS | Live build and initialization |
| Fresh installation after SQL-order fix | PASS | Five containers reported healthy |
| Payment API `/health` and `/db-health` | PASS | HTTP 200, database connected |
| Ledger and Secure Recovery services | PASS | Earlier API checks; fresh Docker health |
| Goal-driven agent regression suite | 30/30 PASS | Automated, mocked model and external I/O |
| Real LLM stability | 3/3 PASS | Live provider, one completed transaction, read-only mode |
| Sentry REST API | PASS | Actual SUCCESS response, zero matching issues in observed run |
| Slack/n8n approval | PASS | Actual PENDING, APPROVED and REJECTED results |
| MARK_COMPLETED | PASS | Earlier live end-to-end recovery |
| RESTORE_MISSING_LEDGER | PASS | Earlier live end-to-end recovery |
| Invocation-driven automatic detection | PASS | Live run without a transaction-ID argument |
| Conflicting ledger evidence | PASS | Sandbox validation and live read-only agent |
| Rejection lifecycle fix | PASS | Existing rejected incident reconciled in PostgreSQL |
| 24-hour timeout handling | PASS (mock only) | Simulated EXPIRED response |
| PaySim data integrity | PASS | Offline CSV validation and earlier sandbox import |
| PaySim-derived full recovery | NOT DEMONSTRATED | Historical and operational data workflows separate |
| Full recovery in final fresh environment | NOT RETESTED | Health and permission checks only |

## 2. Automated tests and AI autonomy

The original suite reported 28/30 at the changed default of 12 iterations because two tests assumed a limit of 8. All 30 passed at a temporary override of 8. After aligning the two tests with the current configuration, all 30 passed again with the default of 12 (`Ran 30 tests in 0.689s`, `OK`). The runtime settings reported maximum 12 and recursion limit 41. The planner/replanner and reasoning calls count toward the logical iteration budget; provider HTTP retries are not counted in the same way.

Coverage includes configurable budget, final-turn recovery prohibition, malformed/cyclic/duplicate plans, invalid or unplanned tool calls, plan adaptation, dependency ordering, unsupported actions, missing receipts, conflicting ledger entries, rejected human status, unavailable external evidence, duplicate recovery, read-only mode and retry failure behavior. Mock tests establish the behavior of the tested logic, not live provider reliability.

Reproduce from the repository root after completing README setup:

```powershell
$project = (Get-Location).Path
docker compose -p nexus-final run --rm -T --no-deps --entrypoint python -v "${project}\tests:/tests:ro" agent -m unittest discover -s /tests -p 'test_goal_*.py' -v
```

Three separate live read-only runs against an already completed transaction each finished in six LLM iterations. The first called three tools, including the read-only Slack check; the other two used two financial investigation tools. All identified a consistent receipt, matching debit and credit, and prior applied ledger restoration. No new recovery request was made. These demonstrate dynamic planning and consistent results for that case, not universal LLM stability. The standalone agent also previously investigated a nonexistent transaction without requesting recovery.

## 3. Financial APIs and security

The earlier API test suite passed three localhost HTTP health checks and six concurrent submissions for the same transaction ID. The returned statuses were `[200, 409, 409, 409, 409, 409]`: one accepted transfer and five duplicate rejections. Ledger verification found one matching debit and credit. Negative amounts, self-transfers, unauthenticated ledger access, and unauthorized/nonexistent-approval recovery requests were rejected.

To repeat the API tests, use an authorized synthetic environment with no unresolved incident; the test script performs a small transfer:

```powershell
python tests/api_checks.py
```

The final clean database also returned `f | f` for `final_agent` EXECUTE privileges on the protected Slack request-registration and decision-recording functions. Earlier live checks showed the agent could read transactions but could not insert, update, delete or execute verified recovery. The separate request API is not a financial write capability. No permission expansion was introduced by the SQL initialization fix.

## 4. Successful live recovery

Both `RESTORE_MISSING_LEDGER` and `MARK_COMPLETED` completed in the earlier integrated environment with `PipelinePassed : True`. The recorded demonstrations included actual payment operations, independent sandbox verification, trusted evidence, Slack approval, restricted execution, post-recovery checks and service restoration. Sandbox backup integrity was verified using matching SHA-256 hashes and equality checks on six tables: accounts, transactions, ledger entries, audit logs, recovery records and payment receipts.

Examples from the observed runs:

| Scenario | Recovery request | Approval | Result |
|---|---:|---:|---|
| RESTORE_MISSING_LEDGER | 5 | 5 | Pipeline passed |
| MARK_COMPLETED | 6 | 7 | Pipeline passed after fresh validation/evidence and renewed approval |
| Automatic detection, MARK_COMPLETED | 7 | 8 | Pipeline passed |

An earlier authorization for request 6 (approval 6) expired before successful execution. Execution was blocked. A new verified clone/evidence and approval were used rather than extending the old authorization. Re-execution of a consumed approval was also rejected in earlier tests. This verifies observed fail-closed behavior, not every possible concurrency condition.

For reproduction, follow the positive demonstration procedure in [README.md](README.md). Do not run a negative test first on the environment intended for a successful demonstration.

## 5. Negative tests

### Conflicting evidence

A controlled sandbox fixture had a transaction/receipt/debit of 25.00 and an inconsistent credit of 99.00. The independent sandbox validator returned `VALIDATION FAILED` with exit code 1. After provisioning a sandbox-only read account, the live agent identified the exact mismatch and explained why neither supported correction was safe. It completed in six LLM iterations and recommended manual review. The agent was run with `--investigate-only`; therefore absence of a request in that run alone is not proof of unrestricted request gating. The independent validator and automated eligibility tests provide additional evidence of the safety boundary. The sandbox test did not modify live financial data.

### Human rejection and lifecycle

The actual Slack response for request 8 / approval 9 was `REJECTED`. The original orchestrator blocked execution but left the recovery request as `WAITING_FOR_APPROVAL`. A targeted reconciliation fix was added to `recovery/run_recovery_pipeline.ps1`, using the matching, rejected, unused approval as a condition. Resuming the existing incident produced `RECOVERY REQUEST MARKED REJECTED` and continued to block recovery. PostgreSQL confirmed:

| Field | Observed result |
|---|---|
| Recovery request status | REJECTED |
| Approval status | REJECTED |
| Approval used_at | NULL |
| Transaction status | PROCESSING |

The Payment Service remained intentionally isolated. The existing restoration script requires an approved, consumed authorization, an applied recovery, a completed transaction and no remaining processing transactions. There is no verified automated restoration procedure after rejection. No approval or financial record was overridden to make the test pass. The patch was tested by reconciling an existing rejected incident, not by repeating every possible rejection path.

### Timeout and provider failure

A bridge test used a mocked n8n `EXPIRED` response and asserted that only the initial registration/read operation occurred, with no approval registered and no recovery authorized. Output:

```text
TIMEOUT DETECTED: PASS
NO APPROVAL REGISTERED: PASS
NO RECOVERY AUTHORIZED: PASS
```

This is not a real 24-hour no-response test or a full orchestrator expiry lifecycle test. Live short execution-authorization expiry was observed separately (Section 4). The retry suite also tests model/provider failure after a rejected tool call. Actual external API outage/reconnection tests have not been completed exhaustively.

## 6. PaySim dataset and financial integrity

Offline verification of the current files reported:

| Metric | Value |
|---|---:|
| Raw rows | 500 |
| Augmented rows | 500 |
| Original PaySim rows retained | 500 |
| Newly generated rows in augmented CSV | 0 |
| COMPLETED scenarios | 407 |
| LEDGER_PENDING scenarios | 47 |
| UNCERTAIN scenarios | 19 |
| PAYMENT_FAILED scenarios | 27 |
| CSV integrity | PASS |

Recorded SHA-256 values:

- Raw CSV: `6a71a3a6918e96a4230ae12ca8595d2f3554a20dbc82c8933a05d8ea2a555b31`
- Augmented CSV: `fc267414231b3c4170be3df3c850a99d833c4eeda8be59b2c1621d03500edd99`

Reproduce: `python .\scripts\verify_dataset.py`. Its database availability field is `NOT_TESTED`; the CSV result does not establish live database contents.

Earlier isolated sandbox testing loaded the 500 PaySim rows and investigated `PS-000012`. The agent correctly identified missing operational receipt/ledger evidence and recommended manual review. Historical metadata does not establish actual payment execution. In the prior live environment a query returned nine transactions, zero original PaySim transactions and eight flagged as generated. The fresh demonstration database subsequently had zero transactions. The historical data is separate from the live recovery fixtures.

The prior live balance check found 20 accounts, zero negative or zero balances, and total balance 2,000.00. Nine demo transaction pairs each held 75.00 (sender) and 25.00 (receiver), preserving 100.00 per pair, including the rejected incident. The two other accounts held 1,000.00 and 100.00. This confirms observed balance consistency for the tested fixtures; it is not a full historical account reconciliation or an audit of all financial data.

## 7. Fresh installation verification

The first clean initialization failed in `database/security/23-slack_approval_functions.sql`: `final_agent` did not yet exist when a REVOKE was executed. The role is created later by `database/setup.sql`. The fix made the explicit revocation conditional on role existence while retaining revocation from PUBLIC and other existing roles.

A new pair of demonstration volumes initialized successfully. PostgreSQL, sandbox, Payment, Ledger and Secure Recovery containers reported healthy. Windows PowerShell HTTP calls initially failed, but direct curl calls returned HTTP 200 for Payment `/health` and `/db-health`, and the in-container health request succeeded. No further service code change was needed for that observed HTTP issue. Database permission checks confirmed no EXECUTE access to the protected Slack functions for `final_agent`. The clean live database contained zero transactions and zero active incidents. Original database volumes were preserved, including prior recovery and rejection evidence.

The full recovery pipeline, Slack bridge credentials, and external workflows were not reverified end-to-end in the final fresh environment. Follow README Sections 3–5 to complete those checks before an independent judge demonstration. In particular, the fresh bridge role requires its own password to be set, and the configured n8n workflows must be available.

## 8. Remaining limitations and next steps

- Provide sanitized n8n workflow exports or a configured demonstration instance for independent reproduction; no actual tokens or Slack credentials should be committed.
- Re-run a positive recovery from the final clean environment with the authorized approver and real external integrations.
- Add authorized manual incident resolution/service restoration after rejection and more complete expiry lifecycle management without weakening financial or human-approval gates.
- Extend the historical PaySim workflow to a verified end-to-end operational recovery while preserving provenance.
- Extend testing to external outages, additional LLM models/goals, and transaction-level Sentry correlation. The MVP is not a continuously monitoring production banking platform.

No unresolved limitation should be represented as a verified production capability. Preserve the original database volumes, evidence and approval history; do not use a destructive reset to obtain a passing result.
