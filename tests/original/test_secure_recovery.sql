
BEGIN;

-- Create temporary test accounts
INSERT INTO public.accounts (account_id, balance)
VALUES
    ('SEC-TEST-001', 900.00),
    ('SEC-TEST-002', 600.00);

-- Simulate a transaction with an incorrect status
INSERT INTO public.transactions (
    transaction_id,
    sender_id,
    receiver_id,
    amount,
    status
)
VALUES (
    'TX-SEC-TEST-001',
    'SEC-TEST-001',
    'SEC-TEST-002',
    100.00,
    'PROCESSING'
);

-- Create valid financial evidence
INSERT INTO public.ledger_entries (
    transaction_id,
    account_id,
    entry_type,
    amount
)
VALUES
    ('TX-SEC-TEST-001', 'SEC-TEST-001', 'DEBIT', 100.00),
    ('TX-SEC-TEST-001', 'SEC-TEST-002', 'CREDIT', 100.00);

-- Create a pending test approval
INSERT INTO nexus_security.recovery_approvals (
    transaction_id,
    proposed_action,
    sandbox_recovery_id,
    validated_snapshot
)
VALUES (
    'TX-SEC-TEST-001',
    'MARK_COMPLETED',
    1,
    jsonb_build_object(
        'sender_id', 'SEC-TEST-001',
        'receiver_id', 'SEC-TEST-002',
        'amount', 100.00
    )
)
RETURNING approval_id \gset

SELECT set_config(
    'nexus_test.approval_id',
    :'approval_id',
    true
);

-- TEST 01: Execute without human approval

SET ROLE nexus_recovery;

DO $$
BEGIN
    PERFORM nexus_security.execute_recovery(
        current_setting(
            'nexus_test.approval_id'
        )::BIGINT
    );

    RAISE EXCEPTION 'TEST FAILED';

EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'Human approval required' THEN
        RAISE;
    END IF;

    RAISE NOTICE 'PASS: Recovery without approval blocked';
END;
$$;

RESET ROLE;

-- Simulate human approval

SET ROLE nexus_approver;

SELECT nexus_security.decide_recovery_approval(
    :approval_id,
    'APPROVED',
    'TEST_MANAGER'
);

RESET ROLE;

-- TEST 02: Execute approved recovery

SET ROLE nexus_recovery;

SELECT nexus_security.execute_recovery(
    :approval_id
);

-- TEST 03: Replay the same approval

DO $$
BEGIN
    PERFORM nexus_security.execute_recovery(
        current_setting(
            'nexus_test.approval_id'
        )::BIGINT
    );

    RAISE EXCEPTION 'TEST FAILED';

EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'Approval already used' THEN
        RAISE;
    END IF;

    RAISE NOTICE 'PASS: Replay attempt blocked';
END;
$$;

RESET ROLE;

-- Verify final transaction status

SELECT transaction_id, status
FROM public.transactions
WHERE transaction_id = 'TX-SEC-TEST-001';

-- Verify approval consumption

SELECT approval_status, decided_by, used_at
FROM nexus_security.recovery_approvals
WHERE approval_id = :approval_id;

-- Verify account balances

SELECT account_id, balance
FROM public.accounts
WHERE account_id IN (
    'SEC-TEST-001',
    'SEC-TEST-002'
);

-- Remove temporary test data

ROLLBACK;
