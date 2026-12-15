
BEGIN;

-- 1. Register a trusted Slack approval request.

CREATE OR REPLACE FUNCTION
nexus_security.register_slack_approval(
    p_approval_id BIGINT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    v_request nexus_security.slack_approval_requests%ROWTYPE;
    v_new BOOLEAN;
BEGIN

    IF session_user <> 'nexus_slack_bridge' THEN
        RAISE EXCEPTION 'Authenticated Slack bridge required';
    END IF;

    INSERT INTO nexus_security.slack_approval_requests (
        approval_id,
        recovery_request_id,
        transaction_id,
        evidence_id,
        proposed_action
    )
    SELECT
        a.approval_id,
        r.request_id,
        a.transaction_id,
        a.evidence_id,
        a.proposed_action

    FROM nexus_security.pending_approval_requests a

    JOIN nexus_security.recovery_requests r
        ON r.transaction_id = a.transaction_id
        AND r.proposed_action = a.proposed_action

    JOIN public.transactions t
        ON t.transaction_id = a.transaction_id

    WHERE a.approval_id = p_approval_id
        AND r.status = 'WAITING_FOR_APPROVAL'
        AND t.is_synthetic IS TRUE
        AND t.status = 'PROCESSING'

    ON CONFLICT (approval_id) DO NOTHING;

    v_new := FOUND;

    SELECT * INTO v_request
    FROM nexus_security.slack_approval_requests
    WHERE approval_id = p_approval_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Trusted approval not found';
    END IF;

    IF v_request.decision IS NOT NULL
        OR v_request.expires_at <= clock_timestamp()
    THEN
        RAISE EXCEPTION 'Approval already decided or expired';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM nexus_security.pending_approval_requests a
        JOIN nexus_security.recovery_requests r
            ON r.transaction_id = a.transaction_id
            AND r.proposed_action = a.proposed_action
        JOIN public.transactions t
            ON t.transaction_id = a.transaction_id
        WHERE a.approval_id = v_request.approval_id
            AND a.evidence_id = v_request.evidence_id
            AND a.transaction_id = v_request.transaction_id
            AND a.proposed_action = v_request.proposed_action
            AND r.request_id = v_request.recovery_request_id
            AND r.status = 'WAITING_FOR_APPROVAL'
            AND t.is_synthetic IS TRUE
            AND t.status = 'PROCESSING'
    ) THEN
        RAISE EXCEPTION 'Trusted approval state changed';
    END IF;

    RETURN jsonb_build_object(
        'request_id', v_request.request_id,
        'approval_id', v_request.approval_id,
        'transaction_id', v_request.transaction_id,
        'evidence_id', v_request.evidence_id,
        'proposed_action', v_request.proposed_action,
        'validation_status', 'PASSED',
        'requested_at', v_request.requested_at,
        'expires_at', v_request.expires_at,
        'new_request', v_new
    );

END;
$$;


-- 2. Record an independently verified Slack decision.

