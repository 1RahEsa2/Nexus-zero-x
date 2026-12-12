
import argparse
import asyncio
import os

from collections import Counter
from decimal import Decimal

import asyncpg


SANDBOX = "sandbox_clone_20261211_190058_233"

ZERO = Decimal("0.00")
BUFFER = Decimal("100.00")
MAX_AMOUNT = Decimal("10000000000")

EXPECTED = {
    "COMPLETED": 407,
    "LEDGER_PENDING": 47,
    "PAYMENT_FAILED": 27,
    "UNCERTAIN": 19,
}

STATES = {
    "COMPLETED": (
        "COMPLETED",
        "SUCCEEDED",
        "POSTED",
        None,
        False,
    ),
    "LEDGER_PENDING": (
        "PROCESSING",
        "SUCCEEDED",
        "PENDING",
        "LEDGER_POSTING_FAILURE",
        True,
    ),
    "PAYMENT_FAILED": (
        "FAILED",
        "FAILED",
        "NOT_CREATED",
        "PAYMENT_SERVICE_ERROR",
        False,
    ),
    "UNCERTAIN": (
        "UNCERTAIN",
        "UNKNOWN",
        "UNKNOWN",
        "NETWORK_TIMEOUT",
        True,
    ),
}

METADATA_COLUMNS = (
    "paysim_step",
    "paysim_type",
    "simulation_scenario",
    "idempotency_key",
    "correlation_id",
    "payment_service_status",
    "ledger_service_status",
    "payment_service_node",
    "ledger_service_node",
    "retry_count",
    "failure_injected",
    "failure_type",
    "recovery_required",
    "is_synthetic",
    "is_generated_transaction",
    "simulation_timestamp",
)


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


async def check_schema(conn):

    required = {
        ("public", "accounts"): {
            "account_id", "balance"
        },
        ("public", "transactions"): {
            "transaction_id",
            "sender_id",
            "receiver_id",
            "amount",
            "status",
            *METADATA_COLUMNS,
        },
        ("public", "ledger_entries"): {
            "transaction_id",
            "account_id",
            "entry_type",
            "amount",
        },
        ("nexus_payment", "payment_receipts"): {
            "transaction_id",
            "sender_id",
            "receiver_id",
            "amount",
        },
    }

    for (schema, table), expected in required.items():

        rows = await conn.fetch(
            """
            SELECT column_name
            FROM information_schema.columns
            WHERE table_schema = $1
              AND table_name = $2
            """,
            schema,
            table,
        )

        actual = {
            row["column_name"] for row in rows
        }

        require(
            expected <= actual,
            f"Missing columns in {schema}.{table}: "
            f"{expected - actual}"
        )

    function_ok = await conn.fetchval(
        """
        SELECT EXISTS (
            SELECT 1
            FROM pg_proc
            WHERE oid = to_regprocedure(
                'nexus_payment.execute_transfer(text,text,numeric,text)'
            )
            AND prosecdef = true
            AND prorettype = 'jsonb'::regtype
        )
        """
    )

    require(
        function_ok,
        "Secure payment function not found"
    )

    print("SCHEMA VALIDATION: PASSED")


async def transfer(conn, case):

    return await conn.fetchval(
        """
        SELECT nexus_payment.execute_transfer(
            $1, $2, $3, $4
        )
        """,
        case["sender"],
        case["receiver"],
        case["amount"],
        case["tx_id"],
    )


async def expect_rejection(
    conn, case, sqlstate, message
):

    try:

        async with conn.transaction():

            await transfer(conn, case)

            raise RuntimeError(
                f"{case['tx_id']}: unexpected payment success"
            )

    except asyncpg.PostgresError as error:

        require(
            error.sqlstate == sqlstate
            and error.message == message,
            f"{case['tx_id']}: unexpected rejection"
        )


