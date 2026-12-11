BEGIN;

CREATE TABLE nexus_security.recovery_requests (
    request_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    transaction_id VARCHAR(100) NOT NULL UNIQUE
        REFERENCES public.transactions(transaction_id),

    proposed_action VARCHAR(50) NOT NULL
        CHECK (proposed_action = 'MARK_COMPLETED'),

    status VARCHAR(30) NOT NULL DEFAULT 'REQUESTED'
        CHECK (status IN (
            'REQUESTED',
            'PROCESSING',
            'WAITING_FOR_APPROVAL',
            'COMPLETED',
            'REJECTED',
            'FAILED'
        )),

    created_at TIMESTAMPTZ NOT NULL
        DEFAULT CURRENT_TIMESTAMP
);

REVOKE ALL ON nexus_security.recovery_requests
FROM PUBLIC, nexus_agent, nexus_recovery,
     nexus_recovery_worker;

GRANT SELECT, INSERT
ON nexus_security.recovery_requests
TO nexus_recovery_owner;

GRANT USAGE
ON SEQUENCE nexus_security.recovery_requests_request_id_seq
TO nexus_recovery_owner;


CREATE OR REPLACE FUNCTION
    nexus_security.request_mark_completed(p_tx_id TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $function$

DECLARE
    v_tx public.transactions%ROWTYPE;
    v_request nexus_security.recovery_requests%ROWTYPE;

BEGIN

    -- Verify transaction existence and lock its state.
    SELECT * INTO v_tx
    FROM public.transactions
    WHERE transaction_id = p_tx_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Transaction not found';
    END IF;

    -- Return existing request without creating duplicates.
    SELECT * INTO v_request
    FROM nexus_security.recovery_requests
    WHERE transaction_id = p_tx_id;

    IF FOUND THEN
        RETURN jsonb_build_object(
            'request_id', v_request.request_id,
            'transaction_id', p_tx_id,
            'status', v_request.status,
            'already_requested', true
        );
    END IF;

    -- MVP: allow synthetic transactions only.
    IF v_tx.is_synthetic IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Synthetic transactions only';
    END IF;

    -- Independent cybersecurity validation.
    IF v_tx.status IS DISTINCT FROM 'PROCESSING'
    OR v_tx.payment_service_status IS DISTINCT FROM 'SUCCEEDED'
    OR v_tx.ledger_service_status IS DISTINCT FROM 'POSTED'
    THEN
        RAISE EXCEPTION 'Invalid transaction state';
    END IF;

    -- Verify the exact debit and credit pair.
    IF NOT EXISTS (
        SELECT 1
        FROM public.ledger_entries
        WHERE transaction_id = p_tx_id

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

    IF EXISTS (
        SELECT 1
        FROM public.recovery_records
        WHERE transaction_id = p_tx_id
        AND status = 'APPLIED'
    ) THEN
        RAISE EXCEPTION 'Recovery already applied';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM nexus_security.recovery_approvals
        WHERE transaction_id = p_tx_id
        AND approval_status IN ('PENDING', 'APPROVED')
        AND used_at IS NULL
    ) THEN
        RAISE EXCEPTION 'Existing approval request';
    END IF;

    -- Register the request only.
    INSERT INTO nexus_security.recovery_requests (
        transaction_id,
        proposed_action
    )
    VALUES (
        p_tx_id,
        'MARK_COMPLETED'
    )
    RETURNING * INTO v_request;

    RETURN jsonb_build_object(
        'request_id', v_request.request_id,
        'transaction_id', p_tx_id,
        'action', 'MARK_COMPLETED',
        'status', 'REQUESTED',
        'requires_human_approval', true
    );

END;
$function$;

ALTER FUNCTION nexus_security.request_mark_completed(TEXT)
OWNER TO nexus_recovery_owner;

REVOKE ALL ON FUNCTION
    nexus_security.request_mark_completed(TEXT)
FROM PUBLIC, nexus_agent, nexus_approver;

GRANT EXECUTE ON FUNCTION
    nexus_security.request_mark_completed(TEXT)
TO nexus_recovery_worker;

COMMIT;