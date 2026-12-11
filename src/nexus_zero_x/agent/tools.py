"""Investigation and secure recovery request tools."""

import json
import os
import httpx

from typing import Annotated, Literal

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


@tool("request_recovery")
async def request_recovery_tool(
    transaction_id: Annotated[str, InjectedState("transaction_id")],
    action: Literal["MARK_COMPLETED"],
) -> str:
    """Request secure recovery for the current incident.

    Use only after investigating the transaction and
    verifying both ledger entries.

    MARK_COMPLETED is supported when payment succeeded,
    both ledger entries are correct, and only the final
    transaction status is missing.

    This tool requests recovery only.
    Independent security validation and human approval
    are mandatory before execution.
    """

    api_key = os.getenv("RECOVERY_REQUEST_API_KEY")

    if not api_key:
        return json.dumps({
            "status": "FAILED",
            "reason": "Recovery request API not configured",
        })

    if action != "MARK_COMPLETED":
        return json.dumps({
            "status": "REJECTED",
            "reason": "Unsupported recovery action",
        })

    try:
        async with httpx.AsyncClient(
            timeout=15,
            trust_env=False,
            follow_redirects=False,
        ) as client:

            response = await client.post(
                "http://secure-recovery-service:8000/recovery/request",
                headers={
                    "X-API-Key": api_key,
                },
                json={
                    "transaction_id": transaction_id,
                },
            )

        if response.status_code != 200:
            return json.dumps({
                "status": "REJECTED",
                "http_status": response.status_code,
                "reason": "Recovery request was not accepted",
            })

        return json.dumps(response.json())

    except (httpx.HTTPError, ValueError):
        return json.dumps({
            "status": "UNKNOWN",
            "reason": "Recovery request result unavailable",
        })


# Shared tool collection
INVESTIGATION_TOOLS = [
    investigate_transaction_tool,
    inspect_ledger_and_recovery_tool,
    request_recovery_tool,
]