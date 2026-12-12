
param(
    [Parameter(Mandatory=$true)]
    [PSObject]$CloneResult,

    [Parameter(Mandatory=$true)]
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_.:-]{0,99}$')]
    [string]$TransactionId,

    [Parameter(Mandatory=$true)]
    [long]$ValidationId
)

$ErrorActionPreference = "Stop"

# 1. Validate clone information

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
    throw "Invalid validation ID"
}

# 2. Verify local backup

$currentHash = (
    Get-FileHash `
        -LiteralPath $CloneResult.BackupFile `
        -Algorithm SHA256
).Hash.ToLowerInvariant()

if ($currentHash -cne $backupHash) {
    throw "Backup integrity mismatch"
}

# 3. Verify sandbox backup

$timestamp = $cloneDb -replace '^sandbox_clone_', ''
$containerFile = "/tmp/nexus_$timestamp.dump"

$hashOutput = docker exec nexus-final-sandbox `
    sha256sum $containerFile

if ($LASTEXITCODE -ne 0) {
    throw "Sandbox backup verification failed"
}

$sandboxHash = ($hashOutput -split '\s+')[0]

if ($sandboxHash -cne $backupHash) {
    throw "Sandbox backup hash mismatch"
}

# 4. Verify financial recovery evidence

$sql = @'
BEGIN READ ONLY;

WITH evidence AS (

    SELECT
        r.sandbox_result,

        r.sandbox_result->'validated_snapshot'
            AS before_state,

        r.sandbox_result->'post_recovery_snapshot'
            AS after_state,

        r.sandbox_result->'restored_entries'
            AS restored_entries,

        nexus_security.ledger_recovery_snapshot(
            t.transaction_id
        ) AS actual_state,

        (
            SELECT jsonb_object_agg(
                a.account_id,
                a.balance
            )
            FROM public.accounts a
            WHERE a.account_id IN (
                t.sender_id,
                t.receiver_id
            )
        ) AS actual_balances,

        jsonb_build_array(

            jsonb_build_object(
                'account_id', t.receiver_id,
                'entry_type', 'CREDIT',
                'amount', t.amount
            ),

            jsonb_build_object(
                'account_id', t.sender_id,
                'entry_type', 'DEBIT',
                'amount', t.amount
            )

        ) AS expected_ledger

    FROM public.recovery_records r

    JOIN public.transactions t
        ON t.transaction_id = r.transaction_id

    WHERE r.recovery_id = :'record_id'::BIGINT

    AND r.transaction_id = :'tx_id'

    AND r.proposed_action = 'RESTORE_MISSING_LEDGER'

    AND r.status = 'VALIDATED'

    AND t.is_synthetic IS TRUE

    AND t.status = 'COMPLETED'

    AND t.payment_service_status = 'SUCCEEDED'

    AND t.ledger_service_status = 'POSTED'

    AND t.recovery_required IS FALSE

    AND r.sandbox_result @> jsonb_build_object(
        'validation', 'passed',
        'clone_db', current_database(),
        'balances_unchanged', true,
        'requires_human_approval', true
    )

),

checked AS (

    SELECT *,

        (
            SELECT jsonb_agg(
                entry ORDER BY entry->>'entry_type'
            )

            FROM jsonb_array_elements(
                expected_ledger
            ) AS e(entry)

            WHERE NOT (
                before_state->'ledger_entries'
                @> jsonb_build_array(entry)
            )

        ) AS expected_missing

    FROM evidence

)

SELECT before_state::TEXT

FROM checked

WHERE jsonb_typeof(before_state) = 'object'

AND jsonb_typeof(after_state) = 'object'

AND before_state->>'status' = 'PROCESSING'

AND before_state->>'payment_service_status' = 'SUCCEEDED'

AND before_state->>'ledger_service_status' = 'PENDING'

AND jsonb_typeof(
    before_state->'payment_receipt'
) = 'object'

AND before_state->'payment_receipt' @>
    jsonb_build_object(
        'sender_id', before_state->'sender_id',
        'receiver_id', before_state->'receiver_id',
        'amount', before_state->'amount'
    )

AND before_state->'payment_receipt'
    ->>'executed_at_epoch' IS NOT NULL

AND before_state->'ledger_entries' <@ expected_ledger

AND jsonb_array_length(
    before_state->'ledger_entries'
) BETWEEN 0 AND 1

AND jsonb_array_length(
    restored_entries
) BETWEEN 1 AND 2

AND jsonb_array_length(restored_entries)
    = jsonb_array_length(expected_missing)

AND restored_entries @> expected_missing

AND restored_entries <@ expected_missing

AND after_state = (
    before_state || jsonb_build_object(
        'status', 'COMPLETED',
        'ledger_service_status', 'POSTED',
        'ledger_entries', expected_ledger
    )
)

AND actual_state = after_state

AND jsonb_typeof(actual_balances) = 'object'

AND actual_balances ? (before_state->>'sender_id')

AND actual_balances ? (before_state->>'receiver_id')

AND sandbox_result->'balances_before'
    = sandbox_result->'balances_after'

AND actual_balances
    = sandbox_result->'balances_after';

ROLLBACK;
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
    throw "Ledger evidence verification failed"
}

if (
    $snapshot.Count -ne 1 -or
    [string]::IsNullOrWhiteSpace($snapshot[0])
) {
    throw "Trusted ledger validation evidence not found"
}

# 5. Return verified evidence

Write-Host "LEDGER SIMULATION VERIFIED" `
    -ForegroundColor Green

[PSCustomObject]@{
    TransactionId         = $TransactionId
    ProposedAction        = "RESTORE_MISSING_LEDGER"
    CloneDb               = $cloneDb
    SandboxRecoveryId     = $ValidationId
    BackupSha256          = $backupHash
    ValidatedSnapshotJson = $snapshot[0]
    VerificationPassed    = $true
}