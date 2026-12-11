
import os
import sys
import re
import psycopg

if len(sys.argv) != 3:
    raise SystemExit(
        "Usage: sandbox_validate_clone.py CLONE_DB TX_ID"
    )

clone_db = sys.argv[1]
tx_id = sys.argv[2]

if not re.fullmatch(
    r"sandbox_clone_\d{8}_\d{6}_\d{3}",
    clone_db
):
    raise SystemExit("ACCESS DENIED: Invalid clone")

with psycopg.connect(
    host="sandbox-db",
    dbname=clone_db,
    user="sandbox_admin",
    password=os.environ["SANDBOX_PASSWORD"]
) as conn:

    with conn.cursor() as cur:

        cur.execute("""
            WITH verified AS (
                UPDATE public.transactions AS t
                SET status = 'COMPLETED',
                    updated_at = CURRENT_TIMESTAMP
                WHERE t.transaction_id = %s
                AND t.status = 'PROCESSING'
                AND t.payment_service_status = 'SUCCEEDED'
                AND t.ledger_service_status = 'POSTED'

                AND EXISTS (
                    SELECT 1
                    FROM public.ledger_entries l
                    WHERE l.transaction_id = t.transaction_id
                    GROUP BY l.transaction_id

                    HAVING COUNT(*) = 2

                    AND COUNT(*) FILTER (
                        WHERE l.entry_type = 'DEBIT'
                        AND l.account_id = t.sender_id
                        AND l.amount = t.amount
                    ) = 1

                    AND COUNT(*) FILTER (
                        WHERE l.entry_type = 'CREDIT'
                        AND l.account_id = t.receiver_id
                        AND l.amount = t.amount
                    ) = 1
                )

                RETURNING transaction_id,
                          sender_id,
                          receiver_id,
                          amount
            )

            INSERT INTO public.recovery_records
            (
                transaction_id,
                proposed_action,
                reason,
                sandbox_result,
                status
            )

            SELECT transaction_id,
                   'MARK_COMPLETED',
                   'Financial evidence verified',
                   jsonb_build_object(
                       'validation', 'passed',
                       'clone_db', %s::text,
                       'sender_id', sender_id,
                       'receiver_id', receiver_id,
                       'amount', amount
                   ),
                   'VALIDATED'

            FROM verified
            RETURNING recovery_id

        """, (tx_id, clone_db))

        result = cur.fetchone()

        if result is None:
            raise SystemExit("VALIDATION FAILED")

print("VALIDATION PASSED")
print("Clone database:", clone_db)
print("Transaction:", tx_id)
print("Validation record:", result[0])
