
"""LangGraph nodes for transaction investigation, classification, and recovery."""

from langchain_core.messages import HumanMessage, SystemMessage

from nexus_zero_x.agent.llm import get_llm
from nexus_zero_x.agent.tools import INVESTIGATION_TOOLS
from nexus_zero_x.agent.repository import (
    fetch_investigation_data,
    fetch_ledger_and_recovery_data,
)
from nexus_zero_x.agent.state import (
    ClassificationResult,
    RecoveryAgentState,
    RecoveryProposal,
)
from nexus_zero_x.common.enums import (
    AgentMessage,
    ClassificationType,
    LedgerStatus,
    PaymentStatus,
    RecoveryAction,
    TransactionStatus,
)
from nexus_zero_x.agent.prompts import (
    INVESTIGATION_SYSTEM_PROMPT,
)


async def investigate_transaction(
    state: RecoveryAgentState,
) -> dict:
    """Retrieve transaction information and its audit history."""

    transaction_id = state.get("transaction_id")

    if not transaction_id:
        return {
            "errors": [AgentMessage.MISSING_TRANSACTION_ID.value]
        }

    transaction, audit_events = await fetch_investigation_data(
        transaction_id
    )

    if transaction is None:
        message = AgentMessage.TRANSACTION_NOT_FOUND.value.format(
            transaction_id=transaction_id
        )

        return {"errors": [message]}

    entries, records = await fetch_ledger_and_recovery_data(
        transaction_id
    )

    expected = {
        (transaction.sender_id, "DEBIT", transaction.amount),
        (transaction.receiver_id, "CREDIT", transaction.amount),
    }

    actual = {
        (row["account_id"], row["entry_type"], row["amount"])
        for row in entries
    }

    return {
        "posted_pair": (
            len(entries) == 2
            and expected == actual
            and not any(
                row["status"] == "APPLIED"
                for row in records
            )
        ),
        "transaction": transaction,
        "correlation_id": transaction.correlation_id,
        "audit_events": audit_events,
    }


def classify_transaction(state: RecoveryAgentState) -> dict:
    """Classify a transaction using deterministic status combinations."""

    transaction = state.get("transaction")

    if transaction is None:
        return {}

    payment = transaction.payment_service_status
    ledger = transaction.ledger_service_status
    status = transaction.status

    if (
        payment == PaymentStatus.SUCCEEDED
        and ledger == LedgerStatus.POSTED
        and status == TransactionStatus.COMPLETED
    ):
        result = ClassificationResult(
            classification=ClassificationType.HEALTHY,
            recovery_required=False,
            reason=AgentMessage.HEALTHY_TRANSACTION.value,
        )

    elif (
        payment == PaymentStatus.FAILED
        and ledger == LedgerStatus.NOT_CREATED
        and status == TransactionStatus.FAILED
    ):
        result = ClassificationResult(
            classification=ClassificationType.PAYMENT_FAILURE,
            recovery_required=False,
            reason=AgentMessage.PAYMENT_FAILED.value,
        )

    elif (
        payment == PaymentStatus.SUCCEEDED
        and ledger == LedgerStatus.PENDING
        and status == TransactionStatus.PROCESSING
    ):
        result = ClassificationResult(
            classification=ClassificationType.LEDGER_FAILURE,
            recovery_required=True,
            reason=AgentMessage.LEDGER_POSTING_PENDING.value,
        )

    elif (
        payment == PaymentStatus.UNKNOWN
        and ledger == LedgerStatus.UNKNOWN
        and status == TransactionStatus.UNCERTAIN
    ):
        result = ClassificationResult(
            classification=ClassificationType.UNCERTAIN,
            recovery_required=True,
            reason=AgentMessage.PAYMENT_OUTCOME_UNKNOWN.value,
        )

    else:
        result = ClassificationResult(
            classification=ClassificationType.INCONSISTENT,
            recovery_required=True,
            reason=AgentMessage.INCONSISTENT_TRANSACTION.value,
        )

    return {"classification": result}


def propose_recovery(state: RecoveryAgentState) -> dict:
    """Generate a recovery proposal without executing any operation."""

    tx = state.get("transaction")

    if (
        tx
        and tx.status == TransactionStatus.PROCESSING
        and state.get("posted_pair")
    ):
        return {
            "recovery_proposal": RecoveryProposal(
                action=RecoveryAction.MARK_COMPLETED,
                reason=(
                    "Exact debit and credit already posted. "
                    "Only the transaction status needs repair."
                ),
                requires_human_approval=True,
            )
        }

    classification = state.get("classification")

    if classification is None:
        return {
            "errors": [
                AgentMessage.MISSING_CLASSIFICATION.value
            ]
        }

    proposal_mapping = {
        ClassificationType.HEALTHY: (
            RecoveryAction.NO_ACTION,
            AgentMessage.HEALTHY_TRANSACTION.value,
            False,
        ),
        ClassificationType.PAYMENT_FAILURE: (
            RecoveryAction.NO_ACTION,
            AgentMessage.PAYMENT_FAILED.value,
            False,
        ),
        ClassificationType.LEDGER_FAILURE: (
            RecoveryAction.POST_LEDGER_ENTRY,
            AgentMessage.LEDGER_POSTING_PENDING.value,
            True,
        ),
        ClassificationType.UNCERTAIN: (
            RecoveryAction.VERIFY_PAYMENT_STATUS,
            AgentMessage.PAYMENT_OUTCOME_UNKNOWN.value,
            True,
        ),
        ClassificationType.INCONSISTENT: (
            RecoveryAction.MANUAL_REVIEW,
            AgentMessage.INCONSISTENT_TRANSACTION.value,
            True,
        ),
        ClassificationType.UNKNOWN: (
            RecoveryAction.MANUAL_REVIEW,
            AgentMessage.UNKNOWN_CLASSIFICATION.value,
            True,
        ),
    }

    action, reason, requires_approval = proposal_mapping[
        classification.classification
    ]

    proposal = RecoveryProposal(
        action=action,
        reason=reason,
        requires_human_approval=requires_approval,
    )

    return {"recovery_proposal": proposal}


async def reason_about_incident(state: RecoveryAgentState) -> dict:
    """Let the LLM investigate incidents and request secure recovery."""

    llm = get_llm().bind_tools(INVESTIGATION_TOOLS)

    system_message = SystemMessage(
        content=INVESTIGATION_SYSTEM_PROMPT
    )

    messages = state.get("messages", [])

    response = await llm.ainvoke(
        [system_message, *messages]
    )

    return {
        "messages": [response],
        "agent_iterations": state.get("agent_iterations", 0) + 1,
    }
