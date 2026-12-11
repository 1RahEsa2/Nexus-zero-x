
param(
    [Parameter(Mandatory=$true)]
    [PSObject]$CloneResult,

    [Parameter(Mandatory=$true)]
    [string]$TransactionId,

    [Parameter(Mandatory=$true)]
    [long]$ValidationId
)

$ErrorActionPreference = "Stop"

# 1. Obtain verified evidence

$evidence = & "$PSScriptRoot\verify_simulation.ps1" `
    -CloneResult $CloneResult `
    -TransactionId $TransactionId `
    -ValidationId $ValidationId

if ($evidence.VerificationPassed -ne $true) {
    throw "Evidence verification failed"
}

# 2. Encode input values safely

$snapshotB64 = [Convert]::ToBase64String(
    [System.Text.Encoding]::UTF8.GetBytes(
        $evidence.ValidatedSnapshotJson
    )
)

$txB64 = [Convert]::ToBase64String(
    [System.Text.Encoding]::UTF8.GetBytes(
        $evidence.TransactionId
    )
)

# 3. Register trusted evidence

$sql = @'
INSERT INTO nexus_security.recovery_evidence (
    transaction_id,
    proposed_action,
    clone_db,
    sandbox_recovery_id,
    backup_sha256,
    validated_snapshot
)
SELECT
    t.transaction_id,
    'MARK_COMPLETED',
    :'clone_db',
    :'validation_id'::BIGINT,
    :'backup_hash',
    convert_from(
        decode(:'snapshot_b64', 'base64'),
        'UTF8'
    )::JSONB

FROM public.transactions AS t

WHERE t.transaction_id = convert_from(
    decode(:'tx_b64', 'base64'),
    'UTF8'
)

AND t.status = 'PROCESSING'

AND jsonb_build_object(
    'sender_id', t.sender_id,
    'receiver_id', t.receiver_id,
    'amount', t.amount
) = convert_from(
    decode(:'snapshot_b64', 'base64'),
    'UTF8'
)::JSONB

RETURNING evidence_id;
'@

$evidenceId = @(
    $sql | docker exec -i nexus-final-postgres psql `
        -X -qAt `
        -v ON_ERROR_STOP=1 `
        -v "clone_db=$($evidence.CloneDb)" `
        -v "validation_id=$ValidationId" `
        -v "backup_hash=$($evidence.BackupSha256)" `
        -v "snapshot_b64=$snapshotB64" `
        -v "tx_b64=$txB64" `
        -U nexus_admin `
        -d nexus_final_live
)

if ($LASTEXITCODE -ne 0) {
    throw "Evidence registration failed"
}

if ($evidenceId.Count -ne 1 -or
    $evidenceId[0] -notmatch '^[1-9][0-9]*$') {
    throw "Evidence not registered"
}

Write-Host "TRUSTED EVIDENCE REGISTERED" `
    -ForegroundColor Green

Write-Host "Evidence ID: $($evidenceId[0])"

[PSCustomObject]@{
    EvidenceId = [long]$evidenceId[0]
    TransactionId = $TransactionId
    ProposedAction = "MARK_COMPLETED"
    RegistrationPassed = $true
}
