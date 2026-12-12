
\set ON_ERROR_STOP on

BEGIN ISOLATION LEVEL SERIALIZABLE;

SELECT
    set_config('nexus.sim_tx_id', :'tx_id', true) AS cfg_tx,
    set_config('nexus.sim_clone', :'clone_db', true) AS cfg_clone
\gset

DO $simulation$

DECLARE

    v_tx_id TEXT :=
        current_setting('nexus.sim_tx_id');

    v_tx public.transactions%ROWTYPE;

    v_validation JSONB;
    v_before JSONB;
    v_after JSONB;
    v_missing JSONB;

    v_expected_ledger JSONB;

    v_balances_before JSONB;
    v_balances_after JSONB;

    v_account_count INTEGER;
    v_inserted INTEGER;
    v_validation_id BIGINT;

BEGIN

    -- 1. Sandbox environment protection

    IF session_user <> 'sandbox_admin'

    OR current_database() <>
        current_setting('nexus.sim_clone')

    OR current_database() !~
        '^sandbox_clone_[0-9]{8}_[0-9]{6}_[0-9]{3}$'

    THEN

        RAISE EXCEPTION
            'Simulation allowed only in sandbox clone';

    END IF;

    -- 2. Lock and verify synthetic transaction

    SELECT *
    INTO v_tx
    FROM public.transactions
    WHERE transaction_id = v_tx_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Transaction not found';
    END IF;

    IF v_tx.is_synthetic IS DISTINCT FROM true THEN

        RAISE EXCEPTION
            'Synthetic transactions only';

    END IF;

    -- 3. Validate financial evidence

    v_validation :=
        nexus_security.validate_ledger_recovery(v_tx_id);

    IF v_validation->>'valid'
        IS DISTINCT FROM 'true'

    OR v_validation->>'proposed_action'
        IS DISTINCT FROM 'RESTORE_MISSING_LEDGER'

    THEN

        RAISE EXCEPTION
            'Ledger validation failed: %',
            v_validation->>'reason';

    END IF;

    v_before :=
        v_validation->'validated_snapshot';

    v_missing :=
        v_validation->'missing_entries';

    IF jsonb_typeof(v_before)
        IS DISTINCT FROM 'object'

    OR jsonb_typeof(v_missing)
        IS DISTINCT FROM 'array'

    THEN

        RAISE EXCEPTION
            'Invalid financial evidence';

    END IF;

    IF jsonb_array_length(v_missing)
        NOT BETWEEN 1 AND 2
    THEN

        RAISE EXCEPTION
            'Invalid missing entries count';

    END IF;

    RAISE NOTICE 'Financial validation: PASSED';

    -- 4. Capture original balances

    SELECT
        COUNT(*),
        jsonb_object_agg(account_id, balance)

    INTO
        v_account_count,
        v_balances_before

    FROM public.accounts

    WHERE account_id IN (
        v_tx.sender_id,
        v_tx.receiver_id
    );

    IF v_account_count <> 2 THEN

        RAISE EXCEPTION
            'Required accounts not found';

    END IF;

    -- 5. Simulate missing ledger restoration

    INSERT INTO public.ledger_entries (
        transaction_id,
        account_id,
        entry_type,
        amount
    )

    SELECT
        v_tx_id,
        entry->>'account_id',
        entry->>'entry_type',
        (entry->>'amount')::NUMERIC

    FROM jsonb_array_elements(v_missing) AS e(entry);

    GET DIAGNOSTICS v_inserted = ROW_COUNT;

    IF v_inserted <>
        jsonb_array_length(v_missing)
    THEN

        RAISE EXCEPTION
            'Unexpected restored entries count';

    END IF;

    RAISE NOTICE 'Restored ledger entries: %',
        v_inserted;

    -- 6. Simulate completed transaction

    UPDATE public.transactions

    SET
        status = 'COMPLETED',
        ledger_service_status = 'POSTED',
        recovery_required = false,
        updated_at = clock_timestamp()

    WHERE transaction_id = v_tx_id;

    -- 7. Verify expected ledger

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

    -- 8. Verify complete financial snapshot

    v_after :=
        nexus_security.ledger_recovery_snapshot(v_tx_id);

    IF v_after IS DISTINCT FROM (

        v_before || jsonb_build_object(
            'status', 'COMPLETED',
            'ledger_service_status', 'POSTED',
            'ledger_entries', v_expected_ledger
        )

    ) THEN

        RAISE EXCEPTION
            'Post-simulation financial verification failed';

    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.transactions
        WHERE transaction_id = v_tx_id
        AND recovery_required IS FALSE
    ) THEN

        RAISE EXCEPTION
            'Recovery flag verification failed';

    END IF;

    RAISE NOTICE 'Ledger integrity: PASSED';
    RAISE NOTICE 'Payment receipt integrity: PASSED';

    -- 9. Verify account balances

    SELECT
        COUNT(*),
        jsonb_object_agg(account_id, balance)

    INTO
        v_account_count,
        v_balances_after

    FROM public.accounts

    WHERE account_id IN (
        v_tx.sender_id,
        v_tx.receiver_id
    );

    IF v_account_count <> 2

    OR v_balances_after
        IS DISTINCT FROM v_balances_before

    THEN

        RAISE EXCEPTION
            'Account balances changed';

    END IF;

    RAISE NOTICE 'Account balances unchanged: PASSED';

    -- 10. Record sandbox validation evidence

    INSERT INTO public.recovery_records (

        transaction_id,
        proposed_action,
        reason,
        sandbox_result,
        status

    )

    VALUES (

        v_tx_id,

        'RESTORE_MISSING_LEDGER',

        'Sandbox ledger restoration validated',

        jsonb_build_object(

            'validation', 'passed',

            'clone_db', current_database(),

            'validated_snapshot', v_before,

            'post_recovery_snapshot', v_after,

            'restored_entries', v_missing,

            'balances_before', v_balances_before,

            'balances_after', v_balances_after,

            'balances_unchanged', true,

            'requires_human_approval', true

        ),

        'VALIDATED'

    )

    RETURNING recovery_id
    INTO v_validation_id;

    PERFORM set_config(
        'nexus.sim_validation_id',
        v_validation_id::TEXT,
        true
    );

END;

$simulation$;

-- 11. Save validation only when explicitly requested

SELECT current_setting(
    'nexus.sim_validation_id'
) AS validation_id
\gset

\if :persist_validation

COMMIT;

\echo VALIDATION PASSED
\echo Validation record: :validation_id

\else

ROLLBACK;

\echo SIMULATION PASSED - ROLLED BACK

\endif