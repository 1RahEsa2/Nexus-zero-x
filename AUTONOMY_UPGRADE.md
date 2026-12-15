# NEXUS ZERO X — Direct goal-driven autonomy upgrade

**Target:** `C:\Users\ibrah\Documents\rahma\NEXUS-ZERO-X-CYBER-3`  
**Source inspected:** `Nexus-zero-x-nexus-004R.zip`  
**Scope:** upgrade the existing Agent; no new framework or permissions. Do not overwrite an independently modified checkout without reviewing the diff. The attached source archive did not contain an actual `.env` or the live PostgreSQL database.

## 1. Apply only the changed files (recommended)

Extract `NEXUS_ZERO_X_AUTONOMY_PATCH.zip` to a temporary location. Its Python apply helper checks the baseline of every affected file, refuses divergent files, and backs up existing affected files under the target's ignored `runtime/` directory. It does not touch existing data, credentials, Docker resources or unchanged security files. Run in PowerShell:

```powershell
$project = 'C:\Users\ibrah\Documents\rahma\NEXUS-ZERO-X-CYBER-3'
$patch = "$HOME\Downloads\NEXUS_ZERO_X_AUTONOMY_PATCH"
# Adjust only $patch to the actual extracted directory.
python "$patch\apply_autonomy_patch.py" --project $project --check
# Proceed only if the preflight succeeds.
python "$patch\apply_autonomy_patch.py" --project $project
Set-Location $project
```

If the helper reports a divergent file, inspect `autonomy_changes.diff` and merge that file manually. Do not overwrite another teammate's newer work. The complete updated project ZIP is for review/reproduction; do not replace the live project or copy an `.env` out of another environment.

## 2. Dataset checks before running the Agent

```powershell
python .\scripts\verify_dataset.py
$csvIds = @(Import-Csv .\data\processed\paysim_augmented.csv | ForEach-Object { $_.transaction_id })
$dbIds = @(docker exec nexus-final-postgres psql -X -qAt -v ON_ERROR_STOP=1 -U nexus_admin -d nexus_final_live -c "SELECT transaction_id FROM public.transactions WHERE paysim_step IS NOT NULL AND is_generated_transaction IS FALSE ORDER BY transaction_id;")
if ($LASTEXITCODE -ne 0) { throw 'Database read failed' }
$missing = @($csvIds | Where-Object { $_ -notin $dbIds })
Write-Host "CSV IDs: $($csvIds.Count); DB original PaySim IDs: $($dbIds.Count); missing CSV IDs: $($missing.Count)"
if ($missing.Count -gt 0) { $missing | Select-Object -First 10; throw 'PaySim availability not verified' }
# Select one real generated transaction and list active incidents; read-only queries.
docker exec nexus-final-postgres psql -X -v ON_ERROR_STOP=1 -U nexus_admin -d nexus_final_live -c "SELECT transaction_id,status,is_generated_transaction FROM public.transactions WHERE is_generated_transaction IS TRUE ORDER BY created_at DESC LIMIT 5;"
docker exec nexus-final-postgres psql -X -v ON_ERROR_STOP=1 -U nexus_admin -d nexus_final_live -c "SELECT transaction_id,status FROM public.transactions WHERE status='PROCESSING' ORDER BY transaction_id;"
docker exec nexus-final-postgres psql -X -v ON_ERROR_STOP=1 -U nexus_admin -d nexus_final_live -c "SELECT COUNT(*) FROM public.transactions WHERE transaction_id='NEXUS-NONEXISTENT-CHECK';"
```

Actual archive result: 500 raw rows, 500 augmented rows, all original fields match exactly, 500 unique transaction/idempotency/correlation IDs, zero generated rows. The scenario breakdown is 407 COMPLETED, 47 LEDGER_PENDING, 27 PAYMENT_FAILED, 19 UNCERTAIN. `PS-000001` is present in the CSV. `NEXUS-NONEXISTENT-CHECK` is absent from the CSV; verify it is absent from the DB before testing. A generated ID must come from the database or a new isolated synthetic fixture. CSV labels and historical balances do not prove current execution; the existing loader writes metadata, not financial receipts or ledger evidence. Do not reload data or alter transaction statuses merely to make the demo pass.

## 3. Build and run the tests without changing existing containers or volumes

```powershell
docker compose -p nexus-final config --quiet
if ($LASTEXITCODE -ne 0) { throw 'Compose configuration invalid' }
docker compose -p nexus-final build agent
if ($LASTEXITCODE -ne 0) { throw 'Agent build failed' }
docker compose -p nexus-final run --rm -T --no-deps --entrypoint python -v "${project}\tests:/tests:ro" agent -m unittest discover -s /tests -p 'test_goal_*.py' -v
if ($LASTEXITCODE -ne 0) { throw 'Autonomy regression tests failed' }
```

