
param(
    [Parameter(Mandatory=$true)]
    [long]$ApprovalId
)

$ErrorActionPreference = "Stop"

if ($ApprovalId -le 0) {
    throw "Invalid approval ID"
}

# 1. Verify recovery status

$sql = @'
SELECT CASE WHEN EXISTS (

    SELECT 1
    FROM nexus_security.recovery_approvals a

    JOIN public.transactions t
    ON t.transaction_id = a.transaction_id

    JOIN public.recovery_records r
    ON r.transaction_id = t.transaction_id

    WHERE a.approval_id = :'approval_id'::BIGINT

    AND a.approval_status = 'APPROVED'
    AND a.used_at IS NOT NULL
    AND a.evidence_id IS NOT NULL

    AND t.status = 'COMPLETED'

    AND r.status = 'APPLIED'

    AND r.proposed_action = a.proposed_action

    AND a.proposed_action IN (
        'MARK_COMPLETED',
        'RESTORE_MISSING_LEDGER'
    )

    AND (
        a.proposed_action = 'MARK_COMPLETED'

        OR (
            a.proposed_action = 'RESTORE_MISSING_LEDGER'

            AND t.payment_service_status = 'SUCCEEDED'

            AND t.ledger_service_status = 'POSTED'

            AND t.recovery_required IS FALSE

            AND r.sandbox_result @> jsonb_build_object(
                'balances_unchanged', true,
                'verification', 'passed'
            )
        )
    )

    AND r.sandbox_result @> jsonb_build_object(
        'approval_id', a.approval_id,
        'evidence_id', a.evidence_id
    )

    AND r.applied_at = a.used_at

)

AND NOT EXISTS (
    SELECT 1
    FROM public.transactions
    WHERE status = 'PROCESSING'
)

THEN 'READY'
ELSE 'BLOCKED'
END;
'@

$result = $sql | docker exec -i nexus-final-postgres psql `
    -X -qAt `
    -v ON_ERROR_STOP=1 `
    -v "approval_id=$ApprovalId" `
    -U nexus_admin `
    -d nexus_final_live

if ($LASTEXITCODE -ne 0 -or $result -cne "READY") {
    throw "Service restoration blocked"
}


# 2. Start payment service

docker compose -p nexus-final start payment-service |
    Out-Host

if ($LASTEXITCODE -ne 0) {
    throw "Payment service startup failed"
}


# 3. Check service health

$healthy = $false

for ($i = 0; $i -lt 10; $i++) {

    try {

        $api = Invoke-WebRequest `
            -Uri "http://127.0.0.1:18100/health" `
            -UseBasicParsing `
            -TimeoutSec 5

        $db = Invoke-WebRequest `
            -Uri "http://127.0.0.1:18100/db-health" `
            -UseBasicParsing `
            -TimeoutSec 5

        if ($api.StatusCode -eq 200 -and
            $db.StatusCode -eq 200) {

            $healthy = $true
            break

        }

    } catch {

        Start-Sleep -Seconds 2

    }

}


# 4. Fail closed if health checks fail

if (-not $healthy) {

    docker compose -p nexus-final stop payment-service |
        Out-Host

    if ($LASTEXITCODE -ne 0) {
        throw "CRITICAL: Service isolation failed"
    }

    throw "Health check failed: Service isolated"

}


# 5. Return restoration result

Write-Host "SERVICE RESTORED SUCCESSFULLY" `
    -ForegroundColor Green

[PSCustomObject]@{
    ApprovalId = $ApprovalId
    Service = "payment-service"
    HealthStatus = "PASSED"
    RestorationPassed = $true
}
