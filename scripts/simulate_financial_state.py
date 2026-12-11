import asyncio
import os
import re
from decimal import Decimal

import asyncpg


SOURCE_IDS = [
    "PS-000126",
    "PS-000003",
    "PS-000257",
]


async def main():

    database = os.environ["LOADER_DB_NAME"]

    # Restrict simulation to sandbox clones.
    if not re.fullmatch(
        r"sandbox_clone_[0-9]{8}_[0-9]{6}_[0-9]{3}",
        database,
    ):
        raise RuntimeError("Invalid sandbox database")

    conn = await asyncpg.connect(
        host="sandbox-db",
        port=5432,
        database=database,
        user="sandbox_admin",
        password=os.environ["SANDBOX_PASSWORD"],
    )

    try:
        async with conn.transaction():

            for source_id in SOURCE_IDS:

                source = await conn.fetchrow(
                    """
                    SELECT amount, simulation_scenario
                    FROM public.transactions
                    WHERE transaction_id = $1
                    """,
                    source_id,
                )

                if source is None:
                    raise RuntimeError(
                        f"Source not found: {source_id}"
                    )

                amount = source["amount"]
                scenario = source["simulation_scenario"]

                tx_id = f"SIM-{source_id}"
                sender = f"{tx_id}-A"
                receiver = f"{tx_id}-B"

                if await conn.fetchval(
                    """
                    SELECT EXISTS (
                        SELECT 1 FROM public.transactions
                        WHERE transaction_id = $1
                    )
                    """,
                    tx_id,
                ):
                    raise RuntimeError(
                        f"Simulation already exists: {tx_id}"
                    )

                opening_balance = (
                    Decimal("0")
                    if scenario == "PAYMENT_FAILED"
                    else amount + Decimal("100")
                )

                # Create separate synthetic accounts.
                await conn.executemany(
                    """
                    INSERT INTO public.accounts
                        (account_id, balance)
                    VALUES ($1, $2)
                    """,
                    [
                        (sender, opening_balance),
                        (receiver, Decimal("0")),
                    ],
                )

                if scenario == "PAYMENT_FAILED":

                    # Verify that the payment function rejects
                    # insufficient funds.
                    try:
                        async with conn.transaction():
                            await conn.fetchval(
                                """
                                SELECT nexus_payment.execute_transfer(
                                    $1, $2, $3, $4
                                )
                                """,
                                sender, receiver, amount, tx_id,
                            )

                    except asyncpg.PostgresError as error:
                        if (
                            error.sqlstate != "22023"
                            or error.message != "Insufficient balance"
                        ):
                            raise

                    else:
                        raise RuntimeError(
                            "Unexpected payment success"
                        )

                    # Record the synthetic failed attempt.
                    await conn.execute(
                        """
                        INSERT INTO public.transactions (
                            transaction_id, sender_id,
                            receiver_id, amount, status,
                            payment_service_status,
                            ledger_service_status,
                            is_synthetic,
                            is_generated_transaction
                        )
                        VALUES (
                            $1, $2, $3, $4, 'FAILED',
                            'FAILED', 'NOT_CREATED',
                            true, true
                        )
                        """,
                        tx_id, sender, receiver, amount,
                    )

                else:

                    # Execute the existing secure payment function.
                    await conn.fetchval(
                        """
                        SELECT nexus_payment.execute_transfer(
                            $1, $2, $3, $4
                        )
                        """,
                        sender, receiver, amount, tx_id,
                    )

                    await conn.execute(
                        """
                        UPDATE public.transactions
                        SET is_synthetic = true,
                            is_generated_transaction = true
                        WHERE transaction_id = $1
                        """,
                        tx_id,
                    )

                    if scenario == "LEDGER_PENDING":

                        # Inject post-payment ledger loss
                        # in the isolated sandbox only.
                        await conn.execute(
                            """
                            DELETE FROM public.ledger_entries
                            WHERE transaction_id = $1
                            AND entry_type = 'CREDIT'
                            """,
                            tx_id,
                        )

                        await conn.execute(
                            """
                            UPDATE public.transactions
                            SET status = 'PROCESSING',
                                ledger_service_status = 'PENDING',
                                recovery_required = true,
                                failure_injected = true,
                                failure_type = 'LEDGER_POSTING_FAILURE'
                            WHERE transaction_id = $1
                            """,
                            tx_id,
                        )

                print(f"{tx_id}: {scenario} simulated")

        print("FINANCIAL SIMULATION COMPLETED")

    finally:
        await conn.close()


if __name__ == "__main__":
    asyncio.run(main())