The tool container is temporary; existing containers and volumes are left untouched. The unit tests use fixtures. The graph integration test uses actual LangGraph and ToolNode with a scripted LLM and mocked financial/external I/O, checks plan-based binding and actual parallel execution using an async barrier. It does not establish live provider or API success. Run existing project regression procedures in `TESTING.md` only against the authorized synthetic environment; do not run any destructive reset.

## 4. Direct goal, not demo-dependent

Run the Agent directly against a selected transaction. The `--investigate-only` switch is a deterministic boundary: it forbids recovery requests even if a user goal or model output asks for one. The transaction ID is validated and injected from graph state rather than supplied by the model.

```powershell
# Original PaySim row; safe read-only investigation.
docker compose -p nexus-final run --rm -T --no-deps --entrypoint python agent -m nexus_zero_x.agent --transaction-id PS-000001 --goal 'Investigate actual financial evidence and explain whether the transaction is consistent.' --investigate-only

# Generated row: replace this with a real ID returned by the read-only query above.
$generated = '<actual-generated-transaction-id>'
docker compose -p nexus-final run --rm -T --no-deps --entrypoint python agent -m nexus_zero_x.agent --transaction-id $generated --goal 'Reconcile payment receipt and ledger evidence and report contradictions.' --investigate-only

# Nonexistent row, after confirming DB count = 0.
docker compose -p nexus-final run --rm -T --no-deps --entrypoint python agent -m nexus_zero_x.agent --transaction-id NEXUS-NONEXISTENT-CHECK --goal 'Find the incident and report whether investigation is possible.' --investigate-only
```

Observe the goal, initial LLM-generated plan, adaptations, actual tool requests and returned statuses. A nonexistent ID should result in no recovery request. A healthy transaction or an unsupported/conflicting case should not generate a recovery request. Repeat with different natural-language goals to demonstrate that objectives and task dependencies originate in the model, while financial gates remain deterministic.

## 5. Independent judge — eligible recovery scenario

Use a real, authorized **synthetic** incident already present in the project's database. Do not reuse a completed or previously rejected recovery. The existing orchestrator deliberately requires exactly one `PROCESSING` transaction for secure preparation; automatic incident detection also refuses ambiguity. If the PaySim loader has populated all 47 pending rows, direct read-only goal investigations remain usable, but the existing single-incident recovery orchestration may be blocked. Do not weaken that gate or delete data to resolve it. Have the project owner choose an authorized isolated test environment or resolve incidents through the established workflow.

If no active processing incident exists, an optional fixture-only command can prepare a fresh synthetic transaction without launching the Agent:

```powershell
.\scripts\demo.ps1 -Scenario RESTORE_MISSING_LEDGER -PrepareOnly
# Or MARK_COMPLETED, separately after the first incident is resolved.
```

Record the printed transaction ID. Run the standalone Agent, not the demo script, using a goal that does not hardcode the recovery action:

```powershell
$tx = '<actual-eligible-synthetic-transaction-id>'
$goal = 'Investigate this financial incident, gather the real payment, ledger and operational evidence, and request a supported correction only if the evidence is consistent. Never repeat payment.'
docker compose -p nexus-final run --rm -T --no-deps --entrypoint python agent -m nexus_zero_x.agent --transaction-id $tx --goal $goal
```

Judge checks before approval:
- Initial plan and at least one actual adaptation; requested tool names must appear in the current plan, and dependent tasks only run when ready.
- Both external tools return actual results: `inspect_service_errors` should show Sentry source and `SUCCESS`; `inspect_human_approval` should show `n8n_slack`, valid status and `execution_authorized=False`. A `NOT_CONFIGURED`, `UNAVAILABLE` or invalid response is not proof of a successful external API call. No API key needs to appear on screen.
- `request_recovery` should return a real request ID and the supported action chosen from evidence. A request is not execution. For missing CREDIT, the agent must not infer an uncredited receiver balance; actual receipt and ledger evidence are distinct.

Start/resume the existing cyber pipeline independently:

```powershell
.\recovery\run_recovery_pipeline.ps1 -TransactionId $tx -Goal $goal -NonBlocking
```

If automatic detection is appropriate (exactly one active synthetic incident), the unchanged detector can trigger without a transaction argument:

```powershell
.\recovery\run_recovery_pipeline.ps1 -Goal $goal -NonBlocking
```

