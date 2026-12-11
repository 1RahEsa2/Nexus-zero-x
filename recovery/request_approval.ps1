
param(
    [Parameter(Mandatory=$true)]
    [long]$EvidenceId
)

$ErrorActionPreference = "Stop"

# 1. Validate evidence ID

if ($EvidenceId -le 0) {
    throw "Invalid evidence ID"
}

# 2. Create approval request

$sql = @'
BEGIN;

SELECT t.transaction_id AS locked_tx
FROM public.transactions AS t
JOIN nexus_security.recovery_evidence AS e
ON e.transaction_id = t.transaction_id
WHERE e.evidence_id = :'evidence_id'::BIGINT
AND t.status = 'PROCESSING'
FOR UPDATE OF t
\gset

INSERT INTO nexus_security.recovery_approvals (
    transaction_id,
    proposed_action,
    sandbox_recovery_id,
    validated_snapshot,
    evidence_id,
    approval_status
)

SELECT
    e.transaction_id,
    e.proposed_action,
    e.sandbox_recovery_id,
    e.validated_snapshot,
    e.evidence_id,
    'PENDING'

FROM nexus_security.recovery_evidence AS e

JOIN public.transactions AS t
ON t.transaction_id = e.transaction_id

WHERE e.evidence_id = :'evidence_id'::BIGINT

AND t.status = 'PROCESSING'

AND jsonb_build_object(
    'sender_id', t.sender_id,
    'receiver_id', t.receiver_id,
    'amount', t.amount
) = e.validated_snapshot

AND NOT EXISTS (
    SELECT 1
    FROM nexus_security.recovery_approvals AS a
    WHERE a.transaction_id = e.transaction_id
    AND a.used_at IS NULL
    AND (
        a.approval_status = 'PENDING'
        OR (
            a.approval_status = 'APPROVED'
            AND a.expires_at > clock_timestamp()
        )
    )
)

RETURNING approval_id;

COMMIT;
'@

$approvalId = @(
    $sql | docker exec -i nexus-final-postgres psql `
        -X -qAt `
        -v ON_ERROR_STOP=1 `
        -v "evidence_id=$EvidenceId" `
        -U nexus_admin `
        -d nexus_final_live
)

if ($LASTEXITCODE -ne 0) {
    throw "Approval request failed"
}

if ($approvalId.Count -ne 1 -or
    $approvalId[0] -notmatch '^[1-9][0-9]*$') {
    throw "Approval request not created"
}

Write-Host "APPROVAL REQUEST CREATED" `
    -ForegroundColor Green

Write-Host "Approval ID: $($approvalId[0])"
Write-Host "Status: PENDING"

[PSCustomObject]@{
    ApprovalId = [long]$approvalId[0]
    EvidenceId = $EvidenceId
    ApprovalStatus = "PENDING"
    RequestCreated = $true
}
