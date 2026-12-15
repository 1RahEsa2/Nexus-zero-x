BEGIN;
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
