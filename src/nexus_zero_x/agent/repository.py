
"""Read-only database queries used by the recovery agent."""

from sqlalchemy import text

from nexus_zero_x.agent.database import get_main_engine
from nexus_zero_x.agent.state import AuditEvent, TransactionSnapshot


async def fetch_investigation_data(
    transaction_id: str,
) -> tuple[TransactionSnapshot | None, list[AuditEvent]]:
    """Fetch a complete transaction snapshot and its audit history."""

    query = text("""
        SELECT
            transaction_id,
            sender_id,
            receiver_id,
            amount,
            status,

            -- Original PaySim fields
            paysim_step,
            paysim_type,
            old_balance_orig,
            new_balance_orig,
            old_balance_dest,
            new_balance_dest,
            is_fraud,

            -- Payment and Ledger fields
            payment_service_status,
            ledger_service_status,

            -- Idempotency and tracing
            idempotency_key,
            correlation_id,

            -- Operational metadata
            simulation_scenario,
            payment_service_node,
            ledger_service_node,
            retry_count,
            failure_injected,
            failure_type,
            duplicate_of,
            recovery_required,
            is_synthetic,
            is_generated_transaction,

            -- Timestamps
            simulation_timestamp,
            created_at,
            updated_at

        FROM transactions
        WHERE transaction_id = :transaction_id
    """)

    audit_query = text("""
        SELECT
            log_id,
            transaction_id,
            service_name,
            event_type,
            severity,
            actor,
            message,
            details,
            created_at
        FROM audit_logs
        WHERE transaction_id = :transaction_id
        ORDER BY created_at ASC
    """)

    engine = get_main_engine()

    async with engine.connect() as connection:
        async with connection.begin():
            await connection.execute(
                text("SET TRANSACTION READ ONLY")
            )

            transaction_result = await connection.execute(
                query,
                {"transaction_id": transaction_id},
            )

            transaction_row = (
                transaction_result.mappings().one_or_none()
            )

            if transaction_row is None:
                return None, []

            audit_result = await connection.execute(
                audit_query,
                {"transaction_id": transaction_id},
            )

            transaction = TransactionSnapshot.model_validate(
                dict(transaction_row)
            )

            audit_events = [
                AuditEvent.model_validate(dict(row))
                for row in audit_result.mappings()
            ]

    return transaction, audit_events


async def fetch_ledger_and_recovery_data(
    transaction_id: str,
) -> tuple[list[dict], list[dict]]:
    """Fetch ledger entries and previous recovery attempts."""

    ledger_query = text("""
        SELECT
            entry_id,
            transaction_id,
            account_id,
            entry_type,
            amount,
            created_at
        FROM ledger_entries
        WHERE transaction_id = :transaction_id
        ORDER BY created_at ASC
    """)

    recovery_query = text("""
        SELECT
            recovery_id,
            transaction_id,
            proposed_action,
            reason,
            sandbox_result,
            status,
            created_at,
            applied_at
        FROM recovery_records
        WHERE transaction_id = :transaction_id
        ORDER BY created_at DESC
    """)

    engine = get_main_engine()

    async with engine.connect() as connection:
        async with connection.begin():
            await connection.execute(
                text("SET TRANSACTION READ ONLY")
            )

            params = {
                "transaction_id": transaction_id
            }

            ledger_result = await connection.execute(
                ledger_query, params
            )

            recovery_result = await connection.execute(
                recovery_query, params
            )

            ledger_entries = [
                dict(row)
                for row in ledger_result.mappings()
            ]

            recovery_records = [
                dict(row)
                for row in recovery_result.mappings()
            ]

    return ledger_entries, recovery_records


async def fetch_payment_receipt(
    transaction_id: str,
) -> dict | None:
    """Retrieve actual payment execution evidence."""

    receipt_query = text("""
        SELECT
            transaction_id,
            sender_id,
            receiver_id,
            amount,
            executed_at
        FROM nexus_payment.payment_receipts
        WHERE transaction_id = :transaction_id
    """)

    engine = get_main_engine()

    async with engine.connect() as connection:
        async with connection.begin():

            await connection.execute(
                text("SET TRANSACTION READ ONLY")
            )

            result = await connection.execute(
                receipt_query,
                {"transaction_id": transaction_id},
            )

            receipt = result.mappings().one_or_none()

            if receipt is None:
                return None

            return dict(receipt)
