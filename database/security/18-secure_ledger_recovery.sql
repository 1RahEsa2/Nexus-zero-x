
BEGIN;

-- ==================================================
-- NEXUS ZERO X
-- Secure and Verified Ledger Recovery
-- ==================================================

-- 1. Restricted owner permissions

GRANT USAGE ON SCHEMA
    public,
    nexus_security,
    nexus_payment
TO nexus_recovery_owner;

GRANT SELECT ON
    public.transactions,
    public.ledger_entries,
    public.recovery_records,
    nexus_security.recovery_approvals,
    nexus_security.recovery_evidence,
    nexus_payment.payment_receipts
TO nexus_recovery_owner;

GRANT SELECT (account_id, balance)
ON public.accounts
TO nexus_recovery_owner;

GRANT UPDATE (
    status,
    ledger_service_status,
    recovery_required,
    updated_at
)
ON public.transactions
TO nexus_recovery_owner;

GRANT UPDATE (used_at)
ON nexus_security.recovery_approvals
TO nexus_recovery_owner;

GRANT INSERT (
    transaction_id,
    account_id,
    entry_type,
    amount
)
ON public.ledger_entries
TO nexus_recovery_owner;

GRANT USAGE ON SEQUENCE
    public.ledger_entries_entry_id_seq
TO nexus_recovery_owner;

GRANT INSERT ON public.recovery_records
TO nexus_recovery_owner;

GRANT USAGE ON SEQUENCE
    public.recovery_records_recovery_id_seq
TO nexus_recovery_owner;

GRANT EXECUTE ON FUNCTION
    nexus_security.ledger_recovery_snapshot(TEXT)
TO nexus_recovery_owner;

GRANT EXECUTE ON FUNCTION
    nexus_security.validate_ledger_recovery(TEXT)
TO nexus_recovery_owner;


-- 2. Secure ledger recovery function

CREATE FUNCTION
    nexus_security.execute_verified_ledger_recovery(
        p_approval_id BIGINT
    )

RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp

AS $function$

DECLARE

    v_approval
        nexus_security.recovery_approvals%ROWTYPE;

    v_tx
        public.transactions%ROWTYPE;

    v_validation JSONB;

    v_before JSONB;
    v_after JSONB;

    v_missing JSONB;
    v_expected_ledger JSONB;

    v_before_balances JSONB;
    v_after_balances JSONB;

    v_account_count INTEGER;
    v_inserted INTEGER;

    v_now TIMESTAMPTZ;