def make_case(source, uncertain_paid=False):

    source_id = source["transaction_id"]
    scenario = source["simulation_scenario"]
    amount = source["amount"]

    status, payment, ledger, failure, recovery = (
        STATES[scenario]
    )

    # Validate original augmented metadata.

    require(
        (
            source["status"],
            source["payment_service_status"],
            source["ledger_service_status"],
            source["failure_type"],
            source["recovery_required"],
        ) == STATES[scenario],
        f"{source_id}: inconsistent source metadata"
    )

    require(
        source["failure_injected"] == (failure is not None),
        f"{source_id}: invalid failure flag"
    )

    for field in (
        "idempotency_key",
        "correlation_id",
        "payment_service_node",
        "ledger_service_node",
        "simulation_timestamp",
    ):

        require(
            source[field] is not None
            and source[field] != "",
            f"{source_id}: missing {field}"
        )

    require(
        source["retry_count"] is not None
        and source["retry_count"] >= 0,
        f"{source_id}: invalid retry count"
    )

    tx_id = f"BATCH-{source_id}"

    paid = (
        scenario in (
            "COMPLETED",
            "LEDGER_PENDING",
        )
        or (
            scenario == "UNCERTAIN"
            and uncertain_paid
        )
    )

    opening = (
        ZERO
        if scenario == "PAYMENT_FAILED"
        else amount + BUFFER
    )

    label = scenario

    if scenario == "UNCERTAIN":

        label = (
            "UNCERTAIN_PAID"
            if paid
            else "UNCERTAIN_NOT_PAID"
        )

    metadata = {
        "paysim_step": source["paysim_step"],
        "paysim_type": source["paysim_type"],
        "simulation_scenario": scenario,

        "idempotency_key":
            f"batch-{source['idempotency_key']}",

        "correlation_id":
            f"batch-{source['correlation_id']}",

        "payment_service_status": payment,
        "ledger_service_status": ledger,

        "payment_service_node":
            source["payment_service_node"],

        "ledger_service_node":
            source["ledger_service_node"],

        "retry_count":
            source["retry_count"],

        "failure_injected":
            source["failure_injected"],

        "failure_type": failure,
        "recovery_required": recovery,
        "is_synthetic": True,
        "is_generated_transaction": True,

        "simulation_timestamp":
            source["simulation_timestamp"],
    }

    return {
        "source_id": source_id,
        "tx_id": tx_id,
        "sender": f"{tx_id}-A",
        "receiver": f"{tx_id}-B",
        "amount": amount,
        "scenario": scenario,
        "opening": opening,
        "paid": paid,
        "status": status,
        "missing_credit": scenario == "LEDGER_PENDING",
        "metadata": metadata,
        "label": label,
    }


async def save_metadata(conn, case):

    # Column names come only from the fixed tuple above.

    assignments = ", ".join(
        f"{column} = ${index}"
        for index, column in enumerate(
            METADATA_COLUMNS,
            start=3,
        )
    )

    values = [
        case["metadata"][column]
        for column in METADATA_COLUMNS
    ]

    result = await conn.execute(
        f"""
        UPDATE public.transactions
        SET status = $2,
            {assignments}
        WHERE transaction_id = $1
        """,
        case["tx_id"],
        case["status"],
        *values,
    )

    require(
        result == "UPDATE 1",
        f"{case['tx_id']}: metadata update failed"
    )


async def verify_case(conn, case):

    tx_id = case["tx_id"]
    sender = case["sender"]
    receiver = case["receiver"]
    amount = case["amount"]
    opening = case["opening"]
    paid = case["paid"]

    # Verify transaction and augmented metadata.

    tx = await conn.fetchrow(
        """
        SELECT *
        FROM public.transactions
        WHERE transaction_id = $1
        """,
        tx_id,
    )

    require(
        tx is not None,
        f"{tx_id}: transaction missing"
    )

    expected = {
        "sender_id": sender,
        "receiver_id": receiver,
        "amount": amount,
        "status": case["status"],
        **case["metadata"],
    }

    for column, value in expected.items():

        require(
            tx[column] == value,
            f"{tx_id}: {column} mismatch"
        )

    # Verify account balances.

    accounts = await conn.fetch(
        """
        SELECT account_id, balance
        FROM public.accounts
        WHERE account_id IN ($1, $2)
        """,
        sender,
        receiver,
    )

    actual_balances = {
        row["account_id"]: row["balance"]
        for row in accounts
    }

    expected_balances = {
        sender: opening - amount if paid else opening,
        receiver: amount if paid else ZERO,
    }

    require(
        actual_balances == expected_balances,
        f"{tx_id}: balance mismatch"
    )

    require(
        sum(actual_balances.values()) == opening,
        f"{tx_id}: money conservation failed"
    )

    # Verify payment receipts.

    receipts = await conn.fetch(
        """
        SELECT sender_id, receiver_id, amount
        FROM nexus_payment.payment_receipts
        WHERE transaction_id = $1
        """,
        tx_id,
    )

    expected_receipts = (
        [(sender, receiver, amount)]
        if paid else []
    )

    require(
        [tuple(row) for row in receipts]
        == expected_receipts,
        f"{tx_id}: receipt mismatch"
    )

    # Verify exact ledger entries.

    entries = await conn.fetch(
        """
        SELECT entry_type, account_id, amount
        FROM public.ledger_entries
        WHERE transaction_id = $1
        """,
        tx_id,
    )

    expected_entries = Counter()

    if paid:

        expected_entries[
            ("DEBIT", sender, amount)
        ] = 1

        if not case["missing_credit"]:

            expected_entries[
                ("CREDIT", receiver, amount)
            ] = 1

    require(
        Counter(tuple(row) for row in entries)
        == expected_entries,
        f"{tx_id}: ledger mismatch"
    )


