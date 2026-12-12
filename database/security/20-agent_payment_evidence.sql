BEGIN;

GRANT USAGE ON SCHEMA nexus_payment
TO nexus_agent;

GRANT SELECT (
    transaction_id,
    sender_id,
    receiver_id,
    amount,
    executed_at
)
ON nexus_payment.payment_receipts
TO nexus_agent;

COMMIT;