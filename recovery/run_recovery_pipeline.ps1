
param(
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_.:-]{0,99}$')]
    [string]$TransactionId,

    [ValidateLength(1, 2000)]
    [string]$Goal,

    [ValidateRange(10, 1800)]
    [int]$WaitSeconds = 600,

    [switch]$NonBlocking,
    [switch]$QueueMode
)

$ErrorActionPreference = "Stop"

$projectRoot = Split-Path $PSScriptRoot -Parent

# Serialize supported orchestrator invocations on this Windows host.
$mutex = [System.Threading.Mutex]::new($false, 'Local\NexusZeroXRecoveryPipeline')
$lockHeld = $false
$stage = "ORCHESTRATOR_GATE"
Push-Location $projectRoot

try {
    try { $lockHeld = $mutex.WaitOne(0) }
    catch [System.Threading.AbandonedMutexException] {
        $lockHeld = $true
        throw "Previous orchestrator was interrupted; review state before retrying"
    }
    if (-not $lockHeld) { throw "Another recovery orchestrator is running" }
    if ($QueueMode -and -not $TransactionId) { throw "Queue mode requires a transaction ID" }
    if ($QueueMode) {
        # Do not allow ambiguous, non-synthetic, or overlapping unresolved incidents.
        $sql = @'
SELECT CASE WHEN EXISTS (
  SELECT 1 FROM public.transactions t
  WHERE t.transaction_id = :'tx' AND t.is_synthetic IS TRUE AND t.status = 'PROCESSING'
    AND NOT EXISTS (SELECT 1 FROM nexus_security.parked_rejections p WHERE p.transaction_id=t.transaction_id)
    AND NOT EXISTS (
      SELECT 1 FROM public.transactions x
      WHERE x.transaction_id <> t.transaction_id AND x.status IN ('PROCESSING','UNCERTAIN')
        AND (x.sender_id IN (t.sender_id,t.receiver_id) OR x.receiver_id IN (t.sender_id,t.receiver_id))
    )
) AND NOT EXISTS (
  SELECT 1 FROM public.transactions x
  WHERE x.status = 'UNCERTAIN' OR (x.status = 'PROCESSING' AND x.is_synthetic IS NOT TRUE)
) AND NOT EXISTS (
  SELECT 1 FROM nexus_security.recovery_requests r
  JOIN public.transactions t ON t.transaction_id=r.transaction_id
  WHERE r.transaction_id <> :'tx' AND t.status='PROCESSING'
    AND r.status IN ('PROCESSING','WAITING_FOR_APPROVAL','FAILED')
) THEN 'READY' ELSE 'BLOCKED' END;
'@
        $gate = $sql | docker exec -i nexus-final-postgres psql -X -qAt -v ON_ERROR_STOP=1 `
            -v "tx=$TransactionId" -U nexus_admin -d nexus_final_live
        if ($LASTEXITCODE -ne 0 -or $gate -cne 'READY') {
            throw "Queue safety gate blocked this incident; manual review required"
        }
    }

    $stage = "STATE_READ"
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


    function Set-RejectedRecoveryRequest {
        param(
            [long]$RequestId,
            [long]$ApprovalId
        )

        $sql = "UPDATE nexus_security.recovery_requests AS r
        SET status = 'REJECTED'
        FROM nexus_security.recovery_approvals AS a
        WHERE r.request_id = :'request_id'::BIGINT
        AND a.approval_id = :'approval_id'::BIGINT
        AND r.transaction_id = a.transaction_id
        AND r.proposed_action = a.proposed_action
        AND r.status = 'WAITING_FOR_APPROVAL'
        AND a.approval_status = 'REJECTED'
        AND a.used_at IS NULL
        AND a.approval_id = (
            SELECT MAX(b.approval_id)
            FROM nexus_security.recovery_approvals AS b
            WHERE b.transaction_id = r.transaction_id
            AND b.proposed_action = r.proposed_action
        )
        RETURNING r.request_id;"

        $result = @(
            $sql | docker exec -i nexus-final-postgres psql `
                -X -qAt -v ON_ERROR_STOP=1 `
                -v "request_id=$RequestId" `
                -v "approval_id=$ApprovalId" `
                -U nexus_admin -d nexus_final_live
        )

        if ($LASTEXITCODE -ne 0 -or
            $result.Count -ne 1 -or
            $result[0] -ne "$RequestId") {
            throw "Rejection reconciliation failed. Recovery blocked."
        }

        Write-Host "RECOVERY REQUEST MARKED REJECTED"
    }

    $stage = "INCIDENT_DISCOVERY"
    # 1. Detect a synthetic incident automatically.

    if (-not $TransactionId) {

        Write-Host "[1] Detecting financial incident..."

        $sql = @'
SELECT transaction_id

FROM public.transactions

WHERE is_synthetic IS TRUE

AND status = 'PROCESSING'
AND NOT EXISTS (SELECT 1 FROM nexus_security.parked_rejections p
                WHERE p.transaction_id = transactions.transaction_id)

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

    $stage = "STATE_READ"
    $state = Get-RecoveryState -Id $TransactionId

    if ($state.request_status -eq "REJECTED" -and
        $state.approval_status -eq "REJECTED" -and
        $null -eq $state.used_at -and
        $state.tx_status -eq "PROCESSING") {

        Write-Host "HUMAN DECISION: REJECTED" -ForegroundColor Yellow
        Write-Host "Recovery blocked successfully."
        Write-Host "No recovery executed."
        Write-Host "Manual review required."
        & "$PSScriptRoot\restore_service.ps1" -ApprovalId ([long]$state.approval_id) -AfterRejection -AllowDeferred:$QueueMode | Out-Host
        return
    }

    if ($state.is_synthetic -ne $true) {

        throw "Only synthetic transactions are supported"

    }

    if ($state.tx_status -eq "COMPLETED") {

        Write-Host "TRANSACTION ALREADY COMPLETED"

        return

    }


    # 2. Run the original autonomous AI Agent.

    if (-not $state.request_id) {

        $stage = "AI_INVESTIGATION"
        Write-Host "[2] Starting autonomous AI investigation..."

        $goalArgs = @()
        if ($Goal) { $goalArgs = @('-e', "RECOVERY_GOAL=$Goal") }
        docker compose -p nexus-final run `
            --rm -T --no-deps `
            -e "TRANSACTION_ID=$TransactionId" @goalArgs `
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
            -c "SELECT COUNT(*) FROM public.transactions t WHERE t.status='PROCESSING' AND NOT EXISTS (SELECT 1 FROM nexus_security.parked_rejections p WHERE p.transaction_id=t.transaction_id);"

        if ($LASTEXITCODE -ne 0 -or
            $processingCount -notmatch '^[1-9][0-9]*$' -or
            (-not $QueueMode -and $processingCount -ne "1")) {

            throw "Recovery requires exactly one unparked processing transaction"

        }

        $stage = "SECURE_PREPARATION"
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


    $stage = "HUMAN_APPROVAL"
    # 4. Wait for an independent human decision.
    
    # 4. Asynchronous Slack human approval.

    Write-Host ""
    Write-Host "[4] Processing Slack human approval..." `
        -ForegroundColor Yellow

    Write-Host "Approval ID: $approvalId"

    $deadline = (Get-Date).AddSeconds($WaitSeconds)

    while ($true) {

        # Verify the authoritative database state.
        $state = Get-RecoveryState -Id $TransactionId

        if ($state.approval_id -ne $approvalId) {
            throw "Approval identity changed"
        }

        if ($state.request_status -ne "WAITING_FOR_APPROVAL") {
            throw "Recovery request state changed"
        }

        # Preserve existing manual approval fallback.
        if ($state.approval_ready -eq $true) {

            Write-Host "HUMAN APPROVAL VERIFIED" `
                -ForegroundColor Green

            break
        }

        if ($state.approval_status -eq "REJECTED") {
            Set-RejectedRecoveryRequest -RequestId ([long]$state.request_id) -ApprovalId $approvalId
            Write-Host "HUMAN DECISION: REJECTED" -ForegroundColor Yellow
            Write-Host "Recovery blocked successfully."
            Write-Host "No recovery executed."
            Write-Host "Manual review required."
            & "$PSScriptRoot\restore_service.ps1" -ApprovalId $approvalId -AfterRejection -AllowDeferred:$QueueMode | Out-Host
            return
        }

        if ($state.approval_status -eq "APPROVED") {
            throw "Approval expired, consumed or invalid"
        }

        # Perform one independent asynchronous bridge operation.
        $bridgeOutput = @(

            docker compose -p nexus-final run `
                --rm -T --no-deps `
                slack-bridge `
                --approval-id "$approvalId"

        )

        if ($LASTEXITCODE -ne 0) {
            throw "Slack approval bridge failed. Recovery blocked."
        }

        $bridgeResult = (
            ($bridgeOutput -join "`n") | ConvertFrom-Json
        )

        Write-Host "Slack status: $($bridgeResult.status)"

        if ($bridgeResult.status -eq "SUBMISSION_UNKNOWN") {

            Write-Warning "Slack submission could not be confirmed."
            Write-Warning "Request ID: $($bridgeResult.request_id)"
            Write-Warning "Manual reconciliation required."
            Write-Warning "No recovery was executed."

            return
        }

        # Re-read PostgreSQL after the bridge operation.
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

        if ($state.approval_status -eq "REJECTED" -or
            $bridgeResult.status -eq "REJECTED") {

            Set-RejectedRecoveryRequest -RequestId ([long]$state.request_id) -ApprovalId $approvalId
            Write-Host "HUMAN DECISION: REJECTED" -ForegroundColor Yellow
            Write-Host "Recovery blocked successfully."
            Write-Host "No recovery executed."
            Write-Host "Manual review required."
            & "$PSScriptRoot\restore_service.ps1" -ApprovalId $approvalId -AfterRejection -AllowDeferred:$QueueMode | Out-Host
            return
        }

        if ($bridgeResult.status -ne "PENDING") {

            throw "Invalid Slack authorization state: $($bridgeResult.status)"
        }

        if ($NonBlocking -or (Get-Date) -ge $deadline) {

            Write-Host "RECOVERY PENDING HUMAN APPROVAL"
            Write-Host "Request UUID: $($bridgeResult.request_id)"
            Write-Host "Recovery can resume using the same transaction."

            Write-Warning "No recovery was executed."
            Write-Warning "Service remains isolated."

            return
        }

        $pollSeconds = [int]$bridgeResult.poll_interval_seconds

        if ($pollSeconds -le 0) {
            throw "Invalid approval polling configuration"
        }

        Start-Sleep -Seconds $pollSeconds
    }


    $stage = "SECURE_EXECUTION_OR_FINALIZATION"
    # 5. Execute only after verified human approval.

    Write-Host "[5] Executing secure recovery..."

    $executed = & "$PSScriptRoot\execute_recovery.ps1" `
        -ApprovalId $approvalId -QueueMode:$QueueMode

    $deferred = $QueueMode -and $executed.ServiceStatus -eq 'DEFERRED_ISOLATED' -and
        $executed.RecoveryStatus -eq 'COMPLETED' -and $executed.RequestStatus -eq 'COMPLETED' -and
        $executed.VerificationStatus -eq 'PASSED'
    if ($executed.PipelinePassed -ne $true -and -not $deferred) {

        throw "Recovery pipeline failed"

    }


    # 6. Report the verified final result.

    Write-Host ""
    Write-Host "========================================"
    if ($deferred) {
        Write-Host "INCIDENT RECOVERED; QUEUE STILL ACTIVE" -ForegroundColor Yellow
    } else {
        Write-Host "AUTONOMOUS RECOVERY PIPELINE COMPLETED" -ForegroundColor Green
    }
    Write-Host "========================================"

    $executed | Format-List | Out-Host

}
catch {
    # Preserve the authoritative database state; never retry a write blindly.
    Write-Warning "RECOVERY PAUSED: $stage. Inspect persisted state before retrying."
    try {
        $runtime = Join-Path $projectRoot 'runtime'
        [void][System.IO.Directory]::CreateDirectory($runtime)
        $entry = [ordered]@{
            timestamp_utc = [DateTime]::UtcNow.ToString('o')
            transaction_id = $TransactionId
            stage = $stage
            outcome = 'PAUSED_REQUIRES_REVIEW'
        } | ConvertTo-Json -Compress
        Add-Content -LiteralPath (Join-Path $runtime 'recovery-errors.jsonl') -Value $entry -Encoding UTF8 -ErrorAction Stop
    } catch {
        Write-Warning "Local recovery error journal unavailable. Review console and database."
    }
    throw
}
finally {
    if ($lockHeld) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
    Pop-Location
}
