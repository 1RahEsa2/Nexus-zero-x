
"""Read-only investigation tools available to the recovery agent."""

import json
from typing import Annotated

from langchain_core.tools import tool
from langgraph.prebuilt import InjectedState

from nexus_zero_x.agent.repository import (
    fetch_investigation_data,
    fetch_ledger_and_recovery_data,
)


@tool("investigate_transaction")
async def investigate_transaction_tool(
    transaction_id: Annotated[str, InjectedState("transaction_id")],
) -> str:
    """Retrieve the transaction and its audit history.

    Always investigates the transaction associated with the current incident.
    The transaction ID is injected from the graph state.
    """
    transaction, audit_events = await fetch_investigation_data(transaction_id)

    if transaction is None:
        return json.dumps({
            "found": False,
            "transaction_id": transaction_id,
            "audit_events": [],
        })

    return json.dumps({
        "found": True,
        "transaction": transaction.model_dump(mode="json"),
        "audit_events": [
            event.model_dump(mode="json")
            for event in audit_events
        ],
    })


@tool("inspect_ledger_and_recovery")
async def inspect_ledger_and_recovery_tool(
    transaction_id: Annotated[str, InjectedState("transaction_id")],
) -> str:
    """Inspect actual ledger entries and previous recovery attempts.

    Use this tool to verify whether ledger entries already exist
    and whether previous recovery attempts were recorded.
    """

    ledger_entries, recovery_records = (
        await fetch_ledger_and_recovery_data(transaction_id)
    )

    return json.dumps(
        {
            "transaction_id": transaction_id,
            "ledger_entries": ledger_entries,
            "recovery_records": recovery_records,
        },
        default=str,
    )


# Shared tool collection
INVESTIGATION_TOOLS = [
    investigate_transaction_tool,
    inspect_ledger_and_recovery_tool,
]
