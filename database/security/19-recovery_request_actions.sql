
BEGIN;

-- Support both recovery actions.

ALTER TABLE nexus_security.recovery_requests
DROP CONSTRAINT IF EXISTS
    recovery_requests_proposed_action_check;

ALTER TABLE nexus_security.recovery_requests
ADD CONSTRAINT recovery_requests_proposed_action_check
CHECK (
    proposed_action IN (
        'MARK_COMPLETED',
        'RESTORE_MISSING_LEDGER'
    )
);


-- Central entry point for recovery requests.

CREATE OR REPLACE FUNCTION
    nexus_security.request_recovery_action(
        p_tx_id TEXT,
        p_action TEXT
    )

RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp

AS $function$

DECLARE

    v_tx public.transactions%ROWTYPE;

    v_request
        nexus_security.recovery_requests%ROWTYPE;

    v_validation JSONB;

BEGIN

    -- 1. Validate requested action

    IF p_action IS NULL
    OR p_action NOT IN (
        'MARK_COMPLETED',
        'RESTORE_MISSING_LEDGER'
    ) THEN

        RAISE EXCEPTION
            'Unsupported recovery action';

    END IF;


    -- 2. Lock original transaction

    SELECT *
    INTO v_tx

    FROM public.transactions

    WHERE transaction_id = p_tx_id

    FOR UPDATE;

    IF NOT FOUND THEN

        RAISE EXCEPTION
            'Transaction not found';

    END IF;


    -- 3. Prevent duplicate or conflicting requests

    SELECT *
    INTO v_request

    FROM nexus_security.recovery_requests

    WHERE transaction_id = p_tx_id;

    IF FOUND THEN

        IF v_request.proposed_action
            IS DISTINCT FROM p_action
        THEN

            RAISE EXCEPTION
                'Conflicting recovery request';

        END IF;

        RETURN jsonb_build_object(

            'request_id', v_request.request_id,

            'transaction_id', p_tx_id,

            'action', v_request.proposed_action,

            'status', v_request.status,

            'already_requested', true

        );

    END IF;


    -- 4. Preserve the existing recovery pipeline

    IF p_action = 'MARK_COMPLETED' THEN

        RETURN nexus_security.request_mark_completed(
            p_tx_id
        );

    END IF;


    -- 5. MVP supports synthetic transactions only

    IF v_tx.is_synthetic IS DISTINCT FROM true THEN

        RAISE EXCEPTION
            'Synthetic transactions only';

    END IF;


    -- 6. Independently validate ledger recovery

    v_validation :=
        nexus_security.validate_ledger_recovery(
            p_tx_id
        );

    IF v_validation->>'valid'
        IS DISTINCT FROM 'true'

    OR v_validation->>'proposed_action'
        IS DISTINCT FROM p_action

    THEN

        RAISE EXCEPTION
            'Ledger recovery rejected: %',
            v_validation->>'reason';

    END IF;


    -- 7. Prevent repeated recovery

    IF EXISTS (

        SELECT 1

        FROM public.recovery_records

        WHERE transaction_id = p_tx_id

        AND status = 'APPLIED'

    ) THEN

        RAISE EXCEPTION
            'Recovery already applied';

    END IF;


    -- 8. Prevent duplicate active approvals

    IF EXISTS (

        SELECT 1

        FROM nexus_security.recovery_approvals

        WHERE transaction_id = p_tx_id

        AND used_at IS NULL

        AND (

            approval_status = 'PENDING'

            OR (

                approval_status = 'APPROVED'

                AND expires_at > clock_timestamp()

            )

        )

    ) THEN

        RAISE EXCEPTION
            'Existing approval request';

    END IF;


    -- 9. Register the request only

    INSERT INTO nexus_security.recovery_requests (

        transaction_id,
        proposed_action

    )

    VALUES (

        p_tx_id,
        p_action

    )

    RETURNING *
    INTO v_request;


    RETURN jsonb_build_object(

        'request_id', v_request.request_id,

        'transaction_id', p_tx_id,

        'action', p_action,

        'status', 'REQUESTED',

        'requires_human_approval', true

    );

END;

$function$;


-- Restricted function ownership.

ALTER FUNCTION
    nexus_security.request_recovery_action(TEXT, TEXT)
OWNER TO nexus_recovery_owner;


-- Agent must request recovery through the API.

REVOKE ALL ON FUNCTION
    nexus_security.request_recovery_action(TEXT, TEXT)
FROM PUBLIC, nexus_agent, nexus_approver, nexus_recovery;


GRANT EXECUTE ON FUNCTION
    nexus_security.request_recovery_action(TEXT, TEXT)
TO nexus_recovery_worker;

-- BEGIN INCIDENT QUARANTINE CLASSIFICATION
-- Read-only classification. A parked incident is NOT a completed transaction.
CREATE OR REPLACE VIEW nexus_security.parked_rejections AS
SELECT t.transaction_id, r.request_id, a.approval_id
FROM public.transactions t
JOIN nexus_security.recovery_requests r ON r.transaction_id = t.transaction_id
JOIN nexus_security.recovery_approvals a
  ON a.transaction_id = t.transaction_id AND a.proposed_action = r.proposed_action
WHERE t.is_synthetic IS TRUE AND t.status = 'PROCESSING'
  AND r.status = 'REJECTED' AND a.approval_status = 'REJECTED'
  AND a.used_at IS NULL AND a.evidence_id IS NOT NULL
  AND a.approval_id = (
    SELECT max(b.approval_id) FROM nexus_security.recovery_approvals b
    WHERE b.transaction_id = t.transaction_id AND b.proposed_action = r.proposed_action
  )
  AND NOT EXISTS (
    SELECT 1 FROM nexus_security.recovery_approvals b
    WHERE b.transaction_id = t.transaction_id
      AND b.approval_status IN ('PENDING', 'APPROVED') AND b.used_at IS NULL
  )
  AND NOT EXISTS (
    SELECT 1 FROM public.recovery_records rr
    WHERE rr.transaction_id = t.transaction_id AND rr.status = 'APPLIED'
  );
REVOKE ALL ON nexus_security.parked_rejections FROM PUBLIC;
-- END INCIDENT QUARANTINE CLASSIFICATION

COMMIT;
