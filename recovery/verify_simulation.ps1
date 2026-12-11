
param(
    [Parameter(Mandatory=$true)]
    [PSObject]$CloneResult,

    [Parameter(Mandatory=$true)]
    [string]$TransactionId,

    [Parameter(Mandatory=$true)]
    [long]$ValidationId
)

$ErrorActionPreference = "Stop"

# 1. Verify clone information

if ($CloneResult.IntegrityPassed -ne $true) {
    throw "Clone integrity not verified"
}

$cloneDb = $CloneResult.CloneDb
$backupHash = $CloneResult.BackupSha256

if ($cloneDb -cnotmatch '^sandbox_clone_[0-9]{8}_[0-9]{6}_[0-9]{3}$') {
    throw "Invalid clone database"
}

if ($backupHash -cnotmatch '^[a-f0-9]{64}$') {
    throw "Invalid backup hash"
}

if ($ValidationId -le 0) {
    throw "Invalid validation record"
}

# 2. Recheck backup integrity

$currentHash = (
    Get-FileHash -LiteralPath $CloneResult.BackupFile `
        -Algorithm SHA256
).Hash.ToLowerInvariant()

if ($currentHash -cne $backupHash) {
    throw "Backup integrity mismatch"
}

$timestamp = $cloneDb -replace '^sandbox_clone_', ''
$containerFile = "/tmp/nexus_$timestamp.dump"

$sandboxHashOutput = docker exec nexus-final-sandbox sha256sum $containerFile

if ($LASTEXITCODE -ne 0) {
    throw "Sandbox backup verification failed"
}

$sandboxHash = ($sandboxHashOutput -split '\s+')[0]

if ($sandboxHash -cne $backupHash) {
    throw "Sandbox backup hash mismatch"
}

# 3. Read actual validation evidence

$sql = @'
SELECT jsonb_build_object(
    'sender_id', t.sender_id,
    'receiver_id', t.receiver_id,
    'amount', t.amount
)::text

FROM public.recovery_records AS r

JOIN public.transactions AS t
ON t.transaction_id = r.transaction_id

WHERE r.recovery_id = :'record_id'::BIGINT
AND r.transaction_id = :'tx_id'
AND r.proposed_action = 'MARK_COMPLETED'
AND r.status = 'VALIDATED'
AND t.status = 'COMPLETED'

AND r.sandbox_result @> jsonb_build_object(
    'validation', 'passed',
    'clone_db', current_database(),
    'sender_id', t.sender_id,
    'receiver_id', t.receiver_id,
    'amount', t.amount
);
'@

$snapshot = @(
    $sql | docker exec -i nexus-final-sandbox psql `
        -X -qAt `
        -v ON_ERROR_STOP=1 `
        -v "record_id=$ValidationId" `
        -v "tx_id=$TransactionId" `
        -U sandbox_admin `
        -d $cloneDb
)

if ($LASTEXITCODE -ne 0) {
    throw "Evidence query failed"
}

if ($snapshot.Count -ne 1 -or
    [string]::IsNullOrWhiteSpace($snapshot[0])) {
    throw "Trusted validation evidence not found"
}

# 4. Return verified evidence

Write-Host "SIMULATION VERIFIED" -ForegroundColor Green

[PSCustomObject]@{
    TransactionId     = $TransactionId
    ProposedAction    = "MARK_COMPLETED"
    CloneDb           = $cloneDb
    SandboxRecoveryId = $ValidationId
    BackupSha256      = $backupHash
    ValidatedSnapshotJson = $snapshot[0]
    VerificationPassed = $true
}