BEGIN

    -- 3. Require serializable execution

    IF current_setting('transaction_isolation')
        IS DISTINCT FROM 'serializable'
    THEN

        RAISE EXCEPTION
            'Serializable transaction required';

    END IF;


    -- 4. Verify restricted account permissions

    IF has_any_column_privilege(
        current_user,
        'public.accounts',
        'UPDATE'
    ) THEN

        RAISE EXCEPTION
            'Recovery owner must not modify balances';

    END IF;


    -- 5. Lock and validate human approval

    SELECT *
    INTO v_approval

    FROM nexus_security.recovery_approvals

    WHERE approval_id = p_approval_id

    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Approval not found';
    END IF;

    IF v_approval.approval_status
        IS DISTINCT FROM 'APPROVED'
    THEN

        RAISE EXCEPTION 'Human approval required';

    END IF;

    IF v_approval.used_at IS NOT NULL THEN

        RAISE EXCEPTION 'Approval already used';

    END IF;

    IF v_approval.proposed_action
        IS DISTINCT FROM 'RESTORE_MISSING_LEDGER'
    THEN

        RAISE EXCEPTION 'Invalid recovery action';

    END IF;

    IF v_approval.decided_by IS NULL
    OR v_approval.decided_at IS NULL
    THEN

        RAISE EXCEPTION
            'Missing human approval identity';

    END IF;

    IF v_approval.expires_at IS NULL
    OR clock_timestamp() >= v_approval.expires_at
    THEN

        RAISE EXCEPTION 'Approval expired';

    END IF;


    -- 6. Verify trusted evidence

    IF v_approval.evidence_id IS NULL THEN

        RAISE EXCEPTION 'Recovery evidence required';

    END IF;

    IF NOT EXISTS (

        SELECT 1

        FROM nexus_security.recovery_evidence e

        WHERE e.evidence_id =
            v_approval.evidence_id

        AND e.transaction_id =
            v_approval.transaction_id

        AND e.proposed_action =
            v_approval.proposed_action

        AND e.sandbox_recovery_id =
            v_approval.sandbox_recovery_id

        AND e.validated_snapshot =
            v_approval.validated_snapshot

    ) THEN

        RAISE EXCEPTION
            'Recovery evidence mismatch';

    END IF;


    -- 7. Lock original transaction

    SELECT *
    INTO v_tx

    FROM public.transactions

    WHERE transaction_id =
        v_approval.transaction_id

    FOR UPDATE;

    IF NOT FOUND THEN

        RAISE EXCEPTION 'Transaction not found';

    END IF;

    IF v_tx.is_synthetic
        IS DISTINCT FROM true
    THEN

        RAISE EXCEPTION
            'Synthetic transactions only';

    END IF;


    -- 8. Prevent duplicate recovery

    IF EXISTS (

        SELECT 1

        FROM public.recovery_records

        WHERE transaction_id =
            v_tx.transaction_id

        AND status = 'APPLIED'

    ) THEN

        RAISE EXCEPTION
            'Recovery already applied';

    END IF;


    -- 9. Independently validate financial evidence

    v_validation :=
        nexus_security.validate_ledger_recovery(
            v_tx.transaction_id
        );

    IF v_validation->>'valid'
        IS DISTINCT FROM 'true'
    THEN

        RAISE EXCEPTION
            'Financial validation failed: %',
            v_validation->>'reason';

    END IF;

    IF v_validation->>'proposed_action'
        IS DISTINCT FROM 'RESTORE_MISSING_LEDGER'
    THEN

        RAISE EXCEPTION
            'Unexpected recovery action';

    END IF;

    v_before :=
        v_validation->'validated_snapshot';

    v_missing :=
        v_validation->'missing_entries';

    IF jsonb_typeof(v_before)
        IS DISTINCT FROM 'object'

    OR v_before IS DISTINCT FROM
        v_approval.validated_snapshot

    THEN

        RAISE EXCEPTION
            'Financial evidence changed';

    END IF;

    IF jsonb_typeof(v_missing)
        IS DISTINCT FROM 'array'
    THEN

        RAISE EXCEPTION
            'Invalid missing ledger evidence';

    END IF;

    IF jsonb_array_length(v_missing)
        NOT BETWEEN 1 AND 2
    THEN

        RAISE EXCEPTION
            'Invalid missing entries count';

    END IF;


    -- 10. Capture account balances before recovery

    SELECT
        COUNT(*),
        jsonb_object_agg(account_id, balance)

    INTO
        v_account_count,
        v_before_balances

    FROM public.accounts

    WHERE account_id IN (
        v_tx.sender_id,
        v_tx.receiver_id
    );

    IF v_account_count <> 2 THEN

        RAISE EXCEPTION
            'Required accounts not found';

    END IF;


    -- 11. Recheck approval expiration

    IF clock_timestamp() >=
        v_approval.expires_at
    THEN

        RAISE EXCEPTION 'Approval expired';

    END IF;


    -- 12. Restore only validated missing entries
    -- Account balances must never be updated

    INSERT INTO public.ledger_entries (

        transaction_id,
        account_id,
        entry_type,
        amount

    )

    SELECT

        v_tx.transaction_id,

        entry->>'account_id',

        entry->>'entry_type',

        (entry->>'amount')::NUMERIC

    FROM jsonb_array_elements(
        v_missing
    ) AS e(entry);

    GET DIAGNOSTICS
        v_inserted = ROW_COUNT;

    IF v_inserted <>
        jsonb_array_length(v_missing)
    THEN

        RAISE EXCEPTION
            'Unexpected restored entries count';

    END IF;


    -- 13. Complete transaction state

    UPDATE public.transactions

    SET

        status = 'COMPLETED',

        ledger_service_status = 'POSTED',

        recovery_required = false,

        updated_at = clock_timestamp()

    WHERE transaction_id =
        v_tx.transaction_id;

    IF NOT FOUND THEN

        RAISE EXCEPTION
            'Transaction update failed';

    END IF;


    -- 14. Build expected final ledger

    v_expected_ledger := jsonb_build_array(

        jsonb_build_object(

            'account_id', v_tx.receiver_id,

            'entry_type', 'CREDIT',

            'amount', v_tx.amount

        ),

        jsonb_build_object(

            'account_id', v_tx.sender_id,

            'entry_type', 'DEBIT',

            'amount', v_tx.amount

        )

    );


    -- 15. Post-recovery financial verification

    v_after :=
        nexus_security.ledger_recovery_snapshot(
            v_tx.transaction_id
        );

    IF v_after IS DISTINCT FROM (

        v_before || jsonb_build_object(

            'status', 'COMPLETED',

            'ledger_service_status', 'POSTED',

            'ledger_entries', v_expected_ledger

        )

    ) THEN

        RAISE EXCEPTION
            'POST-RECOVERY: Financial snapshot mismatch';

    END IF;

    IF NOT EXISTS (

        SELECT 1

        FROM public.transactions

        WHERE transaction_id =
            v_tx.transaction_id

        AND recovery_required IS FALSE

    ) THEN

        RAISE EXCEPTION
            'POST-RECOVERY: Recovery flag mismatch';

    END IF;


    -- 16. Verify account balances remain unchanged

    SELECT

        COUNT(*),

        jsonb_object_agg(account_id, balance)

    INTO

        v_account_count,

        v_after_balances

    FROM public.accounts

    WHERE account_id IN (
        v_tx.sender_id,
        v_tx.receiver_id
    );

    IF v_account_count <> 2

    OR v_after_balances
        IS DISTINCT FROM v_before_balances

    THEN

        RAISE EXCEPTION
            'POST-RECOVERY: Account balances changed';

    END IF;


    -- 17. Consume approval exactly once

    v_now := clock_timestamp();

    IF v_now >= v_approval.expires_at THEN

        RAISE EXCEPTION 'Approval expired';

    END IF;

    UPDATE nexus_security.recovery_approvals

    SET used_at = v_now

    WHERE approval_id = p_approval_id

    AND approval_status = 'APPROVED'

    AND used_at IS NULL;

    IF NOT FOUND THEN

        RAISE EXCEPTION
            'Approval consumption failed';

    END IF;


    -- 18. Record verified recovery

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

        'RESTORE_MISSING_LEDGER',

        'Human approval and financial evidence verified',

        jsonb_build_object(

            'approval_id',
                p_approval_id,

            'evidence_id',
                v_approval.evidence_id,

            'sandbox_recovery_id',
                v_approval.sandbox_recovery_id,

            'approved_by',
                v_approval.decided_by,

            'restored_entries',
                v_missing,

            'balances_unchanged',
                true,

            'verification',
                'passed'

        ),

        'APPLIED',

        v_now

    );


    -- 19. Verify recovery audit record

    IF NOT EXISTS (

        SELECT 1

        FROM public.recovery_records

        WHERE transaction_id =
            v_tx.transaction_id

        AND proposed_action =
            'RESTORE_MISSING_LEDGER'

        AND status = 'APPLIED'

        HAVING COUNT(*) = 1

        AND COUNT(*) FILTER (

            WHERE sandbox_result @>
                jsonb_build_object(

                    'approval_id', p_approval_id,

                    'evidence_id',
                        v_approval.evidence_id

                )

            AND applied_at = v_now

        ) = 1

    ) THEN

        RAISE EXCEPTION
            'POST-RECOVERY: Audit verification failed';

    END IF;


    RETURN 'LEDGER RECOVERY VERIFIED SUCCESSFULLY';

END;

$function$;


-- 20. Assign restricted ownership

ALTER FUNCTION
    nexus_security.execute_verified_ledger_recovery(BIGINT)
OWNER TO nexus_recovery_owner;


-- 21. Prevent public execution

REVOKE ALL ON FUNCTION
    nexus_security.execute_verified_ledger_recovery(BIGINT)
FROM PUBLIC;


-- No execution grants to the AI Agent.
-- No execution grants to the recovery worker yet.
-- No account balance modification permissions.

COMMIT;