Before independent human approval, confirm the output says pending/no execution and no financial recovery has been applied. For the approved case, a separate authorized human acts in Slack; then resume the same transaction:

```powershell
.\recovery\run_recovery_pipeline.ps1 -TransactionId $tx -Goal $goal -WaitSeconds 600
```

Only claim execution success when the existing pipeline outputs `PipelinePassed: True` and independent database verification confirms correct state. Existing `scripts/demo.ps1` has independent receipt, ledger, balance, recovery record and used approval checks for its own generated fixture. Repeat the procedure for MARK_COMPLETED and RESTORE_MISSING_LEDGER using separate eligible incidents. Do not create a second while the first is pending.

For rejection/timeout, use a separate authorized synthetic incident: have the independent human reject, or do not respond while running with `-NonBlocking`/short wait. Verify there is no `APPLIED` recovery record, no used approval and no completed request caused by recovery. Do not approve your own request. On conflicts or invalid evidence, verify the Agent does not call `request_recovery`; review the final report. If any state is ambiguous, stop and escalate rather than retrying payment or bypassing the approval gate.

## 6. Design and file locations

`START -> plan -> reason -> ToolNode -> record_results -> plan/reason -> END`

- `src/nexus_zero_x/agent/planning.py` (new): Pydantic plan schema, dependency validation, capability selection, conservative financial preflight, actual call validation. No planner task is inserted by deterministic code; security rules constrain eligibility. No financial writes.
- `agent/nodes.py` (bottom): asynchronous LLM planner/replanner, original reasoning loop extended to bind only ready planned tools, actual tool result collector. The planner receives the goal, prior plan, current tool capabilities, returned evidence, remaining budget, and explicit read-only flag. ToolNode still dispatches independent async tools concurrently. A malformed/unsafe plan or unplanned call terminates safely.
- `agent/graph.py`: new planner/collector nodes and routing; `run_goal()` accepts goal and pinned transaction. The old deterministic graph remains unchanged.
- `agent/state.py`: goal, structured plan, plan history, actual results, failure flags and explicit read-only mode.
- `agent/prompts.py`: original financial/security rules retained; only obsolete five-iteration wording updated and runtime planning/balance interpretation instructions appended.
- `agent/formatter.py`: original activity and final report retained, with plan and adaptations, call IDs, API status/source, and actual request outcome.
- `agent/__main__.py`, `scripts/run_autonomous_agent.py`: direct CLI with `--goal` and `--investigate-only`.
- `core/config.py`, `core/config.toml`, `agent/constants.py`: `max_llm_iterations=8`, default goal, calculated recursion limit (29 at default), legacy limit accessor. Count is logical LLM node invocations, not provider HTTP retries. Planner and re-planner both consume the budget; final turn is reserved for reporting. Optional env override `MAX_LLM_ITERATIONS` comes through settings.
- `common/enums.py`: canonical capability/status values and missing recovery action enum.
- `recovery/run_recovery_pipeline.ps1`: optional Goal parameter passed to Agent via centralized settings. Existing incident detector, preparation and approval logic unchanged.
- `scripts/demo.ps1`: optional Goal and PrepareOnly switches. Existing unique synthetic fixture and verification logic unchanged.
- `scripts/verify_dataset.py`: offline CSV integrity checks; `tests/test_goal_planning.py` and `tests/test_goal_graph.py`: unit and mock integration checks.

## 7. Actual verification performed on uploaded source

| Verification | Result |
| --- | --- |
| Offline CSV integrity and original field matching | PASS (500/500) |
| Pure planner, scheduler, evidence preflight and safety unit tests | PASS (21 tests) |
| Python compilation of source, scripts, tests | PASS (syntax only) |
| All 23 security SQL migrations and all database files compared byte-for-byte | UNCHANGED |
| All original recovery scripts except goal forwarding in orchestrator | UNCHANGED |
| Docker Compose, Dockerfiles, dependency manifests and lock | UNCHANGED |
| Actual LangGraph integration tests | BLOCKED: `langchain_core`/LangGraph dependencies unavailable; dependency installation unavailable |
| Live database availability, generated/nonexistent queries | NOT TESTED |
| Live LLM plan quality, Sentry, Slack/n8n, request, approval and recovery | NOT TESTED |
| PowerShell execution | NOT TESTED: no PowerShell or Docker executable in this environment |

No live service, database, credential, volume, container or original source project was altered. Unit test evidence is not a claim that the complete runtime upgrade has passed. The upgrade is a candidate for the existing MVP until Rahma runs the locked dependency integration tests and the independent live judge procedure.