async def simulate_case(conn, case):

    tx_id = case["tx_id"]

    # Independent synthetic accounts.

    await conn.executemany(
        """
        INSERT INTO public.accounts (
            account_id, balance
        )
        VALUES ($1, $2)
        """,
        [
            (case["sender"], case["opening"]),
            (case["receiver"], ZERO),
        ],
    )

    if case["paid"]:

        # Use the existing payment implementation.

        await transfer(conn, case)

    else:

        if case["scenario"] == "PAYMENT_FAILED":

            await expect_rejection(
                conn,
                case,
                "22023",
                "Insufficient balance",
            )

        # Record failed or uncertain synthetic attempt.
        # No successful financial movement occurred.

        await conn.execute(
            """
            INSERT INTO public.transactions (
                transaction_id,
                sender_id,
                receiver_id,
                amount,
                status,
                payment_service_status,
                ledger_service_status,
                is_synthetic,
                is_generated_transaction
            )
            VALUES (
                $1, $2, $3, $4, $5,
                $6, $7, true, true
            )
            """,
            tx_id,
            case["sender"],
            case["receiver"],
            case["amount"],
            case["status"],
            case["metadata"]["payment_service_status"],
            case["metadata"]["ledger_service_status"],
        )

    if case["missing_credit"]:

        # Inject missing ledger evidence only
        # into the newly created sandbox transaction.

        result = await conn.execute(
            """
            DELETE FROM public.ledger_entries
            WHERE transaction_id = $1
              AND account_id = $2
              AND entry_type = 'CREDIT'
            """,
            tx_id,
            case["receiver"],
        )

        require(
            result == "DELETE 1",
            f"{tx_id}: ledger simulation failed"
        )

    await save_metadata(conn, case)

    await verify_case(conn, case)

    # Test duplicate transaction prevention.

    await expect_rejection(
        conn,
        case,
        "PZ001",
        "Transaction already exists",
    )

    # Verify no financial changes after rejection.

    await verify_case(conn, case)


async def original_snapshot(conn):

    transactions = await conn.fetch(
        """
        SELECT transaction_id,
               to_jsonb(t)::text AS row_data
        FROM public.transactions AS t
        WHERE transaction_id ~ '^PS-[0-9]+$'
        ORDER BY transaction_id
        """
    )

    accounts = await conn.fetch(
        """
        SELECT account_id,
               to_jsonb(a)::text AS row_data
        FROM public.accounts AS a
        WHERE account_id IN (
            SELECT sender_id
            FROM public.transactions
            WHERE transaction_id ~ '^PS-[0-9]+$'

            UNION

            SELECT receiver_id
            FROM public.transactions
            WHERE transaction_id ~ '^PS-[0-9]+$'
        )
        ORDER BY account_id
        """
    )

    return transactions, accounts


async def verify_totals(conn):

    queries = {
        "transactions": """
            SELECT COUNT(*)
            FROM public.transactions
            WHERE transaction_id LIKE 'BATCH-PS-%'
        """,
        "accounts": """
            SELECT COUNT(*)
            FROM public.accounts
            WHERE account_id LIKE 'BATCH-PS-%'
        """,
        "receipts": """
            SELECT COUNT(*)
            FROM nexus_payment.payment_receipts
            WHERE transaction_id LIKE 'BATCH-PS-%'
        """,
        "ledger_entries": """
            SELECT COUNT(*)
            FROM public.ledger_entries
            WHERE transaction_id LIKE 'BATCH-PS-%'
        """,
    }

    expected = {
        "transactions": 500,
        "accounts": 1000,
        "receipts": 464,
        "ledger_entries": 881,
    }

    for name, query in queries.items():

        actual = await conn.fetchval(query)

        require(
            actual == expected[name],
            f"{name}: unexpected total {actual}"
        )

        print(f"{name}: {actual} PASSED")


