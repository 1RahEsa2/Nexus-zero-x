
BEGIN;

-- Create a temporary approval request for testing
INSERT INTO nexus_security.recovery_approvals (
    transaction_id,
    proposed_action,
    sandbox_recovery_id,
    validated_snapshot
)
SELECT
    transaction_id,
    'MARK_COMPLETED',
    1,
    jsonb_build_object(
        'sender_id', sender_id,
        'receiver_id', receiver_id,
        'amount', amount
    )
FROM public.transactions
ORDER BY transaction_id
LIMIT 1
RETURNING approval_id \gset approved_

-- Create a second test request
INSERT INTO nexus_security.recovery_approvals (
    transaction_id,
    proposed_action,
    sandbox_recovery_id,
    validated_snapshot
)
SELECT
    transaction_id,
    'MARK_COMPLETED',
    1,
    jsonb_build_object(
        'sender_id', sender_id,
        'receiver_id', receiver_id,
        'amount', amount
    )
FROM public.transactions
ORDER BY transaction_id
LIMIT 1
RETURNING approval_id \gset rejected_

-- Simulate the approval service
SET ROLE nexus_approver;

SELECT nexus_security.decide_recovery_approval(
    :approved_approval_id,
    'APPROVED',
    'TEST_MANAGER'
);

SELECT nexus_security.decide_recovery_approval(
    :rejected_approval_id,
    'REJECTED',
    'TEST_MANAGER',
    'Test rejection'
);

RESET ROLE;

-- Verify the results
SELECT approval_id,
       approval_status,
       decided_by,
       decided_at,
       expires_at,
       rejection_reason
FROM nexus_security.recovery_approvals
WHERE approval_id IN (
    :approved_approval_id,
    :rejected_approval_id
);

-- Remove all test records
ROLLBACK;
