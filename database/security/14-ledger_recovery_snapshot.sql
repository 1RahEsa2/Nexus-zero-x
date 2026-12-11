BEGIN;

CREATE OR REPLACE FUNCTION
    nexus_security.ledger_recovery_snapshot(p_tx_id text)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = pg_catalog, pg_temp
AS $function$

    SELECT jsonb_build_object(
        'transaction_id', t.transaction_id,
        'sender_id', t.sender_id,
        'receiver_id', t.receiver_id,
        'amount', t.amount,
        'status', t.status,
        'payment_service_status', t.payment_service_status,
        'ledger_service_status', t.ledger_service_status,

        'payment_receipt', (
            SELECT jsonb_build_object(
                'sender_id', p.sender_id,
                'receiver_id', p.receiver_id,
                'amount', p.amount,
                'executed_at_epoch',
                EXTRACT(EPOCH FROM p.executed_at)
            )
            FROM nexus_payment.payment_receipts p
            WHERE p.transaction_id = t.transaction_id
        ),

        'ledger_entries', COALESCE(
            (
                SELECT jsonb_agg(
                    jsonb_build_object(
                        'account_id', l.account_id,
                        'entry_type', l.entry_type,
                        'amount', l.amount
                    )
                    ORDER BY
                        l.entry_type,
                        l.account_id,
                        l.amount
                )
                FROM public.ledger_entries l
                WHERE l.transaction_id = t.transaction_id
            ),
            '[]'::jsonb
        )
    )

    FROM public.transactions t
    WHERE t.transaction_id = p_tx_id;

$function$;

REVOKE ALL ON FUNCTION
    nexus_security.ledger_recovery_snapshot(text)
FROM PUBLIC;

GRANT USAGE ON SCHEMA nexus_payment
TO nexus_recovery_owner;

GRANT SELECT ON nexus_payment.payment_receipts
TO nexus_recovery_owner;

GRANT EXECUTE ON FUNCTION
    nexus_security.ledger_recovery_snapshot(text)
TO nexus_recovery_owner;

COMMIT;