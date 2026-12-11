BEGIN;

CREATE OR REPLACE FUNCTION
    nexus_security.validate_ledger_recovery(p_tx_id TEXT)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = pg_catalog, pg_temp
AS $function$
DECLARE
    v_snapshot JSONB;
    v_receipt JSONB;
    v_entries JSONB;
    v_expected_receipt JSONB;
    v_debit JSONB;
    v_credit JSONB;
    v_missing JSONB := '[]'::JSONB;
    v_debit_count INTEGER;
    v_credit_count INTEGER;
BEGIN

    -- 1. Retrieve current financial evidence
    v_snapshot :=
        nexus_security.ledger_recovery_snapshot(p_tx_id);

    IF v_snapshot IS NULL THEN
        RETURN jsonb_build_object(
            'valid', false,
            'reason', 'TRANSACTION_NOT_FOUND'
        );
    END IF;

    -- 2. Validate transaction and service states
    IF v_snapshot->>'status'
        IS DISTINCT FROM 'PROCESSING'
    OR v_snapshot->>'payment_service_status'
        IS DISTINCT FROM 'SUCCEEDED'
    OR v_snapshot->>'ledger_service_status'
        IS DISTINCT FROM 'PENDING'
    THEN
        RETURN jsonb_build_object(
            'valid', false,
            'reason', 'INVALID_SERVICE_STATE'
        );
    END IF;

    -- 3. Verify payment receipt
    v_receipt := v_snapshot->'payment_receipt';

    v_expected_receipt := jsonb_build_object(
        'sender_id', v_snapshot->'sender_id',
        'receiver_id', v_snapshot->'receiver_id',
        'amount', v_snapshot->'amount'
    );

    IF v_receipt IS NULL
    OR v_receipt = 'null'::JSONB THEN
        RETURN jsonb_build_object(
            'valid', false,
            'reason', 'PAYMENT_RECEIPT_MISSING'
        );
    END IF;

    IF (v_receipt - 'executed_at_epoch')
        IS DISTINCT FROM v_expected_receipt
    OR v_receipt->>'executed_at_epoch' IS NULL
    THEN
        RETURN jsonb_build_object(
            'valid', false,
            'reason', 'PAYMENT_RECEIPT_MISMATCH'
        );
    END IF;

    -- 4. Define expected ledger entries
    v_debit := jsonb_build_object(
        'account_id', v_snapshot->'sender_id',
        'entry_type', 'DEBIT',
        'amount', v_snapshot->'amount'
    );

    v_credit := jsonb_build_object(
        'account_id', v_snapshot->'receiver_id',
        'entry_type', 'CREDIT',
        'amount', v_snapshot->'amount'
    );

    v_entries := v_snapshot->'ledger_entries';

    -- 5. Reject inconsistent ledger entries
    IF EXISTS (
        SELECT 1
        FROM jsonb_array_elements(v_entries) AS e(entry)
        WHERE e.entry IS DISTINCT FROM v_debit
        AND e.entry IS DISTINCT FROM v_credit
    ) THEN
        RETURN jsonb_build_object(
            'valid', false,
            'reason', 'LEDGER_ENTRY_MISMATCH'
        );
    END IF;

    SELECT
        COUNT(*) FILTER (WHERE e.entry = v_debit),
        COUNT(*) FILTER (WHERE e.entry = v_credit)
    INTO v_debit_count, v_credit_count
    FROM jsonb_array_elements(v_entries) AS e(entry);

    IF v_debit_count > 1 OR v_credit_count > 1 THEN
        RETURN jsonb_build_object(
            'valid', false,
            'reason', 'DUPLICATE_LEDGER_ENTRIES'
        );
    END IF;

    -- 6. Identify missing entries
    IF v_debit_count = 0 THEN
        v_missing := v_missing || jsonb_build_array(v_debit);
    END IF;

    IF v_credit_count = 0 THEN
        v_missing := v_missing || jsonb_build_array(v_credit);
    END IF;

    IF jsonb_array_length(v_missing) = 0 THEN
        RETURN jsonb_build_object(
            'valid', false,
            'reason', 'NO_MISSING_LEDGER_ENTRIES'
        );
    END IF;

    -- 7. Return validation result without modifying data
    RETURN jsonb_build_object(
        'valid', true,
        'proposed_action', 'RESTORE_MISSING_LEDGER',
        'transaction_id', p_tx_id,
        'missing_entries', v_missing,
        'validated_snapshot', v_snapshot,
        'requires_human_approval', true
    );

END;
$function$;

REVOKE ALL ON FUNCTION
    nexus_security.validate_ledger_recovery(TEXT)
FROM PUBLIC;

COMMIT;