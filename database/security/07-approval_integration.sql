
BEGIN;

-- 1. Create dedicated login accounts

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_roles
        WHERE rolname = 'nexus_human_approver'
    ) THEN
        CREATE ROLE nexus_human_approver
            LOGIN INHERIT NOSUPERUSER
            NOCREATEDB NOCREATEROLE
            NOREPLICATION NOBYPASSRLS;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_roles
        WHERE rolname = 'nexus_recovery_worker'
    ) THEN
        CREATE ROLE nexus_recovery_worker
            LOGIN INHERIT NOSUPERUSER
            NOCREATEDB NOCREATEROLE
            NOREPLICATION NOBYPASSRLS;
    END IF;
END
$$;

-- 2. Assign restricted permissions

GRANT nexus_approver TO nexus_human_approver;

GRANT nexus_recovery TO nexus_recovery_worker;

-- 3. Allow the approver to review trusted requests

CREATE OR REPLACE VIEW
nexus_security.pending_approval_requests AS

SELECT
    a.approval_id,
    a.transaction_id,
    a.proposed_action,
    a.evidence_id,
    e.clone_db,
    e.backup_sha256,
    e.sandbox_recovery_id,
    e.validated_snapshot,
    a.created_at

FROM nexus_security.recovery_approvals AS a

JOIN nexus_security.recovery_evidence AS e
ON e.evidence_id = a.evidence_id

WHERE a.approval_status = 'PENDING'
AND a.transaction_id = e.transaction_id
AND a.proposed_action = e.proposed_action
AND a.sandbox_recovery_id = e.sandbox_recovery_id
AND a.validated_snapshot = e.validated_snapshot;

REVOKE ALL ON
nexus_security.pending_approval_requests
FROM PUBLIC, nexus_agent, nexus_recovery;

GRANT SELECT ON
nexus_security.pending_approval_requests
TO nexus_approver, nexus_approval_owner;

-- 4. Authenticated human decision

CREATE OR REPLACE FUNCTION
nexus_security.authenticated_approval(
    p_approval_id BIGINT,
    p_decision TEXT,
    p_rejection_reason TEXT DEFAULT NULL
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN

    IF session_user <> 'nexus_human_approver' THEN
        RAISE EXCEPTION
            'Authenticated approver required';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM nexus_security.pending_approval_requests
        WHERE approval_id = p_approval_id
    ) THEN
        RAISE EXCEPTION
            'Trusted pending approval not found';
    END IF;

    RETURN nexus_security.decide_recovery_approval(
        p_approval_id,
        p_decision,
        session_user::TEXT,
        p_rejection_reason
    );

END;
$$;

ALTER FUNCTION
nexus_security.authenticated_approval(
    BIGINT, TEXT, TEXT
)
OWNER TO nexus_approval_owner;

-- 5. Prevent direct access to the old function

REVOKE EXECUTE ON FUNCTION
nexus_security.decide_recovery_approval(
    BIGINT, TEXT, TEXT, TEXT
)
FROM PUBLIC, nexus_agent,
     nexus_approver, nexus_recovery;

-- 6. Protect the new approval function

REVOKE ALL ON FUNCTION
nexus_security.authenticated_approval(
    BIGINT, TEXT, TEXT
)
FROM PUBLIC, nexus_agent, nexus_recovery;

GRANT EXECUTE ON FUNCTION
nexus_security.authenticated_approval(
    BIGINT, TEXT, TEXT
)
TO nexus_approver;

COMMIT;
