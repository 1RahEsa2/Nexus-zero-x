
BEGIN;

INSERT INTO public.accounts (account_id, balance)
VALUES
    ('EVID-001', 900.00),
    ('EVID-002', 600.00);

INSERT INTO public.transactions (
    transaction_id, sender_id,
    receiver_id, amount, status
)
VALUES (
    'TX-EVID-001', 'EVID-001',
    'EVID-002', 100.00, 'PROCESSING'
);

INSERT INTO public.ledger_entries (
    transaction_id, account_id,
    entry_type, amount
)
VALUES
    ('TX-EVID-001', 'EVID-001', 'DEBIT', 100.00),
    ('TX-EVID-001', 'EVID-002', 'CREDIT', 100.00);

-- Synthetic evidence for testing only
INSERT INTO nexus_security.recovery_evidence (
    transaction_id,
    proposed_action,
    clone_db,
    sandbox_recovery_id,
    backup_sha256,
    validated_snapshot
)
VALUES (
    'TX-EVID-001',
    'MARK_COMPLETED',
    'sandbox_clone_20000101_000000_000',
    1,
    repeat('a', 64),
    jsonb_build_object(
        'sender_id', 'EVID-001',
        'receiver_id', 'EVID-002',
        'amount', 100.00
    )
)
RETURNING evidence_id \gset

-- TEST 01: Approval without evidence
INSERT INTO nexus_security.recovery_approvals (
    transaction_id,
    proposed_action,
    sandbox_recovery_id,
    validated_snapshot
)
VALUES (
    'TX-EVID-001',
    'MARK_COMPLETED',
    1,
    jsonb_build_object(
        'sender_id', 'EVID-001',
        'receiver_id', 'EVID-002',
        'amount', 100.00
    )
)
RETURNING approval_id \gset missing_

-- TEST 02: Mismatched evidence
INSERT INTO nexus_security.recovery_approvals (
    transaction_id,
    proposed_action,
    sandbox_recovery_id,
    validated_snapshot,
    evidence_id
)
VALUES (
    'TX-EVID-001',
    'MARK_COMPLETED',
    1,
    jsonb_build_object(
        'sender_id', 'EVID-001',
        'receiver_id', 'EVID-002',
        'amount', 200.00
    ),
    :evidence_id
)
RETURNING approval_id \gset mismatch_

-- TEST 03: Matching evidence
INSERT INTO nexus_security.recovery_approvals (
    transaction_id,
    proposed_action,
    sandbox_recovery_id,
    validated_snapshot,
    evidence_id
)
VALUES (
    'TX-EVID-001',
    'MARK_COMPLETED',
    1,
    jsonb_build_object(
        'sender_id', 'EVID-001',
        'receiver_id', 'EVID-002',
        'amount', 100.00
    ),
    :evidence_id
)
RETURNING approval_id \gset valid_

SELECT set_config(
    'nexus_test.missing_id',
    :'missing_approval_id',
    true
);

SELECT set_config(
    'nexus_test.mismatch_id',
    :'mismatch_approval_id',
    true
);

SET ROLE nexus_approver;

SELECT nexus_security.decide_recovery_approval(
    :missing_approval_id,
    'APPROVED',
    'TEST_MANAGER'
);

SELECT nexus_security.decide_recovery_approval(
    :mismatch_approval_id,
    'APPROVED',
    'TEST_MANAGER'
);

SELECT nexus_security.decide_recovery_approval(
    :valid_approval_id,
    'APPROVED',
    'TEST_MANAGER'
);

RESET ROLE;

SET ROLE nexus_recovery;

-- Test missing evidence
DO $$
BEGIN
    PERFORM nexus_security.execute_recovery(
        current_setting('nexus_test.missing_id')::BIGINT
    );

    RAISE EXCEPTION 'TEST FAILED';

EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'Recovery evidence required' THEN
        RAISE;
    END IF;

    RAISE NOTICE 'PASS: Missing evidence blocked';
END;
$$;

-- Test mismatched evidence
DO $$
BEGIN
    PERFORM nexus_security.execute_recovery(
        current_setting('nexus_test.mismatch_id')::BIGINT
    );

    RAISE EXCEPTION 'TEST FAILED';

EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'Recovery evidence mismatch' THEN
        RAISE;
    END IF;

    RAISE NOTICE 'PASS: Mismatched evidence blocked';
END;
$$;

-- Test matching evidence
SELECT nexus_security.execute_recovery(
    :valid_approval_id
);

RESET ROLE;

SELECT transaction_id, status
FROM public.transactions
WHERE transaction_id = 'TX-EVID-001';

SELECT account_id, balance
FROM public.accounts
WHERE account_id IN ('EVID-001', 'EVID-002');

ROLLBACK;
