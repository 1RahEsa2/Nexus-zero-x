
BEGIN;

-- Create a restricted function owner
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_roles
        WHERE rolname = 'nexus_recovery_owner'
    ) THEN
        CREATE ROLE nexus_recovery_owner
            NOLOGIN NOSUPERUSER
            NOCREATEDB NOCREATEROLE
            NOREPLICATION NOBYPASSRLS;
    END IF;
END
$$;

GRANT USAGE ON SCHEMA public, nexus_security
TO nexus_recovery_owner;

GRANT SELECT ON
    public.transactions,
    public.ledger_entries,
    public.recovery_records,
    nexus_security.recovery_approvals,
    nexus_security.recovery_evidence
TO nexus_recovery_owner;

GRANT UPDATE (status, updated_at)
ON public.transactions
TO nexus_recovery_owner;

GRANT UPDATE (used_at)
ON nexus_security.recovery_approvals
TO nexus_recovery_owner;

GRANT INSERT ON public.recovery_records
TO nexus_recovery_owner;

GRANT USAGE ON SEQUENCE
public.recovery_records_recovery_id_seq
TO nexus_recovery_owner;


-- Secure recovery function
CREATE OR REPLACE FUNCTION
nexus_security.execute_recovery(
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
    v_snapshot JSONB;
    v_now TIMESTAMPTZ;

BEGIN

    -- 1. Lock and verify approval
    SELECT * INTO v_approval
    FROM nexus_security.recovery_approvals
    WHERE approval_id = p_approval_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Approval not found';
    END IF;

    IF v_approval.approval_status <> 'APPROVED' THEN
        RAISE EXCEPTION 'Human approval required';
    END IF;

    IF v_approval.used_at IS NOT NULL THEN
        RAISE EXCEPTION 'Approval already used';
    END IF;

    IF v_approval.proposed_action IS DISTINCT FROM 'MARK_COMPLETED' THEN
        RAISE EXCEPTION 'Invalid recovery action';
    END IF;

    -- 2. Verify trusted recovery evidence
    IF v_approval.evidence_id IS NULL THEN
        RAISE EXCEPTION 'Recovery evidence required';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM nexus_security.recovery_evidence AS e
        WHERE e.evidence_id = v_approval.evidence_id
        AND e.transaction_id = v_approval.transaction_id
        AND e.proposed_action = v_approval.proposed_action
        AND e.sandbox_recovery_id =
            v_approval.sandbox_recovery_id
        AND e.validated_snapshot =
            v_approval.validated_snapshot
    ) THEN
        RAISE EXCEPTION 'Recovery evidence mismatch';
    END IF;

    -- 3. Lock the original transaction
    SELECT * INTO v_tx
    FROM public.transactions
    WHERE transaction_id = v_approval.transaction_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Transaction not found';
    END IF;

    IF v_tx.status <> 'PROCESSING' THEN
        RAISE EXCEPTION 'Invalid transaction state';
    END IF;

    IF v_tx.payment_service_status IS DISTINCT FROM 'SUCCEEDED'
       OR v_tx.ledger_service_status IS DISTINCT FROM 'POSTED'
    THEN
        RAISE EXCEPTION 'Service status validation failed';
    END IF;

    -- 4. Verify transaction integrity
    v_snapshot := jsonb_build_object(
        'sender_id', v_tx.sender_id,
        'receiver_id', v_tx.receiver_id,
        'amount', v_tx.amount
    );

    IF v_snapshot IS DISTINCT FROM
       v_approval.validated_snapshot THEN
        RAISE EXCEPTION 'Transaction data mismatch';
    END IF;

    -- 5. Verify financial evidence
    IF NOT EXISTS (
        SELECT 1
        FROM public.ledger_entries
        WHERE transaction_id = v_tx.transaction_id
        GROUP BY transaction_id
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
        RAISE EXCEPTION 'Financial validation failed';
    END IF;

    -- 6. Prevent duplicate recovery
    IF EXISTS (
        SELECT 1
        FROM public.recovery_records
        WHERE transaction_id = v_tx.transaction_id
        AND proposed_action = 'MARK_COMPLETED'
        AND status = 'APPLIED'
    ) THEN
        RAISE EXCEPTION 'Recovery already applied';
    END IF;

    -- 7. Verify approval expiration
    v_now := clock_timestamp();

    IF v_approval.expires_at IS NULL
       OR v_now >= v_approval.expires_at THEN
        RAISE EXCEPTION 'Approval expired';
    END IF;

    -- 8. Apply the approved recovery
    UPDATE public.transactions
    SET status = 'COMPLETED',
        updated_at = v_now
    WHERE transaction_id = v_tx.transaction_id;

    -- 9. Consume the approval
    UPDATE nexus_security.recovery_approvals
    SET used_at = v_now
    WHERE approval_id = p_approval_id;

    -- 10. Record successful recovery
    INSERT INTO public.recovery_records (
        transaction_id,
        proposed_action,
        reason,
        sandbox_result,
        status,
        applied_at
    )
    VALUES (
        v_tx.transaction_id,
        'MARK_COMPLETED',
        'Human approval and financial evidence verified',
        jsonb_build_object(
            'approval_id', p_approval_id,
            'evidence_id', v_approval.evidence_id,
            'sandbox_recovery_id',
                v_approval.sandbox_recovery_id,
            'approved_by', v_approval.decided_by
        ),
        'APPLIED',
        v_now
    );

    RETURN 'RECOVERY APPLIED SUCCESSFULLY';

END;
$$;

ALTER FUNCTION
nexus_security.execute_recovery(BIGINT)
OWNER TO nexus_recovery_owner;

REVOKE ALL ON FUNCTION
nexus_security.execute_recovery(BIGINT)
FROM PUBLIC, nexus_agent, nexus_approver;

GRANT USAGE ON SCHEMA nexus_security
TO nexus_recovery;

GRANT EXECUTE ON FUNCTION
nexus_security.execute_recovery(BIGINT)
TO nexus_recovery;

COMMIT;
