param(
    [ValidateSet('MARK_COMPLETED','RESTORE_MISSING_LEDGER')]
    [string]$Scenario = 'RESTORE_MISSING_LEDGER',
    [ValidateLength(1,2000)]
    [string]$Goal,
    [ValidateRange(10,1800)]
    [int]$WaitSeconds = 600,
    [switch]$PrepareOnly,
    [switch]$QueueFixture
)

$ErrorActionPreference = 'Stop'
if ($QueueFixture -and -not $PrepareOnly) { throw 'QueueFixture requires PrepareOnly.' }
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [Console]::OutputEncoding

$projectRoot = Split-Path $PSScriptRoot -Parent

# Validate project structure.
$requiredFiles = @(
    'docker-compose.yml',
    'database/schema.sql',
    'recovery/run_recovery_pipeline.ps1',
    'src/nexus_zero_x/core/config.py'
)

foreach ($file in $requiredFiles) {
    $filePath = Join-Path $projectRoot $file

    if (-not (Test-Path -LiteralPath $filePath -PathType Leaf)) {
        throw "Invalid NEXUS ZERO X project. Missing: $file"
    }
}

# Validate Docker Compose project ownership.
foreach ($container in @(
    'nexus-final-postgres',
    'nexus-final-sandbox'
)) {
    $labelsJson = docker inspect --format '{{json .Config.Labels}}' $container

    if ($LASTEXITCODE -ne 0 -or -not $labelsJson) {
        throw "Cannot inspect container: $container"
    }

    $labels = $labelsJson | ConvertFrom-Json

    $owner = $labels.'com.docker.compose.project'
    $workingDir = $labels.'com.docker.compose.project.working_dir'

    if ($owner -ne 'nexus-final') {
        throw "Invalid Docker environment: $container"
    }

    if (-not $workingDir) {
        throw "Missing Docker project directory: $container"
    }

    if ($workingDir -ne $projectRoot) {
        throw "Container $container belongs to another project directory. Expected: $projectRoot. Actual: $workingDir"
    }

    Write-Host "Docker environment verified: $container" -ForegroundColor Green
}

