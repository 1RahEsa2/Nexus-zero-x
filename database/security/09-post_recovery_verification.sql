
BEGIN;

CREATE OR REPLACE FUNCTION
nexus_security.execute_verified_recovery(
    p_approval_id BIGINT
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    v_approval nexus_security.recovery_approvals%ROWTYPE;
    v_tx public.transactions%ROWTYPE;

BEGIN

    -- 1. Execute the existing secure recovery function

    PERFORM nexus_security.execute_recovery(
        p_approval_id
    );

    -- 2. Verify approval consumption

    SELECT * INTO v_approval
    FROM nexus_security.recovery_approvals
    WHERE approval_id = p_approval_id
    AND approval_status = 'APPROVED'
    AND used_at IS NOT NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'POST-RECOVERY: Approval verification failed';
    END IF;

    -- 3. Verify final transaction state

    SELECT * INTO v_tx
    FROM public.transactions
    WHERE transaction_id = v_approval.transaction_id
    AND status = 'COMPLETED';

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'POST-RECOVERY: Transaction not completed';
    END IF;

    -- 4. Verify transaction data integrity

    IF jsonb_build_object(
        'sender_id', v_tx.sender_id,
        'receiver_id', v_tx.receiver_id,
        'amount', v_tx.amount
    ) IS DISTINCT FROM
        v_approval.validated_snapshot
    THEN
        RAISE EXCEPTION
            'POST-RECOVERY: Transaction data mismatch';
    END IF;

    -- 5. Verify financial ledger integrity

    IF NOT EXISTS (
        SELECT 1
        FROM public.ledger_entries
        WHERE transaction_id = v_tx.transaction_id

        HAVING COUNT(*) = 2

        AND COUNT(*) FILTER (
            WHERE entry_type = 'DEBIT'
            AND account_id = v_tx.sender_id
            AND amount = v_tx.amount
        ) = 1

        AND COUNT(*) FILTER (
            WHERE entry_type = 'CREDIT'
            AND account_id = v_tx.receiver_id
            AND amount = v_tx.amount
        ) = 1
    ) THEN
        RAISE EXCEPTION
            'POST-RECOVERY: Ledger verification failed';
    END IF;

    -- 6. Verify recovery audit record

    IF NOT EXISTS (
        SELECT 1
        FROM public.recovery_records
        WHERE transaction_id = v_tx.transaction_id
        AND proposed_action = 'MARK_COMPLETED'
        AND status = 'APPLIED'

        HAVING COUNT(*) = 1

        AND COUNT(*) FILTER (
            WHERE sandbox_result @> jsonb_build_object(
                'approval_id', p_approval_id,
                'evidence_id', v_approval.evidence_id
            )
            AND applied_at = v_approval.used_at
        ) = 1
    ) THEN
        RAISE EXCEPTION
            'POST-RECOVERY: Audit verification failed';
    END IF;

    RETURN 'RECOVERY VERIFIED SUCCESSFULLY';

END;
$$;

ALTER FUNCTION
nexus_security.execute_verified_recovery(BIGINT)
OWNER TO nexus_recovery_owner;

REVOKE ALL ON FUNCTION
nexus_security.execute_verified_recovery(BIGINT)
FROM PUBLIC, nexus_agent, nexus_approver;

GRANT EXECUTE ON FUNCTION
nexus_security.execute_verified_recovery(BIGINT)
TO nexus_recovery;

-- Prevent bypassing post-recovery verification

REVOKE EXECUTE ON FUNCTION
nexus_security.execute_recovery(BIGINT)
FROM PUBLIC, nexus_agent, nexus_approver,
     nexus_recovery, nexus_recovery_worker;

COMMIT;
