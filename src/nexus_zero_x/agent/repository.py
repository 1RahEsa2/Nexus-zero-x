"""Read-only database queries used by the recovery agent."""

from sqlalchemy import text

from nexus_zero_x.agent.database import get_main_engine
from nexus_zero_x.agent.state import AuditEvent, TransactionSnapshot


async def fetch_investigation_data(
    transaction_id: str,
) -> tuple[TransactionSnapshot | None, list[AuditEvent]]:
    """Fetch a transaction and its audit history in one read-only transaction.

    Returns:
        A tuple containing the transaction snapshot, if found, and audit events.
    """
    engine = get_main_engine()

    async with engine.connect() as connection:
        async with connection.begin():
            # Prevent accidental writes during investigation.
            await connection.execute(text("SET TRANSACTION READ ONLY"))

            transaction_result = await connection.execute(
                text("""
                    SELECT
                        transaction_id,
                        sender_id,
                        receiver_id,
                        amount,
                        status,
                        correlation_id,
                        simulation_scenario,
                        payment_service_status,
                        ledger_service_status,
                        retry_count,
                        failure_injected,
                        failure_type,
                        recovery_required
                    FROM transactions
                    WHERE transaction_id = :transaction_id
                """),
                {"transaction_id": transaction_id},
            )

            transaction_row = transaction_result.mappings().one_or_none()

            if transaction_row is None:
                return None, []

            transaction = TransactionSnapshot.model_validate(
                dict(transaction_row)
            )

            audit_result = await connection.execute(
                text("""
                    SELECT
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
                """),
                {"transaction_id": transaction_id},
            )

            audit_events = [
                AuditEvent.model_validate(dict(row))
                for row in audit_result.mappings().all()
            ]

    return transaction, audit_events