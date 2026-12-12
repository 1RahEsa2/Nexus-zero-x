
param(

    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_.:-]{0,99}$')]
    [string]$TransactionId,

    [ValidateRange(10, 1800)]
    [int]$WaitSeconds = 600

)

$ErrorActionPreference = "Stop"

$projectRoot = Split-Path $PSScriptRoot -Parent

Push-Location $projectRoot

try {

    # Read the actual recovery state from PostgreSQL.

    function Get-RecoveryState {

        param([string]$Id)

        $sql = @'
SELECT jsonb_build_object(

    'transaction_id', t.transaction_id,
    'tx_status', t.status,
    'is_synthetic', t.is_synthetic,

    'request_id', r.request_id,
    'request_status', r.status,
    'action', r.proposed_action,

    'approval_id', a.approval_id,
    'approval_status', a.approval_status,
    'evidence_id', a.evidence_id,
    'used_at', a.used_at,

    'approval_ready', (
        a.approval_status = 'APPROVED'
        AND a.used_at IS NULL
        AND a.evidence_id IS NOT NULL
        AND a.expires_at > clock_timestamp()
    )

)::TEXT

FROM public.transactions AS t

LEFT JOIN nexus_security.recovery_requests AS r
ON r.transaction_id = t.transaction_id

LEFT JOIN LATERAL (

    SELECT *

    FROM nexus_security.recovery_approvals AS a

    WHERE a.transaction_id = t.transaction_id

    AND a.proposed_action = r.proposed_action

    ORDER BY a.approval_id DESC

    LIMIT 1

) AS a ON TRUE

WHERE t.transaction_id = :'tx_id';
'@

        $output = @(

            $sql | docker exec -i nexus-final-postgres psql `
                -X -qAt `
                -v ON_ERROR_STOP=1 `
                -v "tx_id=$Id" `
                -U nexus_admin `
                -d nexus_final_live

        )

        if (
            $LASTEXITCODE -ne 0 -or
            $output.Count -ne 1
        ) {

            throw "Unable to read recovery state"

        }

        return ($output[0] | ConvertFrom-Json)

    }


    Write-Host ""
    Write-Host "========================================"
    Write-Host "NEXUS ZERO X - RECOVERY ORCHESTRATOR"
    Write-Host "========================================"


    # 1. Detect a synthetic incident automatically.

    if (-not $TransactionId) {

        Write-Host "[1] Detecting financial incident..."

        $sql = @'
SELECT transaction_id

FROM public.transactions

WHERE is_synthetic IS TRUE

AND status = 'PROCESSING'

ORDER BY transaction_id;
'@

        $incidents = @(

            $sql | docker exec -i nexus-final-postgres psql `
                -X -qAt `
                -v ON_ERROR_STOP=1 `
                -U nexus_admin `
                -d nexus_final_live

        )

        if ($LASTEXITCODE -ne 0) {

            throw "Incident detection failed"

        }

        if ($incidents.Count -eq 0) {

            Write-Host "NO ACTIVE SYNTHETIC INCIDENTS"

            return

        }

        if ($incidents.Count -ne 1) {

            throw "Multiple incidents detected. Manual review required."

        }

        $TransactionId = $incidents[0]

    }

    Write-Host "Transaction: $TransactionId"

    $state = Get-RecoveryState -Id $TransactionId

    if ($state.is_synthetic -ne $true) {

        throw "Only synthetic transactions are supported"

    }

    if ($state.tx_status -eq "COMPLETED") {

        Write-Host "TRANSACTION ALREADY COMPLETED"

        return

    }


    # 2. Run the original autonomous AI Agent.

    if (-not $state.request_id) {

        Write-Host "[2] Starting autonomous AI investigation..."

        docker compose -p nexus-final run `
            --rm -T --no-deps `
            -e "TRANSACTION_ID=$TransactionId" `
            --entrypoint python `
            agent -m nexus_zero_x.agent |
            Out-Host

        if ($LASTEXITCODE -ne 0) {

            throw "AI investigation failed"

        }

        $state = Get-RecoveryState -Id $TransactionId

    }

    if (-not $state.request_id) {

        Write-Host "NO AUTOMATED RECOVERY REQUEST"

        Write-Host "Review the AI investigation findings."

        return

    }

    if (
        @(
            "MARK_COMPLETED",
            "RESTORE_MISSING_LEDGER"
        ) -cnotcontains $state.action
    ) {

        throw "Unsupported recovery action"

    }

    Write-Host "Request ID: $($state.request_id)"
    Write-Host "AI selected action: $($state.action)"


    # 3. Automatically prepare secure recovery.

    if ($state.request_status -eq "REQUESTED") {

        $processingCount = docker exec nexus-final-postgres psql `
            -X -qAt `
            -v ON_ERROR_STOP=1 `
            -U nexus_admin `
            -d nexus_final_live `
            -c "SELECT COUNT(*) FROM public.transactions WHERE status='PROCESSING';"

        if ($LASTEXITCODE -ne 0 -or
            $processingCount -ne "1") {

            throw "Recovery requires exactly one processing transaction"

        }

        Write-Host "[3] Preparing secure recovery..."

        $prepared = & "$PSScriptRoot\prepare_recovery.ps1" `
            -TransactionId $TransactionId

        $prepared | Format-List | Out-Host

        $state = Get-RecoveryState -Id $TransactionId

    }

    if ($state.request_status -ne "WAITING_FOR_APPROVAL") {

        throw "Request is not ready for human approval"

    }

    if (-not $state.approval_id -or
        -not $state.evidence_id) {

        throw "Trusted approval information is missing"

    }

    $approvalId = [long]$state.approval_id


    # 4. Wait for an independent human decision.

    Write-Host ""
    Write-Host "[4] Waiting for human approval..." `
        -ForegroundColor Yellow

    Write-Host "Approval ID: $approvalId"

    Write-Host "Open a separate PowerShell window."

    Write-Host "Review the trusted approval evidence."

    Write-Host "Use the authenticated human approval function."

    $deadline = (Get-Date).AddSeconds($WaitSeconds)

    while ($true) {

        $state = Get-RecoveryState -Id $TransactionId

        if ($state.approval_id -ne $approvalId) {

            throw "Approval identity changed"

        }

        if ($state.request_status -ne "WAITING_FOR_APPROVAL") {

            throw "Recovery request state changed"

        }

        if ($state.approval_ready -eq $true) {

            Write-Host "HUMAN APPROVAL VERIFIED" `
                -ForegroundColor Green

            break

        }

        if ($state.approval_status -eq "REJECTED") {

            throw "Human rejected recovery. Manual review required."

        }

        if ($state.approval_status -eq "APPROVED") {

            throw "Approval expired, consumed or invalid"

        }

        if ((Get-Date) -ge $deadline) {

            Write-Warning "Human approval waiting period ended."

            Write-Warning "No recovery was executed."

            Write-Warning "Service remains isolated."

            return

        }

        Start-Sleep -Seconds 2

    }


    # 5. Execute only after verified human approval.

    Write-Host "[5] Executing secure recovery..."

    $executed = & "$PSScriptRoot\execute_recovery.ps1" `
        -ApprovalId $approvalId

    if ($executed.PipelinePassed -ne $true) {

        throw "Recovery pipeline failed"

    }


    # 6. Report the verified final result.

    Write-Host ""
    Write-Host "========================================"
    Write-Host "AUTONOMOUS RECOVERY PIPELINE COMPLETED" `
        -ForegroundColor Green
    Write-Host "========================================"

    $executed | Format-List | Out-Host

}
finally {

    Pop-Location

}
