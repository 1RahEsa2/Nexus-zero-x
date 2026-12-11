
BEGIN;

CREATE TABLE nexus_security.recovery_evidence (

    evidence_id BIGINT GENERATED ALWAYS
        AS IDENTITY PRIMARY KEY,

    transaction_id VARCHAR(100) NOT NULL
        REFERENCES public.transactions(transaction_id),

    proposed_action VARCHAR(50) NOT NULL
        CHECK (proposed_action = 'MARK_COMPLETED'),

    clone_db TEXT NOT NULL
        CHECK (
            clone_db ~
            '^sandbox_clone_[0-9]{8}_[0-9]{6}_[0-9]{3}$'
        ),

    sandbox_recovery_id BIGINT NOT NULL,

    backup_sha256 TEXT NOT NULL
        CHECK (backup_sha256 ~ '^[a-f0-9]{64}$'),

    validated_snapshot JSONB NOT NULL
        CHECK (
            jsonb_typeof(validated_snapshot) = 'object'
        ),

    validated_at TIMESTAMPTZ NOT NULL
        DEFAULT CURRENT_TIMESTAMP,

    UNIQUE (clone_db, sandbox_recovery_id)
);

REVOKE ALL ON TABLE
    nexus_security.recovery_evidence
FROM PUBLIC, nexus_agent,
     nexus_approver, nexus_recovery;

ALTER TABLE nexus_security.recovery_approvals
ADD COLUMN evidence_id BIGINT
REFERENCES nexus_security.recovery_evidence(evidence_id);

COMMIT;
