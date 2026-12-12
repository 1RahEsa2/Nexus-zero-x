
param(
    [Parameter(Mandatory=$true)]
    [PSObject]$CloneResult,

    [Parameter(Mandatory=$true)]
    [string]$TransactionId,

    [Parameter(Mandatory=$true)]
    [long]$ValidationId,

    [ValidateSet(
        'MARK_COMPLETED',
        'RESTORE_MISSING_LEDGER'
    )]
    [string]$ProposedAction = 'MARK_COMPLETED'
)

$ErrorActionPreference = "Stop"

# 1. Select the correct evidence verifier

switch ($ProposedAction) {

    'MARK_COMPLETED' {
        $verifier = "verify_simulation.ps1"
    }

    'RESTORE_MISSING_LEDGER' {
        $verifier = "verify_ledger_simulation.ps1"
    }

}

$evidence = & "$PSScriptRoot\$verifier" `
    -CloneResult $CloneResult `
    -TransactionId $TransactionId `
    -ValidationId $ValidationId

if ($evidence.VerificationPassed -ne $true) {
    throw "Evidence verification failed"
}

if ($evidence.ProposedAction -cne $ProposedAction) {
    throw "Recovery action mismatch"
}

if ($evidence.TransactionId -cne $TransactionId) {
    throw "Transaction mismatch"
}

# 2. Encode input safely

$snapshotB64 = [Convert]::ToBase64String(
    [System.Text.Encoding]::UTF8.GetBytes(
        $evidence.ValidatedSnapshotJson
    )
)

# 3. Revalidate and register evidence

$sql = @'
BEGIN;

SELECT transaction_id AS locked_tx
FROM public.transactions
WHERE transaction_id = :'tx_id'
AND status = 'PROCESSING'
FOR UPDATE
\gset

WITH candidate AS MATERIALIZED (

    SELECT
        t.transaction_id,
        t.is_synthetic,

        jsonb_build_object(
            'sender_id', t.sender_id,
            'receiver_id', t.receiver_id,
            'amount', t.amount
        ) AS legacy_snapshot,

        convert_from(
            decode(:'snapshot_b64', 'base64'),
            'UTF8'
        )::JSONB AS approved_snapshot,

        CASE
            WHEN :'action' = 'RESTORE_MISSING_LEDGER'
            THEN nexus_security.validate_ledger_recovery(
                t.transaction_id
            )
            ELSE NULL::JSONB
        END AS ledger_validation

    FROM public.transactions t

    WHERE t.transaction_id = :'tx_id'
    AND t.status = 'PROCESSING'

)

INSERT INTO nexus_security.recovery_evidence (

    transaction_id,
    proposed_action,
    clone_db,
    sandbox_recovery_id,
    backup_sha256,
    validated_snapshot

)

SELECT

    transaction_id,
    :'action',
    :'clone_db',
    :'validation_id'::BIGINT,
    :'backup_hash',
    approved_snapshot

FROM candidate

WHERE CASE

    WHEN :'action' = 'MARK_COMPLETED'

    THEN legacy_snapshot = approved_snapshot

    WHEN :'action' = 'RESTORE_MISSING_LEDGER'

    THEN is_synthetic IS TRUE

    AND ledger_validation->>'valid' = 'true'

    AND ledger_validation->>'proposed_action'
        = 'RESTORE_MISSING_LEDGER'

    AND ledger_validation->'validated_snapshot'
        = approved_snapshot

    ELSE FALSE

END

RETURNING evidence_id;

COMMIT;
'@

$evidenceId = @(

    $sql | docker exec -i nexus-final-postgres psql `
        -X -qAt `
        -v ON_ERROR_STOP=1 `
        -v "tx_id=$TransactionId" `
        -v "action=$ProposedAction" `
        -v "clone_db=$($evidence.CloneDb)" `
        -v "validation_id=$ValidationId" `
        -v "backup_hash=$($evidence.BackupSha256)" `
        -v "snapshot_b64=$snapshotB64" `
        -U nexus_admin `
        -d nexus_final_live

)

if ($LASTEXITCODE -ne 0) {
    throw "Evidence registration failed"
}

if (
    $evidenceId.Count -ne 1 -or
    $evidenceId[0] -notmatch '^[1-9][0-9]*$'
) {
    throw "Evidence not registered"
}

Write-Host "TRUSTED EVIDENCE REGISTERED" `
    -ForegroundColor Green

Write-Host "Evidence ID: $($evidenceId[0])"
Write-Host "Action: $ProposedAction"

[PSCustomObject]@{
    EvidenceId         = [long]$evidenceId[0]
    TransactionId      = $TransactionId
    ProposedAction     = $ProposedAction
    RegistrationPassed = $true
}