CREATE OR REPLACE FUNCTION
nexus_security.record_slack_decision(
    p_request_id UUID,
    p_approval_id BIGINT,
    p_evidence_id BIGINT,
    p_transaction_id TEXT,
    p_proposed_action TEXT,
    p_decision TEXT,
    p_approver_id TEXT,
    p_channel_id TEXT,
    p_message_id TEXT,
    p_responded_at TIMESTAMPTZ,
    p_source TEXT
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    v_request nexus_security.slack_approval_requests%ROWTYPE;
    v_now TIMESTAMPTZ;
    v_result TEXT;
BEGIN

    IF session_user <> 'nexus_slack_bridge' THEN
        RAISE EXCEPTION 'Authenticated Slack bridge required';
    END IF;

    -- Validate the authorized Slack identity.
    IF p_approver_id IS DISTINCT FROM 'U0C9PSNECSC'
        OR p_channel_id IS DISTINCT FROM 'C0CRT3XC8LW'
        OR p_source IS DISTINCT FROM 'slack'
    THEN
        RAISE EXCEPTION 'Unauthorized Slack identity';
    END IF;

    IF p_decision IS NULL
        OR p_decision NOT IN ('APPROVED', 'REJECTED')
    THEN
        RAISE EXCEPTION 'Invalid decision';
    END IF;

    IF p_message_id IS NULL
        OR length(p_message_id) > 100
        OR p_message_id !~ '^[0-9]+[.][0-9]+$'
    THEN
        RAISE EXCEPTION 'Invalid Slack message identity';
    END IF;

    -- Lock the persistent request.
    SELECT * INTO v_request
    FROM nexus_security.slack_approval_requests
    WHERE request_id = p_request_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Unknown Slack approval request';
    END IF;

    IF v_request.decision IS NOT NULL THEN
        RAISE EXCEPTION 'Decision already registered';
    END IF;

    -- Verify exact request and evidence correlation.
    IF v_request.approval_id IS DISTINCT FROM p_approval_id
        OR v_request.evidence_id IS DISTINCT FROM p_evidence_id
        OR v_request.transaction_id IS DISTINCT FROM p_transaction_id
        OR v_request.proposed_action IS DISTINCT FROM p_proposed_action
    THEN
        RAISE EXCEPTION 'Approval identity mismatch';
    END IF;

    v_now := clock_timestamp();

    -- Validate the decision deadline.
    IF p_responded_at IS NULL
        OR NOT isfinite(p_responded_at)
        OR p_responded_at < v_request.requested_at
        OR p_responded_at > v_request.expires_at
        OR p_responded_at > v_now
        OR v_now >= v_request.expires_at
    THEN
        RAISE EXCEPTION 'Invalid or expired Slack decision';
    END IF;

    -- Do not execute using an old approval response.
    IF p_decision = 'APPROVED'
        AND p_responded_at + INTERVAL '5 minutes' <= v_now
    THEN
        RAISE EXCEPTION 'Execution authorization expired';
    END IF;

    -- Revalidate trusted recovery state.
    IF NOT EXISTS (
        SELECT 1
        FROM nexus_security.pending_approval_requests a

        JOIN nexus_security.recovery_requests r
            ON r.transaction_id = a.transaction_id
            AND r.proposed_action = a.proposed_action

        JOIN public.transactions t
            ON t.transaction_id = a.transaction_id

        WHERE a.approval_id = v_request.approval_id
            AND a.evidence_id = v_request.evidence_id
            AND a.transaction_id = v_request.transaction_id
            AND a.proposed_action = v_request.proposed_action
            AND r.request_id = v_request.recovery_request_id
            AND r.status = 'WAITING_FOR_APPROVAL'
            AND t.is_synthetic IS TRUE
            AND t.status = 'PROCESSING'
    ) THEN
        RAISE EXCEPTION 'Trusted recovery state changed';
    END IF;

    -- Reuse the existing protected approval function.
    v_result := nexus_security.decide_recovery_approval(
        v_request.approval_id,
        p_decision,
        'slack:' || p_approver_id,
        CASE
            WHEN p_decision = 'REJECTED'
            THEN 'Rejected through Slack'
            ELSE NULL
        END
    );

    -- Cap authorization at five minutes from the human decision.
    IF p_decision = 'APPROVED' THEN
        UPDATE nexus_security.recovery_approvals
        SET expires_at =
            p_responded_at + INTERVAL '5 minutes'
        WHERE approval_id = v_request.approval_id;
    END IF;

    -- Record the external decision for audit and replay protection.
    UPDATE nexus_security.slack_approval_requests
    SET
        decision = p_decision,
        approver_id = p_approver_id,
        message_id = p_message_id,
        responded_at = p_responded_at,
        registered_at = clock_timestamp()
    WHERE request_id = p_request_id;

    RETURN v_result;

END;
$$;


-- 3. Assign trusted ownership.

ALTER FUNCTION
nexus_security.register_slack_approval(BIGINT)
OWNER TO nexus_approval_owner;

ALTER FUNCTION
nexus_security.record_slack_decision(
    UUID, BIGINT, BIGINT,
    TEXT, TEXT, TEXT, TEXT,
    TEXT, TEXT, TIMESTAMPTZ, TEXT
)
OWNER TO nexus_approval_owner;


-- 4. Remove unauthorized function access.

REVOKE ALL ON FUNCTION
nexus_security.register_slack_approval(BIGINT)
FROM PUBLIC, nexus_agent,
     nexus_approver, nexus_recovery;

REVOKE ALL ON FUNCTION
nexus_security.record_slack_decision(
    UUID, BIGINT, BIGINT,
    TEXT, TEXT, TEXT, TEXT,
    TEXT, TEXT, TIMESTAMPTZ, TEXT
)
FROM PUBLIC, nexus_agent,
     nexus_approver, nexus_recovery;



DO $revoke_final_agent$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_roles
        WHERE rolname = 'final_agent'
    ) THEN
        REVOKE ALL ON FUNCTION
        nexus_security.register_slack_approval(BIGINT)
        FROM final_agent;

        REVOKE ALL ON FUNCTION
        nexus_security.record_slack_decision(
            UUID, BIGINT, BIGINT,
            TEXT, TEXT, TEXT, TEXT,
            TEXT, TEXT, TIMESTAMPTZ, TEXT
        )
        FROM final_agent;
    END IF;
END;
$revoke_final_agent$;

-- 5. Grant only restricted bridge access.

GRANT EXECUTE ON FUNCTION
nexus_security.register_slack_approval(BIGINT)
TO nexus_slack_bridge;

GRANT EXECUTE ON FUNCTION
nexus_security.record_slack_decision(
    UUID, BIGINT, BIGINT,
    TEXT, TEXT, TEXT, TEXT,
    TEXT, TEXT, TIMESTAMPTZ, TEXT
)
TO nexus_slack_bridge;

COMMIT;
