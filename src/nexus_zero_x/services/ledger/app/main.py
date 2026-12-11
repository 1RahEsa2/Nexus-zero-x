import os
import secrets
import psycopg

from contextlib import contextmanager
from psycopg.rows import dict_row
from fastapi import FastAPI, HTTPException, Header, Depends

app = FastAPI(title="NEXUS ZERO X Ledger Service")


# API access protection
def require_api_key(
    api_key: str = Header(default="", alias="X-API-Key")
):
    expected = os.environ.get("LEDGER_API_KEY")

    if not expected:
        raise HTTPException(503, "Service not configured")

    if not secrets.compare_digest(
        api_key.encode(), expected.encode()
    ):
        raise HTTPException(401, "Unauthorized")


# Read-only database connection
@contextmanager
def get_connection():

    with psycopg.connect(
        host="postgres",
        dbname="nexus_final_live",
        user="nexus_observer",
        password=os.environ["OBSERVER_PASSWORD"],
        row_factory=dict_row
    ) as conn:

        conn.execute(
            "SET TRANSACTION ISOLATION LEVEL "
            "REPEATABLE READ, READ ONLY"
        )

        yield conn


# Service health
@app.get("/health")
def health():
    return {
        "status": "running",
        "service": "ledger"
    }


# Database health
@app.get("/db-health")
def db_health(auth=Depends(require_api_key)):

    with get_connection() as conn:
        result = conn.execute(
            "SELECT 1 AS result"
        ).fetchone()

    return {
        "database": "connected",
        "result": result["result"],
        "access": "read-only"
    }


# Get uncertain transactions
@app.get("/transactions/uncertain")
def uncertain_transactions(auth=Depends(require_api_key)):

    with get_connection() as conn:

        rows = conn.execute("""
            SELECT transaction_id,
                   sender_id,
                   receiver_id,
                   amount::text AS amount,
                   status,
                   created_at,
                   updated_at
            FROM transactions
            WHERE status = 'UNCERTAIN'
            ORDER BY created_at
            LIMIT 100
        """).fetchall()

    return {
        "count": len(rows),
        "transactions": rows
    }


# Read and verify transaction ledger
@app.get("/ledger/{tx_id}")
def get_ledger(
    tx_id: str,
    auth=Depends(require_api_key)
):

    with get_connection() as conn:

        transaction = conn.execute("""
            SELECT transaction_id,
                   sender_id,
                   receiver_id,
                   amount::text AS amount,
                   status
            FROM transactions
            WHERE transaction_id = %s
        """, (tx_id,)).fetchone()

        if transaction is None:
            raise HTTPException(404, "Transaction not found")

        entries = conn.execute("""
            SELECT entry_id,
                   transaction_id,
                   account_id,
                   entry_type,
                   amount::text AS amount,
                   created_at
            FROM ledger_entries
            WHERE transaction_id = %s
            ORDER BY entry_id
        """, (tx_id,)).fetchall()

    expected = {
        (
            transaction["sender_id"],
            "DEBIT",
            transaction["amount"]
        ),
        (
            transaction["receiver_id"],
            "CREDIT",
            transaction["amount"]
        )
    }

    actual = {
        (
            entry["account_id"],
            entry["entry_type"],
            entry["amount"]
        )
        for entry in entries
    }

    ledger_matches = (
        len(entries) == 2 and actual == expected
    )

    return {
        "transaction": transaction,
        "ledger_entries": entries,
        "ledger_matches": ledger_matches
    }
