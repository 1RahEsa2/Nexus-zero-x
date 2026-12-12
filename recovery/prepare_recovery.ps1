
param(
    [Parameter(Mandatory=$true)]
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_.:-]{0,99}$')]
    [string]$TransactionId
)

$ErrorActionPreference = "Stop"

$projectRoot = Split-Path $PSScriptRoot -Parent

$requestClaimed = $false

Push-Location $projectRoot

try {

    # 0. Validate the autonomous recovery request

    Write-Host "[0] Validating autonomous recovery request..."

    $sql = @'
WITH eligible AS MATERIALIZED (

    SELECT
        t.transaction_id,
        r.proposed_action

    FROM public.transactions AS t

    JOIN nexus_security.recovery_requests AS r
    ON r.transaction_id = t.transaction_id

    WHERE t.transaction_id = :'tx_id'

    AND t.is_synthetic IS TRUE

    AND t.status = 'PROCESSING'

    AND r.status = 'REQUESTED'

    AND CASE

        WHEN r.proposed_action = 'MARK_COMPLETED'

        THEN

            t.payment_service_status = 'SUCCEEDED'

            AND t.ledger_service_status = 'POSTED'

            AND EXISTS (

                SELECT 1

                FROM public.ledger_entries AS l

                WHERE l.transaction_id = t.transaction_id

                HAVING COUNT(*) = 2

                AND COUNT(*) FILTER (

                    WHERE l.entry_type = 'DEBIT'

                    AND l.account_id = t.sender_id

                    AND l.amount = t.amount

                ) = 1

                AND COUNT(*) FILTER (

                    WHERE l.entry_type = 'CREDIT'

                    AND l.account_id = t.receiver_id

                    AND l.amount = t.amount

                ) = 1

            )

        WHEN r.proposed_action = 'RESTORE_MISSING_LEDGER'

        THEN

            nexus_security.validate_ledger_recovery(
                t.transaction_id
            )->>'valid' = 'true'

        ELSE FALSE

    END

    AND NOT EXISTS (

        SELECT 1

        FROM public.recovery_records AS rr

        WHERE rr.transaction_id = t.transaction_id

        AND rr.status = 'APPLIED'

    )

    AND NOT EXISTS (

        SELECT 1

        FROM nexus_security.recovery_approvals AS a

        WHERE a.transaction_id = t.transaction_id

        AND a.used_at IS NULL

        AND a.approval_status IN (
            'PENDING',
            'APPROVED'
        )

    )

    FOR UPDATE OF t

)

UPDATE nexus_security.recovery_requests AS r

SET status = 'PROCESSING'

FROM eligible AS e

WHERE r.transaction_id = e.transaction_id

AND r.proposed_action = e.proposed_action

AND r.status = 'REQUESTED'

RETURNING jsonb_build_object(

    'request_id', r.request_id,

    'action', r.proposed_action

)::TEXT;
'@

    $requestOutput = @(

        $sql | docker exec -i nexus-final-postgres psql `
            -X -qAt `
            -v ON_ERROR_STOP=1 `
            -v "tx_id=$TransactionId" `
            -U nexus_admin `
            -d nexus_final_live

    )

    if ($LASTEXITCODE -ne 0) {
        throw "Recovery request validation failed"
    }

    if ($requestOutput.Count -ne 1) {
        throw "No eligible autonomous recovery request"
    }

    $requestClaimed = $true

    $request = $requestOutput[0] | ConvertFrom-Json

    $requestId = [long]$request.request_id

    $proposedAction = [string]$request.action

    if ($requestId -le 0 -or
        @(
            "MARK_COMPLETED",
            "RESTORE_MISSING_LEDGER"
        ) -cnotcontains $proposedAction) {

        throw "Invalid recovery request"

    }

    Write-Host "AUTONOMOUS REQUEST VERIFIED" `
        -ForegroundColor Green

    Write-Host "Request ID: $requestId"
    Write-Host "AI selected action: $proposedAction"


    # 1. Isolate payment service

    Write-Host "[1] Isolating payment service..."

    docker compose -p nexus-final stop payment-service |
        Out-Host

    if ($LASTEXITCODE -ne 0) {
        throw "Service isolation failed"
    }

    $serviceState = docker inspect `
        --format '{{.State.Status}}' nexus-final-payment

    if ($LASTEXITCODE -ne 0 -or
        $serviceState -cne "exited") {

        throw "Payment service is not isolated"

    }


    # 2. Create verified sandbox clone

    Write-Host "[2] Creating verified sandbox clone..."

    $cloneResults = @(

        & "$PSScriptRoot\clone_sandbox.ps1" |

        Where-Object {
            $_.PSObject.Properties["CloneDb"]
        }

    )

    if ($cloneResults.Count -ne 1 -or
        $cloneResults[0].IntegrityPassed -ne $true) {

        throw "Sandbox clone verification failed"

    }

    $cloneResult = $cloneResults[0]


    # 3. Select the sandbox simulation

    Write-Host "[3] Running sandbox simulation..."

    switch ($proposedAction) {

        "MARK_COMPLETED" {

            $simulationOutput = @(

                docker compose -p nexus-final --profile tools run `
                    --rm -T --no-deps sandbox-app `
                    python -m nexus_zero_x.services.recovery.sandbox_validate_clone `
                    $cloneResult.CloneDb $TransactionId

            )

        }

        "RESTORE_MISSING_LEDGER" {

            $simulationOutput = @(

                Get-Content `
                    "$PSScriptRoot\simulate_ledger_recovery.sql" `
                    -Raw |

                docker exec -i nexus-final-sandbox psql `
                    -X -P pager=off `
                    -v ON_ERROR_STOP=1 `
                    -v "tx_id=$TransactionId" `
                    -v "clone_db=$($cloneResult.CloneDb)" `
                    -v "persist_validation=true" `
                    -U sandbox_admin `
                    -d $cloneResult.CloneDb

            )

        }

        default {
            throw "Unsupported recovery action"
        }

    }

    if ($LASTEXITCODE -ne 0) {
        throw "Sandbox simulation failed"
    }

    $simulationOutput | Out-Host

    $validationIds = @(

        $simulationOutput | ForEach-Object {

            if ($_ -match '^\s*Validation record:\s*([1-9][0-9]*)\s*$') {

                [long]$Matches[1]

            }

        }

    )

    if ($validationIds.Count -ne 1) {
        throw "Invalid simulation result"
    }

    $validationId = $validationIds[0]


    # 4. Register trusted evidence

    Write-Host "[4] Registering trusted evidence..."

    $evidence = & "$PSScriptRoot\register_evidence.ps1" `
        -CloneResult $cloneResult `
        -TransactionId $TransactionId `
        -ValidationId $validationId `
        -ProposedAction $proposedAction

    if ($evidence.RegistrationPassed -ne $true) {
        throw "Evidence registration failed"
    }

    if ($evidence.ProposedAction -cne $proposedAction) {
        throw "Evidence action mismatch"
    }


    # 5. Request human approval

    Write-Host "[5] Requesting human approval..."

    $approval = & "$PSScriptRoot\request_approval.ps1" `
        -EvidenceId $evidence.EvidenceId

    if ($approval.RequestCreated -ne $true) {
        throw "Approval request failed"
    }


    # 6. Update autonomous recovery request

    Write-Host "[6] Updating recovery request status..."

    $sql = @'
UPDATE nexus_security.recovery_requests AS r

SET status = 'WAITING_FOR_APPROVAL'

FROM nexus_security.recovery_approvals AS a

WHERE r.request_id = :'request_id'::BIGINT

AND r.status = 'PROCESSING'

AND a.approval_id = :'approval_id'::BIGINT

AND a.evidence_id = :'evidence_id'::BIGINT

AND a.transaction_id = r.transaction_id

AND a.proposed_action = r.proposed_action

AND a.approval_status = 'PENDING'

AND a.used_at IS NULL

RETURNING r.request_id;
'@

    $updatedRequests = @(

        $sql | docker exec -i nexus-final-postgres psql `
            -X -qAt `
            -v ON_ERROR_STOP=1 `
            -v "request_id=$requestId" `
            -v "approval_id=$($approval.ApprovalId)" `
            -v "evidence_id=$($evidence.EvidenceId)" `
            -U nexus_admin `
            -d nexus_final_live

    )

    if (
        $LASTEXITCODE -ne 0 -or
        $updatedRequests.Count -ne 1 -or
        $updatedRequests[0] -ne "$requestId"
    ) {

        throw "Recovery request status update failed"

    }


    # 7. Return preparation result

    Write-Host ""

    Write-Host "RECOVERY PREPARATION COMPLETED" `
        -ForegroundColor Green

    Write-Host "WAITING FOR HUMAN APPROVAL" `
        -ForegroundColor Yellow

    [PSCustomObject]@{

        RequestId = $requestId

        TransactionId = $TransactionId

        ProposedAction = $proposedAction

        CloneDb = $cloneResult.CloneDb

        ValidationId = $validationId

        EvidenceId = $evidence.EvidenceId

        ApprovalId = $approval.ApprovalId

        Status = "WAITING_FOR_APPROVAL"

    }

}
catch {

    if ($requestClaimed) {

        Write-Warning "Recovery preparation interrupted."

        Write-Warning "Request requires review before retrying."

        Write-Warning "Check evidence, approval and service status."

    }

    throw

}
finally {

    Pop-Location

}