Push-Location $projectRoot
try {
    $id = 'demo-final-' + [guid]::NewGuid().ToString('N')
    Write-Host "NEXUS ZERO X - FINAL DEMO"
    Write-Host "Scenario: $Scenario"
    Write-Host "Transaction: $id"

    # Allow previously rejected, parked incidents; keep one active recovery at a time.
    $active = docker exec nexus-final-postgres psql -X -qAt `
        -v ON_ERROR_STOP=1 -U nexus_admin -d nexus_final_live `
        -c "SELECT COUNT(*) FROM public.transactions t WHERE t.status='PROCESSING' AND NOT EXISTS (SELECT 1 FROM nexus_security.parked_rejections p WHERE p.transaction_id=t.transaction_id);"
    if ($LASTEXITCODE -ne 0 -or $active -notmatch '^[0-9]+$' -or
        (-not $QueueFixture -and $active -ne '0')) {
        throw 'Existing processing incident or database unavailable. Review before starting.'
    }
    if ($QueueFixture) {
        $bad = docker exec nexus-final-postgres psql -X -qAt -v ON_ERROR_STOP=1 -U nexus_admin -d nexus_final_live `
            -c "SELECT count(*) FROM public.transactions t WHERE (t.status='UNCERTAIN' OR (t.status='PROCESSING' AND NOT EXISTS (SELECT 1 FROM nexus_security.parked_rejections p WHERE p.transaction_id=t.transaction_id))) AND (t.status='UNCERTAIN' OR t.is_synthetic IS NOT TRUE OR t.transaction_id NOT LIKE 'demo-final-%' OR EXISTS (SELECT 1 FROM nexus_security.recovery_requests r WHERE r.transaction_id=t.transaction_id));"
        if ($LASTEXITCODE -ne 0 -or $bad -ne '0') { throw 'Queue fixture blocked by existing unresolved state.' }
    }
    $health = Invoke-RestMethod 'http://127.0.0.1:18100/db-health' -TimeoutSec 15
    if ($health.database -ne 'connected') { throw 'Payment database unavailable.' }

    $sql = @'
BEGIN;
INSERT INTO public.accounts (account_id,balance)
VALUES (:'tx' || '-A',100.00), (:'tx' || '-B',0.00);
COMMIT;
'@
    $sql | docker exec -i nexus-final-postgres psql -X -v ON_ERROR_STOP=1 `
        -v "tx=$id" -U nexus_admin -d nexus_final_live
    if ($LASTEXITCODE -ne 0) { throw 'Synthetic account creation failed.' }

    $body = @{
        sender = "$id-A"
        receiver = "$id-B"
        amount = '25.00'
        tx_id = $id
    } | ConvertTo-Json
    $payment = Invoke-RestMethod 'http://127.0.0.1:18100/transfer' `
        -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 30
    if ($payment.status -ne 'COMPLETED' -or $payment.transaction_id -ne $id) {
        throw 'Payment response did not confirm the demo transaction.'
    }
    Write-Host 'PAYMENT API: COMPLETED'

    # Simulate an incident only on the uniquely generated demo transaction.
    # Financial postings and receipt must be correct before altering test state.
    $sql = @'
BEGIN;
SELECT set_config('nexus.demo_tx', :'tx', true);
SELECT set_config('nexus.demo_scenario', :'scenario', true);
SELECT set_config('nexus.demo_queue_fixture', :'queue_fixture', true);
DO $$
DECLARE
    v_tx text := current_setting('nexus.demo_tx');
    v_scenario text := current_setting('nexus.demo_scenario');
    v_count integer;
BEGIN
    IF v_tx !~ '^demo-final-[0-9a-f]{32}$' OR
       v_scenario NOT IN ('MARK_COMPLETED','RESTORE_MISSING_LEDGER') THEN
        RAISE EXCEPTION 'Invalid demo identity or scenario';
    END IF;
    PERFORM 1 FROM public.transactions
    WHERE transaction_id=v_tx AND status='COMPLETED'
      AND sender_id=v_tx || '-A' AND receiver_id=v_tx || '-B'
      AND amount=25.00 AND payment_service_status='SUCCEEDED'
      AND ledger_service_status='POSTED'
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Unexpected payment state'; END IF;
    IF EXISTS (SELECT 1 FROM public.transactions t WHERE t.status='PROCESSING'
        AND NOT EXISTS (SELECT 1 FROM nexus_security.parked_rejections p WHERE p.transaction_id=t.transaction_id)
        AND (NOT current_setting('nexus.demo_queue_fixture')::boolean OR t.is_synthetic IS NOT TRUE
            OR t.transaction_id NOT LIKE 'demo-final-%' OR EXISTS (SELECT 1 FROM nexus_security.recovery_requests r WHERE r.transaction_id=t.transaction_id))) THEN
        RAISE EXCEPTION 'Another processing incident exists';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM nexus_payment.payment_receipts
        WHERE transaction_id=v_tx AND sender_id=v_tx || '-A'
          AND receiver_id=v_tx || '-B' AND amount=25.00 AND executed_at IS NOT NULL)
       OR (SELECT count(*) FROM public.ledger_entries WHERE transaction_id=v_tx) <> 2
       OR (SELECT count(*) FROM public.ledger_entries WHERE transaction_id=v_tx
            AND account_id=v_tx || '-A' AND entry_type='DEBIT' AND amount=25.00) <> 1
       OR (SELECT count(*) FROM public.ledger_entries WHERE transaction_id=v_tx
            AND account_id=v_tx || '-B' AND entry_type='CREDIT' AND amount=25.00) <> 1
       OR NOT EXISTS (SELECT 1 FROM public.accounts WHERE account_id=v_tx || '-A' AND balance=75.00)
       OR NOT EXISTS (SELECT 1 FROM public.accounts WHERE account_id=v_tx || '-B' AND balance=25.00)
    THEN RAISE EXCEPTION 'Initial demo financial evidence mismatch'; END IF;

    UPDATE public.transactions
    SET status='PROCESSING', payment_service_status='SUCCEEDED',
        ledger_service_status='POSTED',
        is_synthetic=true, is_generated_transaction=true,
        recovery_required=true, failure_injected=true
    WHERE transaction_id=v_tx;
    IF v_scenario='RESTORE_MISSING_LEDGER' THEN
        UPDATE public.transactions SET ledger_service_status='PENDING'
        WHERE transaction_id=v_tx;
        DELETE FROM public.ledger_entries
        WHERE transaction_id=v_tx AND account_id=v_tx || '-B'
          AND entry_type='CREDIT' AND amount=25.00;
        GET DIAGNOSTICS v_count = ROW_COUNT;
        IF v_count <> 1 THEN RAISE EXCEPTION 'Expected one synthetic CREDIT'; END IF;
        IF (nexus_security.validate_ledger_recovery(v_tx)->>'valid') IS DISTINCT FROM 'true' THEN
            RAISE EXCEPTION 'Ledger simulation is not eligible';
        END IF;
    END IF;
    INSERT INTO public.audit_logs(transaction_id,service_name,event_type,severity,actor,message)
    VALUES (v_tx,'monitor','INCIDENT_DETECTED','WARNING','synthetic-demo',
        CASE WHEN v_scenario='MARK_COMPLETED' THEN 'Final status missing after both postings'
             ELSE 'Synthetic CREDIT ledger entry missing after successful payment' END);
END $$;
COMMIT;
'@
    $fixtureMode = if ($QueueFixture) { 'true' } else { 'false' }
    $sql | docker exec -i nexus-final-postgres psql -X -v ON_ERROR_STOP=1 `
        -v "tx=$id" -v "scenario=$Scenario" -v "queue_fixture=$fixtureMode" -U nexus_admin -d nexus_final_live
    if ($LASTEXITCODE -ne 0) { throw 'Incident simulation failed.' }

    Write-Host 'SYNTHETIC INCIDENT CREATED'
    Write-Host "Transaction: $id"
    if ($PrepareOnly) {
        Write-Host 'Fixture prepared only; no Agent or recovery execution was started.'
        return
    }
    Write-Host 'Starting the existing autonomous recovery pipeline.'
    $pipelineArgs = @{ TransactionId = $id; WaitSeconds = $WaitSeconds }
    if ($Goal) { $pipelineArgs.Goal = $Goal }
    & (Join-Path $projectRoot 'recovery/run_recovery_pipeline.ps1') @pipelineArgs

    # A verified rejection is a normal outcome, not a successful recovery.
    $parkedSql = "SELECT EXISTS (SELECT 1 FROM nexus_security.parked_rejections WHERE transaction_id=:'tx');"
    $parked = @($parkedSql | docker exec -i nexus-final-postgres psql -X -qAt `
        -v ON_ERROR_STOP=1 -v "tx=$id" -U nexus_admin -d nexus_final_live)
    if ($LASTEXITCODE -ne 0 -or $parked.Count -ne 1) { throw 'Rejection verification failed.' }
    if ($parked[0] -ceq 't') {
        $health = Invoke-RestMethod 'http://127.0.0.1:18100/db-health' -TimeoutSec 15
        if ($health.database -ne 'connected') { throw 'Payment service is not restored.' }
        Write-Host 'FINAL DEMO: REJECTED; ACCOUNTS QUARANTINED; SERVICE AVAILABLE' -ForegroundColor Yellow
        Write-Host 'Manual review required; no recovery performed.'
        return
    }

    # Independent read-only confirmation; do not report PASS on timeout/no request.
    $sql = @'
SELECT t.status='COMPLETED'
   AND t.payment_service_status='SUCCEEDED'
   AND t.ledger_service_status='POSTED'
   AND t.is_synthetic IS TRUE
   AND r.status='COMPLETED' AND r.proposed_action=:'scenario'
   AND (SELECT count(*) FROM public.ledger_entries l WHERE l.transaction_id=t.transaction_id)=2
   AND EXISTS (SELECT 1 FROM public.ledger_entries l WHERE l.transaction_id=t.transaction_id
       AND l.entry_type='DEBIT' AND l.account_id=t.sender_id AND l.amount=t.amount)
   AND EXISTS (SELECT 1 FROM public.ledger_entries l WHERE l.transaction_id=t.transaction_id
       AND l.entry_type='CREDIT' AND l.account_id=t.receiver_id AND l.amount=t.amount)
   AND EXISTS (SELECT 1 FROM nexus_payment.payment_receipts p WHERE p.transaction_id=t.transaction_id
       AND p.sender_id=t.sender_id AND p.receiver_id=t.receiver_id AND p.amount=t.amount)
   AND EXISTS (SELECT 1 FROM public.accounts WHERE account_id=t.sender_id AND balance=75.00)
   AND EXISTS (SELECT 1 FROM public.accounts WHERE account_id=t.receiver_id AND balance=25.00)
   AND EXISTS (SELECT 1 FROM public.recovery_records rr WHERE rr.transaction_id=t.transaction_id
       AND rr.proposed_action=:'scenario' AND rr.status='APPLIED')
   AND EXISTS (SELECT 1 FROM nexus_security.recovery_approvals a WHERE a.transaction_id=t.transaction_id
       AND a.proposed_action=:'scenario' AND a.approval_status='APPROVED' AND a.used_at IS NOT NULL)
FROM public.transactions t
JOIN nexus_security.recovery_requests r ON r.transaction_id=t.transaction_id
WHERE t.transaction_id=:'tx';
'@
    $verified = @($sql | docker exec -i nexus-final-postgres psql -X -qAt `
        -v ON_ERROR_STOP=1 -v "tx=$id" -v "scenario=$Scenario" `
        -U nexus_admin -d nexus_final_live)
    if ($LASTEXITCODE -ne 0 -or $verified.Count -ne 1 -or $verified[0] -ne 't') {
        throw "Demo not verified. Review or resume existing transaction $id; do not create another incident."
    }
    $health = Invoke-RestMethod 'http://127.0.0.1:18100/db-health' -TimeoutSec 15
    if ($health.database -ne 'connected') { throw 'Payment service is not restored.' }
    Write-Host 'FINAL DEMO VERIFIED: PASS' -ForegroundColor Green
    Write-Host 'Receipt and both ledger entries verified; balances 75.00 / 25.00.'
    Write-Host "Transaction: $id"
}
finally {
    Pop-Location
}
