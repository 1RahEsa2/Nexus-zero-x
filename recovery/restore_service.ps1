
param(
    [Parameter(Mandatory=$true)]
    [long]$ApprovalId,
    [switch]$AfterRejection,
    [switch]$AllowDeferred
)

$ErrorActionPreference = "Stop"

if ($ApprovalId -le 0) {
    throw "Invalid approval ID"
}

# 1. Verify the deployed payment guard matches the reviewed source.
$source = Get-Content (Join-Path $PSScriptRoot '../database/security/13-payment_metadata.sql') -Raw
$match = [regex]::Match($source, '(?s)AS \$\$(.*?)\$\$;')
if (-not $match.Success -or $match.Groups[1].Value -notmatch 'Account quarantined: unresolved financial incident') {
    throw "Account quarantine source missing"
}
$body = $match.Groups[1].Value.Replace("`r`n", "`n")
$sha = [System.Security.Cryptography.SHA256]::Create()
try {
    $guardHash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($body))).Replace('-', '').ToLowerInvariant()
} finally { $sha.Dispose() }
$rejectionMode = if ($AfterRejection) { 'true' } else { 'false' }
$deferMode = if ($AllowDeferred) { 'true' } else { 'false' }

# 2. Verify recovery or an independently rejected and parked incident.

$sql = @'
SELECT CASE WHEN (
(NOT :'after_rejection'::boolean AND EXISTS (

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

 )
 OR (:'after_rejection'::boolean AND EXISTS (
    SELECT 1 FROM nexus_security.parked_rejections
    WHERE approval_id = :'approval_id'::bigint
 ))
)
AND EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = 'nexus_payment.execute_transfer(text,text,numeric,text)'::regprocedure
      AND p.prosecdef
      AND p.proowner = 'nexus_payment_owner'::regrole
      AND p.proconfig @> ARRAY['search_path=pg_catalog, pg_temp']
      AND encode(sha256(convert_to(replace(p.prosrc, E'\r\n', E'\n'), 'UTF8')), 'hex') = :'guard_hash'
)
THEN CASE WHEN NOT EXISTS (
    SELECT 1
    FROM public.transactions t
    WHERE t.status IN ('PROCESSING', 'UNCERTAIN')
      AND NOT EXISTS (SELECT 1 FROM nexus_security.parked_rejections p
                      WHERE p.transaction_id = t.transaction_id)
)

THEN 'READY'
WHEN :'allow_deferred'::boolean THEN 'DEFERRED'
ELSE 'BLOCKED' END
ELSE 'BLOCKED'
END;
'@

$result = $sql | docker exec -i nexus-final-postgres psql `
    -X -qAt `
    -v ON_ERROR_STOP=1 `
    -v "approval_id=$ApprovalId" `
    -v "after_rejection=$rejectionMode" `
    -v "guard_hash=$guardHash" `
    -v "allow_deferred=$deferMode" `
    -U nexus_admin `
    -d nexus_final_live

if ($LASTEXITCODE -ne 0) { throw "Service restoration validation failed" }
if ($result -ceq "DEFERRED" -and $AllowDeferred) {
    $serviceState = docker inspect --format '{{.State.Status}}' nexus-final-payment
    if ($LASTEXITCODE -ne 0 -or $serviceState -cne 'exited') {
        throw "Deferred restoration requires isolated payment service"
    }
    Write-Host "SERVICE RESTORATION DEFERRED: unresolved incidents remain" -ForegroundColor Yellow
    [PSCustomObject]@{
        ApprovalId = $ApprovalId
        Service = "payment-service"
        HealthStatus = "NOT_RUN"
        RestorationPassed = $false
        RestorationDeferred = $true
    }
    return
}
if ($result -cne "READY") { throw "Service restoration blocked" }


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

if ($AfterRejection) {
    Write-Host "SERVICE RESTORED IN ACCOUNT-QUARANTINE MODE" -ForegroundColor Green
} else {
    Write-Host "SERVICE RESTORED SUCCESSFULLY" -ForegroundColor Green
}

[PSCustomObject]@{
    ApprovalId = $ApprovalId
    Service = "payment-service"
    HealthStatus = "PASSED"
    RestorationPassed = $true
}
