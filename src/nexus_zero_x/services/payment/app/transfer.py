
import os
import psycopg
from decimal import Decimal


class DuplicateTransactionError(Exception):
    pass


def transfer(sender, receiver, amount, tx_id):

    # Validate transaction data
    if sender == receiver:
        raise ValueError("Sender and receiver must be different")

    if not amount.is_finite() or amount <= Decimal("0"):
        raise ValueError("Invalid amount")

    if amount >= Decimal("10000000000"):
        raise ValueError("Amount exceeds allowed limit")

    if amount != amount.quantize(Decimal("0.01")):
        raise ValueError("Only two decimal places are allowed")

    try:

        # Connect using restricted payment account
        with psycopg.connect(
            host="postgres",
            dbname="nexus_final_live",
            user="nexus_payment_service",
            password=os.environ["NEXUS_PAYMENT_PASSWORD"]
        ) as conn:

            with conn.cursor() as cur:

                cur.execute("""
                    SELECT nexus_payment.execute_transfer(
                        %s, %s, %s, %s
                    )
                """, (
                    sender,
                    receiver,
                    amount,
                    tx_id
                ))

                result = cur.fetchone()[0]

        return result

    except psycopg.Error as e:

        if e.sqlstate == "PZ001":
            raise DuplicateTransactionError(
                "Transaction already exists"
            ) from e

        if e.sqlstate == "22023":
            raise ValueError(
                "Transaction rejected: invalid data or insufficient balance"
            ) from e

        raise
