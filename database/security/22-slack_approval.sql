-- Restricted Slack approval authorization and audit trail

BEGIN;

-- Dedicated external approval bridge.
CREATE ROLE nexus_slack_bridge
    LOGIN NOINHERIT NOSUPERUSER
    NOCREATEDB NOCREATEROLE
    NOREPLICATION NOBYPASSRLS;

GRANT CONNECT ON DATABASE nexus_final_live
TO nexus_slack_bridge;

GRANT USAGE ON SCHEMA nexus_security
TO nexus_slack_bridge;


-- Persistent correlation between database and Slack.
CREATE TABLE nexus_security.slack_approval_requests (

    request_id UUID PRIMARY KEY
        DEFAULT gen_random_uuid(),

    approval_id BIGINT NOT NULL UNIQUE
        REFERENCES nexus_security.recovery_approvals(
            approval_id
        ),

    recovery_request_id BIGINT NOT NULL
        REFERENCES nexus_security.recovery_requests(
            request_id
        ),

    transaction_id VARCHAR(100) NOT NULL,

    evidence_id BIGINT NOT NULL
        REFERENCES nexus_security.recovery_evidence(
            evidence_id
        ),

    proposed_action VARCHAR(50) NOT NULL
        CHECK (
            proposed_action IN (
                'MARK_COMPLETED',
                'RESTORE_MISSING_LEDGER'
            )
        ),

    requested_at TIMESTAMPTZ NOT NULL
        DEFAULT clock_timestamp(),

    expires_at TIMESTAMPTZ NOT NULL
        DEFAULT (
            clock_timestamp() + INTERVAL '24 hours'
        ),

    decision VARCHAR(20)
        CHECK (
            decision IN ('APPROVED', 'REJECTED')
        ),

    approver_id TEXT,

    message_id TEXT UNIQUE,

    responded_at TIMESTAMPTZ,

    registered_at TIMESTAMPTZ,

    CHECK (expires_at > requested_at)

);

ALTER TABLE nexus_security.slack_approval_requests
OWNER TO nexus_approval_owner;


-- No direct access to approval tracking.
REVOKE ALL ON
    nexus_security.slack_approval_requests
FROM PUBLIC, nexus_agent, nexus_approver,
     nexus_recovery, nexus_slack_bridge;


-- Minimum permissions for the trusted function owner.
GRANT SELECT (
    request_id,
    transaction_id,
    proposed_action,
    status
)
ON nexus_security.recovery_requests
TO nexus_approval_owner;

GRANT SELECT (
    transaction_id,
    is_synthetic,
    status
)
ON public.transactions
TO nexus_approval_owner;

GRANT SELECT (used_at)
ON nexus_security.recovery_approvals
TO nexus_approval_owner;

COMMIT;
