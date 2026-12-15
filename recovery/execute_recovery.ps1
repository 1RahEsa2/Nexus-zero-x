
param(
    [Parameter(Mandatory=$true)]
    [long]$ApprovalId,
    [switch]$QueueMode,
    [switch]$ReconcileOnly
)

$ErrorActionPreference = "Stop"

if ($ApprovalId -le 0) {
    throw "Invalid approval ID"
}

$projectRoot = Split-Path $PSScriptRoot -Parent

$reconcileMutex = $null
$reconcileLock = $false
Push-Location $projectRoot

try {
    if ($ReconcileOnly) {
        # Reconciliation is deliberately separate from financial execution.
        $reconcileMutex = [System.Threading.Mutex]::new($false, 'Local\NexusZeroXRecoveryPipeline')
        try { $reconcileLock = $reconcileMutex.WaitOne(0) }
        catch [System.Threading.AbandonedMutexException] {
            $reconcileLock = $true
            throw "Previous orchestrator was interrupted; inspect state before reconciliation"
        }
        if (-not $reconcileLock) { throw "Another recovery orchestrator is running" }
        $sql = @'
SELECT a.proposed_action
FROM nexus_security.recovery_approvals a
JOIN public.transactions t ON t.transaction_id = a.transaction_id
WHERE a.approval_id = :'approval_id'::bigint
  AND a.approval_status = 'APPROVED' AND a.used_at IS NOT NULL
  AND a.evidence_id IS NOT NULL AND t.status = 'COMPLETED'
  AND t.is_synthetic IS TRUE
  AND a.proposed_action IN ('MARK_COMPLETED','RESTORE_MISSING_LEDGER');
'@
        $actions = @($sql | docker exec -i nexus-final-postgres psql -X -qAt -v ON_ERROR_STOP=1 -v "approval_id=$ApprovalId" -U nexus_admin -d nexus_final_live)
        if ($LASTEXITCODE -ne 0 -or $actions.Count -ne 1 -or $actions[0] -cnotin @('MARK_COMPLETED','RESTORE_MISSING_LEDGER')) {
            throw "Reconciliation blocked: no committed approved recovery found"
        }
        $recoveryAction = $actions[0]
        Write-Host "RECONCILIATION ONLY: financial worker will not run"
    } else {

    # 1. Verify service isolation

    Write-Host "[1] Checking service isolation..."

    $serviceState = docker inspect `
        --format '{{.State.Status}}' nexus-final-payment

    if ($LASTEXITCODE -ne 0 -or
        $serviceState -cne "exited") {

        throw "Recovery blocked: Service not isolated"
    }


    # 2. Execute the approved recovery action

    Write-Host "[2] Executing verified recovery..."

    $sql = @"
BEGIN ISOLATION LEVEL SERIALIZABLE;

SELECT nexus_security.execute_approved_recovery(
    $ApprovalId
);

COMMIT;
"@

    $result = @(

        docker compose -p nexus-final --profile tools run `
            --rm -T --no-deps `
            recovery-worker psql `
            -X -qAt -w `
            -v ON_ERROR_STOP=1 `
            -h postgres `
            -U nexus_recovery_worker `
            -d nexus_final_live `
            -c $sql

    )

    if ($LASTEXITCODE -ne 0) {

        throw "Secure recovery failed"

    }


    # 3. Verify recovery result

    $acceptedResults = @(

        "RECOVERY VERIFIED SUCCESSFULLY",

        "LEDGER RECOVERY VERIFIED SUCCESSFULLY"

    )

    if (
        $result.Count -ne 1 -or
        $acceptedResults -cnotcontains $result[0]
    ) {

        throw "Recovery verification failed"

    }

    Write-Host $result[0] -ForegroundColor Green

    $recoveryAction = if (
        $result[0] -ceq
        "LEDGER RECOVERY VERIFIED SUCCESSFULLY"
    ) {

        "RESTORE_MISSING_LEDGER"

    }
    else {

        "MARK_COMPLETED"

    }

    Write-Host "Recovery action: $recoveryAction"


    }

    # 4. Finalize the verified financial outcome before restoring service

    Write-Host "[3] Finalizing autonomous recovery request..."

    $sql = @'
WITH verified AS MATERIALIZED (
SELECT r.request_id, r.status
FROM nexus_security.recovery_requests AS r
JOIN nexus_security.recovery_approvals AS a
ON r.transaction_id = a.transaction_id
AND r.proposed_action = a.proposed_action

JOIN public.transactions AS t
ON t.transaction_id = a.transaction_id

WHERE a.approval_id = :'approval_id'::BIGINT

AND r.transaction_id = a.transaction_id
AND r.proposed_action = a.proposed_action
AND r.proposed_action = :'action'
AND r.status IN ('WAITING_FOR_APPROVAL','COMPLETED')

AND a.approval_status = 'APPROVED'
AND a.used_at IS NOT NULL
AND a.evidence_id IS NOT NULL

AND t.status = 'COMPLETED'
AND t.is_synthetic IS TRUE

AND EXISTS (

    SELECT 1

    FROM public.recovery_records AS rr

    WHERE rr.transaction_id = t.transaction_id

    AND rr.status = 'APPLIED'

    AND rr.proposed_action = r.proposed_action

    AND rr.applied_at = a.used_at

    AND rr.sandbox_result @> jsonb_build_object(

        'approval_id', a.approval_id,

        'evidence_id', a.evidence_id

    )
    AND (a.proposed_action = 'MARK_COMPLETED' OR (
        t.payment_service_status = 'SUCCEEDED'
        AND t.ledger_service_status = 'POSTED'
        AND t.recovery_required IS FALSE
        AND rr.sandbox_result @> '{"balances_unchanged":true,"verification":"passed"}'::jsonb
    ))

)

FOR UPDATE OF r
), finalized AS (
    UPDATE nexus_security.recovery_requests r
    SET status = 'COMPLETED'
    FROM verified v
    WHERE r.request_id = v.request_id AND v.status = 'WAITING_FOR_APPROVAL'
      AND r.status = 'WAITING_FOR_APPROVAL'
    RETURNING r.request_id
)
SELECT request_id FROM finalized
UNION ALL
SELECT request_id FROM verified WHERE status = 'COMPLETED';
'@

    $completedRequest = @(

        $sql | docker exec -i nexus-final-postgres psql `
            -X -qAt `
            -v ON_ERROR_STOP=1 `
            -v "approval_id=$ApprovalId" `
            -v "action=$recoveryAction" `
            -U nexus_admin `
            -d nexus_final_live

    )

    if (
        $LASTEXITCODE -ne 0 -or
        $completedRequest.Count -ne 1 -or
        $completedRequest[0] -notmatch '^[1-9][0-9]*$'
    ) {

        throw "Recovery executed but request finalization failed"

    }

    Write-Host "AUTONOMOUS REQUEST COMPLETED" `
        -ForegroundColor Green

    Write-Host "Request ID: $($completedRequest[0])"


    # 5. Restore payment service

    Write-Host "[4] Restoring payment service..."

    $restoration = & "$PSScriptRoot\restore_service.ps1" `
        -ApprovalId $ApprovalId -AllowDeferred:$QueueMode

    $deferred = $QueueMode -and $restoration.RestorationDeferred -eq $true
    if ($restoration.RestorationPassed -ne $true -and -not $deferred) {

        throw "Recovery committed but service restoration failed"

    }


    # 6. Return final result

    Write-Host ""

    if ($deferred) {
        Write-Host "RECOVERY VERIFIED; PAYMENT REMAINS ISOLATED" -ForegroundColor Yellow
    } else {
        Write-Host "RECOVERY PIPELINE COMPLETED" -ForegroundColor Green
    }

    [PSCustomObject]@{

        RequestId = [long]$completedRequest[0]

        ApprovalId = $ApprovalId

        ProposedAction = $recoveryAction

        RecoveryStatus = "COMPLETED"

        RequestStatus = "COMPLETED"

        VerificationStatus = "PASSED"

        ServiceStatus = $(if ($deferred) { "DEFERRED_ISOLATED" } else { "RESTORED" })

        PipelinePassed = (-not $deferred)

    }

}
finally {
    if ($reconcileLock) { $reconcileMutex.ReleaseMutex() }
    if ($null -ne $reconcileMutex) { $reconcileMutex.Dispose() }

    Pop-Location

}
