
BEGIN;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_roles
        WHERE rolname = 'nexus_approval_owner'
    ) THEN
        CREATE ROLE nexus_approval_owner
            NOLOGIN NOSUPERUSER
            NOCREATEDB NOCREATEROLE
            NOREPLICATION NOBYPASSRLS;
    END IF;
END
$$;

GRANT USAGE ON SCHEMA nexus_security
TO nexus_approval_owner;

GRANT SELECT (approval_id, approval_status)
ON nexus_security.recovery_approvals
TO nexus_approval_owner;

GRANT UPDATE (
    approval_status,
    decided_by,
    decided_at,
    expires_at,
    rejection_reason
)
ON nexus_security.recovery_approvals
TO nexus_approval_owner;

CREATE OR REPLACE FUNCTION
nexus_security.decide_recovery_approval(
    p_approval_id BIGINT,
    p_decision TEXT,
    p_decided_by TEXT,
    p_rejection_reason TEXT DEFAULT NULL
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    v_now TIMESTAMPTZ := clock_timestamp();
BEGIN

    IF p_decision IS NULL OR
       p_decision NOT IN ('APPROVED', 'REJECTED')
    THEN
        RAISE EXCEPTION 'Invalid decision';
    END IF;

    IF p_decided_by IS NULL OR
       length(trim(p_decided_by)) NOT BETWEEN 1 AND 150
    THEN
        RAISE EXCEPTION 'Invalid approver identity';
    END IF;

    UPDATE nexus_security.recovery_approvals
    SET approval_status = p_decision,
        decided_by = p_decided_by,
        decided_at = v_now,

        expires_at = CASE
            WHEN p_decision = 'APPROVED'
            THEN v_now + INTERVAL '5 minutes'
            ELSE NULL
        END,

        rejection_reason = CASE
            WHEN p_decision = 'REJECTED'
            THEN p_rejection_reason
            ELSE NULL
        END

    WHERE approval_id = p_approval_id
    AND approval_status = 'PENDING';

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Approval not found or already decided';
    END IF;

    RETURN p_decision;
END;
$$;

ALTER FUNCTION nexus_security.decide_recovery_approval(
    BIGINT, TEXT, TEXT, TEXT
)
OWNER TO nexus_approval_owner;

REVOKE ALL ON FUNCTION
nexus_security.decide_recovery_approval(
    BIGINT, TEXT, TEXT, TEXT
)
FROM PUBLIC, nexus_agent, nexus_recovery;

GRANT EXECUTE ON FUNCTION
nexus_security.decide_recovery_approval(
    BIGINT, TEXT, TEXT, TEXT
)
TO nexus_approver;

COMMIT;
