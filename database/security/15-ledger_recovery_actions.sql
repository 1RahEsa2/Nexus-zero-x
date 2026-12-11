BEGIN;

ALTER TABLE nexus_security.recovery_approvals
DROP CONSTRAINT recovery_approvals_proposed_action_check;

ALTER TABLE nexus_security.recovery_approvals
ADD CONSTRAINT recovery_approvals_proposed_action_check
CHECK (
    proposed_action IN (
        'MARK_COMPLETED',
        'RESTORE_MISSING_LEDGER'
    )
);

ALTER TABLE nexus_security.recovery_evidence
DROP CONSTRAINT recovery_evidence_proposed_action_check;

ALTER TABLE nexus_security.recovery_evidence
ADD CONSTRAINT recovery_evidence_proposed_action_check
CHECK (
    proposed_action IN (
        'MARK_COMPLETED',
        'RESTORE_MISSING_LEDGER'
    )
);

COMMIT;