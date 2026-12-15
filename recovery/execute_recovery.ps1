
param(
    [Parameter(Mandatory=$true)]
    [long]$ApprovalId,
    [switch]$QueueMode
)

$ErrorActionPreference = "Stop"

if ($ApprovalId -le 0) {
    throw "Invalid approval ID"
}

$projectRoot = Split-Path $PSScriptRoot -Parent

Push-Location $projectRoot

try {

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


    # 4. Restore payment service

    Write-Host "[3] Restoring payment service..."

    $restoration = & "$PSScriptRoot\restore_service.ps1" `
        -ApprovalId $ApprovalId -AllowDeferred:$QueueMode

    $deferred = $QueueMode -and $restoration.RestorationDeferred -eq $true
    if ($restoration.RestorationPassed -ne $true -and -not $deferred) {

        throw "Recovery committed but service restoration failed"

    }


    # 5. Finalize autonomous recovery request

    Write-Host "[4] Finalizing autonomous recovery request..."

    $sql = @'
UPDATE nexus_security.recovery_requests AS r

SET status = 'COMPLETED'

FROM nexus_security.recovery_approvals AS a

JOIN public.transactions AS t
ON t.transaction_id = a.transaction_id

WHERE a.approval_id = :'approval_id'::BIGINT

AND r.transaction_id = a.transaction_id
AND r.proposed_action = a.proposed_action
AND r.proposed_action = :'action'
AND r.status = 'WAITING_FOR_APPROVAL'

AND a.approval_status = 'APPROVED'
AND a.used_at IS NOT NULL
AND a.evidence_id IS NOT NULL

AND t.status = 'COMPLETED'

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

)

RETURNING r.request_id;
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

    Pop-Location

}
