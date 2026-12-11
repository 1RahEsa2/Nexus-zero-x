
-- NEXUS ZERO X
-- Secure Human-in-the-Loop Approval

BEGIN;

CREATE SCHEMA IF NOT EXISTS nexus_security
AUTHORIZATION nexus_admin;

CREATE TABLE nexus_security.recovery_approvals (

    approval_id BIGINT GENERATED ALWAYS
        AS IDENTITY PRIMARY KEY,

    transaction_id VARCHAR(100) NOT NULL
        REFERENCES public.transactions(transaction_id),

    proposed_action VARCHAR(50) NOT NULL
        CHECK (proposed_action = 'MARK_COMPLETED'),

    sandbox_recovery_id BIGINT NOT NULL,

    validated_snapshot JSONB NOT NULL
        CHECK (jsonb_typeof(validated_snapshot) = 'object'),

    approval_status VARCHAR(20) NOT NULL
        DEFAULT 'PENDING'
        CHECK (approval_status IN (
            'PENDING',
            'APPROVED',
            'REJECTED'
        )),

    created_at TIMESTAMPTZ NOT NULL
        DEFAULT CURRENT_TIMESTAMP,

    decided_by VARCHAR(150),

    decided_at TIMESTAMPTZ,

    expires_at TIMESTAMPTZ,

    used_at TIMESTAMPTZ,

    rejection_reason TEXT,

    CHECK (
        (
            approval_status = 'PENDING'
            AND decided_by IS NULL
            AND decided_at IS NULL
            AND expires_at IS NULL
            AND used_at IS NULL
        )
        OR
        (
            approval_status = 'APPROVED'
            AND decided_by IS NOT NULL
            AND decided_at IS NOT NULL
            AND expires_at IS NOT NULL
            AND expires_at > decided_at
        )
        OR
        (
            approval_status = 'REJECTED'
            AND decided_by IS NOT NULL
            AND decided_at IS NOT NULL
            AND expires_at IS NULL
            AND used_at IS NULL
        )
    ),

    CHECK (
        used_at IS NULL
        OR (
            approval_status = 'APPROVED'
            AND used_at >= decided_at
            AND used_at <= expires_at
        )
    )
);

REVOKE ALL ON SCHEMA nexus_security
FROM PUBLIC, nexus_agent, nexus_recovery;

REVOKE ALL ON TABLE
    nexus_security.recovery_approvals
FROM PUBLIC, nexus_agent, nexus_recovery;

COMMIT;
