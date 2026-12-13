"""Investigation and secure recovery request tools."""

import json
from nexus_zero_x.core.config import (
    settings,
    RECOVERY_REQUEST_URL,
    RECOVERY_REQUEST_TIMEOUT,
)
import httpx

from typing import Annotated, Literal

from langchain_core.tools import tool
from langgraph.prebuilt import InjectedState

from nexus_zero_x.agent.repository import (
    fetch_investigation_data,
    fetch_ledger_and_recovery_data,
    fetch_payment_receipt,
)

from nexus_zero_x.agent.sentry_client import (
    fetch_service_errors,
)
from nexus_zero_x.agent.slack_client import (
    fetch_human_approval,
)


@tool("investigate_transaction")
async def investigate_transaction_tool(
    transaction_id: Annotated[
        str, InjectedState("transaction_id")
    ],
) -> str:
    """Retrieve the transaction and its audit history.

    Always investigates the transaction associated with
    the current incident.

    The transaction ID is injected from the graph state.
    """

    transaction, audit_events = await fetch_investigation_data(
        transaction_id
    )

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
    transaction_id: Annotated[
        str, InjectedState("transaction_id")
    ],
) -> str:
    """Inspect actual financial evidence and recovery history.

    Retrieve the payment receipt, existing ledger entries,
    and previous recovery attempts.

    Compare the receipt and ledger accounts and amounts
    against the transaction details.

    A missing receipt does not prove that payment failed.
    Conflicting or insufficient evidence requires review.
    """

    ledger_entries, recovery_records = (
        await fetch_ledger_and_recovery_data(transaction_id)
    )

    payment_receipt = await fetch_payment_receipt(
        transaction_id
    )

    return json.dumps(
        {
            "transaction_id": transaction_id,

            "payment_receipt": payment_receipt,

            "payment_receipt_found": (
                payment_receipt is not None
            ),

            "ledger_entries": ledger_entries,

            "recovery_records": recovery_records,
        },
        default=str,
    )


@tool("request_recovery")
async def request_recovery_tool(
    transaction_id: Annotated[
        str, InjectedState("transaction_id")
    ],

    action: Literal[
        "MARK_COMPLETED",
        "RESTORE_MISSING_LEDGER"
    ],

) -> str:
    """Request secure recovery for the current incident.

    Use only after investigating the transaction and
    inspecting its financial evidence.

    MARK_COMPLETED:
    The transaction is PROCESSING, payment succeeded,
    ledger status is POSTED, and both exact ledger
    entries already exist.

    RESTORE_MISSING_LEDGER:
    The transaction is PROCESSING, payment succeeded,
    ledger status is PENDING, a matching payment receipt
    exists, and one or both expected ledger entries
    are missing.

    Existing ledger entries must match the transaction.
    Reject conflicting or duplicate entries.

    Only synthetic transactions are eligible.

    Do not request recovery for uncertain or failed
    payments or transactions with insufficient evidence.

    This tool requests recovery only.

    Independent cybersecurity validation and human approval
    are mandatory before execution.
    """

    api_key = settings.recovery_request_api_key

    if not api_key:
        return json.dumps({
            "status": "FAILED",
            "reason": "Recovery request API not configured",
        })

    if action not in (
        "MARK_COMPLETED",
        "RESTORE_MISSING_LEDGER"
    ):
        return json.dumps({
            "status": "REJECTED",
            "reason": "Unsupported recovery action",
        })

    try:

        async with httpx.AsyncClient(
            timeout=RECOVERY_REQUEST_TIMEOUT,
            trust_env=False,
            follow_redirects=False,
        ) as client:

            response = await client.post(
                RECOVERY_REQUEST_URL,

                headers={
                    "X-API-Key": api_key,
                },

                json={
                    "transaction_id": transaction_id,
                    "action": action,
                },
            )

        if response.status_code != 200:
            return json.dumps({
                "status": "REJECTED",
                "http_status": response.status_code,
                "reason": "Recovery request was not accepted",
            })

        result = response.json()

        if not isinstance(result, dict):
            return json.dumps({
                "status": "UNKNOWN",
                "reason": "Invalid recovery request response",
            })

        if (
            action == "RESTORE_MISSING_LEDGER"
            and result.get("action") != action
        ):
            return json.dumps({
                "status": "UNKNOWN",
                "reason": "Recovery action not confirmed",
            })

        return json.dumps(result)

    except (httpx.HTTPError, ValueError):
        return json.dumps({
            "status": "UNKNOWN",
            "reason": "Recovery request result unavailable",
        })


@tool("inspect_service_errors")
async def inspect_service_errors_tool(
    service_name: Literal[
        "payment",
        "ledger",
        "secure-recovery"
    ],
) -> str:
    """Retrieve recent operational errors from Sentry.

    Use when investigating possible service failures.
    Results are supplementary operational evidence,
    not proof of a transaction's financial outcome.
    """

    result = await fetch_service_errors(service_name)

    return json.dumps(result)


@tool("inspect_human_approval")
async def inspect_human_approval_tool(
    transaction_id: Annotated[
        str, InjectedState("transaction_id")
    ],
) -> str:
    """Inspect the current transaction's human approval status
    through the external Slack/n8n API.

    This is a read-only operation.
    It does not submit, grant, or execute recovery approval.

    Returns immediately without waiting for a human decision.
    """

    result = await fetch_human_approval(transaction_id)

    return json.dumps(result)

# Shared tool collection
INVESTIGATION_TOOLS = [
    investigate_transaction_tool,
    inspect_ledger_and_recovery_tool,
    request_recovery_tool,
    inspect_service_errors_tool,
    inspect_human_approval_tool,
]
