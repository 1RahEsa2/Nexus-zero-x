import asyncio
import csv
import os
import sys
from pathlib import Path
from decimal import Decimal
from datetime import datetime

import asyncpg

# Ensure the src package is importable when running this script directly.
_SRC_PATH = Path(__file__).resolve().parents[1] / "src"
if str(_SRC_PATH) not in sys.path:
    sys.path.insert(0, str(_SRC_PATH))

from nexus_zero_x.common.enums import (
    TransactionScenario,
    TransactionStatus,
)

ROOT = Path(__file__).resolve().parents[1]
CSV_FILE = ROOT / "data" / "processed" / "paysim_augmented.csv"
ENV_FILE = ROOT / ".env"

STATUS_MAP = {
    TransactionScenario.COMPLETED.value: TransactionStatus.COMPLETED.value,
    TransactionScenario.PAYMENT_FAILED.value: TransactionStatus.FAILED.value,
    TransactionScenario.LEDGER_PENDING.value: TransactionStatus.PROCESSING.value,
    TransactionScenario.UNCERTAIN.value: TransactionStatus.UNCERTAIN.value,
}

def load_env():
    """Load local environment variables when the .env file exists.

    Docker Compose injects variables through env_file, so reading
    the physical .env file is optional inside containers.
    """
    if not ENV_FILE.exists():
        return

    for line in ENV_FILE.read_text(encoding="utf-8").splitlines():
        line = line.strip()

        if not line or line.startswith("#") or "=" not in line:
            continue

        key, value = line.split("=", 1)
        os.environ.setdefault(
            key.strip(),
            value.strip().strip('"').strip("'")
        )
        
def to_bool(value):
    return str(value).strip().lower() in ("true", "1", "yes")


def to_decimal(value):
    return Decimal(value) if value else None


async def main():
    load_env()

    connection = await asyncpg.connect(
        host=os.getenv("MAIN_DB_HOST", "main_db"),
        port=int(os.getenv("MAIN_DB_PORT", "5432")),
        database=os.environ["MAIN_DB_NAME"],
        user=os.environ["MAIN_DB_USER"],
        password=os.environ["MAIN_DB_PASSWORD"],
    )

    try:
        with CSV_FILE.open("r", encoding="utf-8", newline="") as file:
            rows = list(csv.DictReader(file))

        # Collect unique accounts.
        accounts = set()

        for row in rows:
            accounts.add(row["nameOrig"])
            accounts.add(row["nameDest"])

        # Insert accounts with placeholder balances.
        await connection.executemany(
            """
            INSERT INTO accounts (account_id, balance)
            VALUES ($1, 0)
            ON CONFLICT (account_id) DO NOTHING
            """,
            [(account,) for account in accounts],
        )

        transactions = []

        for row in rows:
            timestamp = datetime.fromisoformat(
                row["simulation_timestamp"].replace("Z", "+00:00")
            )

            transactions.append((
                row["transaction_id"],
                row["nameOrig"],
                row["nameDest"],
                Decimal(row["amount"]),
                STATUS_MAP[row["transaction_state"]],
                int(row["step"]),
                row["type"],
                to_decimal(row["oldbalanceOrg"]),
                to_decimal(row["newbalanceOrig"]),
                to_decimal(row["oldbalanceDest"]),
                to_decimal(row["newbalanceDest"]),
                to_bool(row["isFraud"]),
                row["transaction_state"],
                row["idempotency_key"],
                row["correlation_id"],
                row["payment_service_status"],
                row["ledger_service_status"],
                row["payment_service_node"],
                row["ledger_service_node"],
                int(row["retry_count"]),
                to_bool(row["failure_injected"]),
                row["failure_type"] or None,
                row["duplicate_of"] or None,
                to_bool(row["recovery_required"]),
                to_bool(row["is_synthetic"]),
                to_bool(row["is_generated_transaction"]),
                timestamp,
            ))

        # Insert transactions atomically.
        async with connection.transaction():
            await connection.executemany(
                """
                INSERT INTO transactions (
                    transaction_id, sender_id, receiver_id, amount, status,
                    paysim_step, paysim_type,
                    old_balance_orig, new_balance_orig,
                    old_balance_dest, new_balance_dest, is_fraud,
                    simulation_scenario, idempotency_key, correlation_id,
                    payment_service_status, ledger_service_status,
                    payment_service_node, ledger_service_node,
                    retry_count, failure_injected, failure_type,
                    duplicate_of, recovery_required, is_synthetic,
                    is_generated_transaction, simulation_timestamp
                )
                VALUES (
                    $1, $2, $3, $4, $5, $6, $7, $8, $9,
                    $10, $11, $12, $13, $14, $15, $16, $17,
                    $18, $19, $20, $21, $22, $23, $24, $25,
                    $26, $27
                )
                ON CONFLICT (transaction_id) DO NOTHING
                """,
                transactions,
            )

        account_count = await connection.fetchval(
            "SELECT COUNT(*) FROM accounts"
        )
        transaction_count = await connection.fetchval(
            "SELECT COUNT(*) FROM transactions"
        )

        print("Data loading completed.")
        print(f"CSV rows: {len(rows)}")
        print(f"Unique accounts in CSV: {len(accounts)}")
        print(f"Database accounts: {account_count}")
        print(f"Database transactions: {transaction_count}")

    finally:
        await connection.close()


if __name__ == "__main__":
    asyncio.run(main())