async def main(check_only):

    database = os.environ["LOADER_DB_NAME"]

    require(
        database == SANDBOX,
        "SECURITY ERROR: unauthorized database"
    )

    conn = await asyncpg.connect(
        host="sandbox-db",
        port=5432,
        database=database,
        user="sandbox_admin",
        password=os.environ["SANDBOX_PASSWORD"],
    )

    try:

        async with conn.transaction(
            isolation="serializable",
            readonly=check_only,
        ):

            require(
                await conn.fetchval(
                    "SELECT current_database()"
                ) == SANDBOX,
                "Unexpected database"
            )

            require(
                await conn.fetchval(
                    "SELECT session_user"
                ) == "sandbox_admin",
                "Unexpected database user"
            )

            if not check_only:

                await conn.execute(
                    "SELECT pg_advisory_xact_lock(620261211)"
                )

            print(f"Sandbox: {database}")

            await check_schema(conn)

            sources = await conn.fetch(
                """
                SELECT *
                FROM public.transactions
                WHERE transaction_id ~ '^PS-[0-9]+$'
                ORDER BY transaction_id
                """
            )

            counts = Counter(
                row["simulation_scenario"]
                for row in sources
            )

            require(
                len(sources) == 500
                and dict(counts) == EXPECTED,
                "Unexpected source distribution"
            )

            print("SOURCE DATA: 500 PASSED")
            print("Source scenarios:", dict(counts))

            cases = []
            uncertain_index = 0

            for source in sources:

                amount = source["amount"]

                require(
                    amount is not None
                    and amount.is_finite()
                    and ZERO < amount < MAX_AMOUNT
                    and amount == amount.quantize(
                        Decimal("0.01")
                    ),
                    f"Invalid amount: {source['transaction_id']}"
                )

                uncertain_paid = False

                if source["simulation_scenario"] == "UNCERTAIN":

                    uncertain_paid = (
                        uncertain_index % 2 == 0
                    )

                    uncertain_index += 1

                cases.append(
                    make_case(
                        source,
                        uncertain_paid,
                    )
                )

            print("AUGMENTED METADATA: 500/500 PASSED")

            batch_count = await conn.fetchval(
                """
                SELECT COUNT(*)
                FROM public.transactions
                WHERE transaction_id LIKE 'BATCH-%'
                """
            )

            account_count = await conn.fetchval(
                """
                SELECT COUNT(*)
                FROM public.accounts
                WHERE account_id LIKE 'BATCH-%'
                """
            )

            print("Existing batch:", batch_count)
            print("Existing batch accounts:", account_count)

            if check_only:

                if batch_count == 0 and account_count == 0:

                    print("PREFLIGHT VALIDATION: PASSED")
                    print("NO DATA WRITTEN")
                    return

                require(
                    batch_count == 500
                    and account_count == 1000,
                    "Incomplete existing batch"
                )

                for case in cases:

                    await verify_case(conn, case)

                await verify_totals(conn)

                print("FINANCIAL VALIDATION: 500/500 PASSED")
                print("METADATA VALIDATION: 500/500 PASSED")
                print("NO DATA MODIFIED")
                return

            require(
                batch_count == 0 and account_count == 0,
                "Batch already exists. No data overwritten."
            )

            original_before = await original_snapshot(conn)

            results = Counter()

            for index, case in enumerate(
                cases,
                start=1,
            ):

                await simulate_case(conn, case)

                results[case["label"]] += 1

                if index % 50 == 0:

                    print(f"Validated {index}/500")

            original_after = await original_snapshot(conn)

            require(
                original_before == original_after,
                "Original PaySim data changed"
            )

            require(
                dict(results) == {
                    "COMPLETED": 407,
                    "LEDGER_PENDING": 47,
                    "PAYMENT_FAILED": 27,
                    "UNCERTAIN_PAID": 10,
                    "UNCERTAIN_NOT_PAID": 9,
                },
                "Unexpected simulation distribution"
            )

            await verify_totals(conn)

        # Success is reported only after commit.

        print("\n=== FINAL SIMULATION RESULTS ===")

        for label, count in sorted(results.items()):

            print(f"{label}: {count}")

        print("Original transactions: 500 preserved")
        print("Augmented metadata: 500/500 PASSED")
        print("Financial validation: 500/500 PASSED")
        print("Duplicate prevention: 500/500 PASSED")
        print("Insufficient balance: 27/27 PASSED")
        print("Original data integrity: PASSED")
        print("BATCH SIMULATION: COMMITTED")

    finally:

        await conn.close()


if __name__ == "__main__":

    parser = argparse.ArgumentParser()

    parser.add_argument(
        "--check-only",
        action="store_true",
        help="Read-only validation",
    )

    args = parser.parse_args()

    asyncio.run(main(args.check_only))
