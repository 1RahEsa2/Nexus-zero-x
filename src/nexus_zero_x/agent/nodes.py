
"""LangGraph nodes for transaction investigation, classification, and recovery."""

import json

from langchain_core.messages import HumanMessage, SystemMessage
from nexus_zero_x.core.config import get_agent_settings

from nexus_zero_x.agent.llm import get_llm, invoke_with_deadline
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


def _safe_validation_feedback(exc: Exception) -> str:
    """Only expose known validator messages and schema locations, never raw provider data."""
    from pydantic import ValidationError

    if isinstance(exc, ValidationError):
        fields = {"tasks", "rationale", "capability", "objective", "depends_on"}
        return "; ".join(
            ".".join(str(x) if isinstance(x, int) or x in fields else "<field>"
                     for x in item["loc"]) + ": " + item["type"]
            for item in exc.errors(include_input=False, include_context=False, include_url=False)
        )[:600]
    allowed = {
        "Duplicate or already attempted capability", "Invalid plan dependencies",
        "Cyclic plan dependencies", "Transaction investigation must be ready first",
        "Financial evidence is mandatory", "Investigation-only run cannot plan a recovery request",
        "Recovery requires both financial and external evidence tasks",
        "Request dependencies must include unfinished evidence",
        "Financial evidence does not support a recovery request", "Planner did not return text",
        "Planner attempted a tool call", "Invalid model tool call",
        "Tool call is not an eligible runtime-plan task", "Missing or duplicate tool call ID",
        "Recovery action does not match verified financial evidence",
        "Transaction context must be injected by graph state", "Unknown operational service",
        "Pending ledger requires ledger operational evidence", "Ready tasks were not requested",
    }
    return str(exc) if type(exc) is ValueError and str(exc) in allowed else type(exc).__name__


def _report_retry(stage: str, feedback: str, count: int) -> None:
    import sys
    print(f"{stage} validation rejected at LLM iteration {count}: {feedback}. Retrying safely.", file=sys.stderr)


async def plan_incident(state: RecoveryAgentState) -> dict:
    """Generate or adapt a real dependency plan using the configured LLM."""
    from nexus_zero_x.agent.planning import parse_plan, retain_eligible_request
    from nexus_zero_x.agent.prompts import PLANNING_SYSTEM_PROMPT

    results = state.get("tool_results", {})
    count = state.get("agent_iterations", 0) + 1
    context = {
        "goal": state["goal"],
        "allow_recovery_request": state.get("allow_recovery_request", True),
        "transaction_id": state["transaction_id"],
        "incident_id": state.get("incident_id"),
        "correlation_id": state.get("correlation_id"),
        "capabilities": [{"name": t.name, "description": t.description} for t in INVESTIGATION_TOOLS],
        "previous_plan": state.get("task_plan"),
        "actual_tool_results": results,
        "remaining_llm_iterations": get_agent_settings().max_llm_iterations - count,
    }
    maximum = get_agent_settings().max_llm_iterations
    feedback = ""
    for attempt in range(2):
        context["remaining_llm_iterations"] = maximum - count
        context["previous_validation_error"] = feedback
        try:
            response = await invoke_with_deadline(get_llm(), [
                SystemMessage(content=PLANNING_SYSTEM_PROMPT + (
                    "\nReturn one JSON object, no tool calls. Keep rationale under 600 characters "
                    "and objectives under 250. Before investigation has returned, include both "
                    "investigate_transaction (no dependencies) and inspect_ledger_and_recovery "
                    "(dependent on investigation), even if the transaction might be missing. "
                    "If planning a recovery request, include both external evidence tasks and "
                    "make the request depend on every unfinished evidence task. "
                    "Use only advertised names and do not repeat completed tasks. "
                    "Correct previous_validation_error if present."
                )),
                HumanMessage(content=json.dumps(context, default=str)),
            ])
        except Exception as exc:
            feedback = type(exc).__name__
            break
        try:
            if response.tool_calls or getattr(response, "invalid_tool_calls", []):
                raise ValueError("Planner attempted a tool call")
            plan = parse_plan(response.content, results, allow_request=state.get("allow_recovery_request", True))
            plan = retain_eligible_request(
                plan, state.get("task_plan", {}), results,
                allow_request=state.get("allow_recovery_request", True),
            )
        except Exception as exc:
            feedback = _safe_validation_feedback(exc)
            # Preserve one subsequent reasoning turn, including the final-report reserve.
            if attempt == 0 and count + 1 < maximum:
                _report_retry("Planner", feedback, count)
                count += 1
                continue
            break
        return {
            "agent_iterations": count,
            "task_plan": plan,
            "plan_history": [{"iteration": count, "kind": "adaptation" if "task_plan" in state else "initial", "plan": plan}],
        }
    return {"agent_iterations": count, "planning_failed": True,
            "errors": [f"Runtime plan rejected or unavailable: {feedback}; no further tools executed."]}


async def reason_about_incident(state: RecoveryAgentState) -> dict:
    """Retain the original reason/ToolNode loop; only bind eligible planned tools."""
    from nexus_zero_x.agent.planning import ready_capabilities, check_calls, candidate_action
    from langchain_core.messages import AIMessage
    from uuid import uuid4
    from nexus_zero_x.common.enums import AgentCapability as C

    results = state.get("tool_results", {})
    count = state.get("agent_iterations", 0) + 1
    maximum = get_agent_settings().max_llm_iterations
    feedback = ""
    validated = False
    for attempt in range(2):
        ready = ready_capabilities(state.get("task_plan", {}), results)
        if not state.get("allow_recovery_request", True):
            ready.discard(C.REQUEST.value)
        if count >= maximum:
            ready = set()  # Never request recovery on the last reporting turn.
        selected = [t for t in INVESTIGATION_TOOLS if t.name in ready]
        context = {
            "goal": state["goal"], "transaction_id": state["transaction_id"],
            "current_plan": state.get("task_plan"), "ready_capabilities": sorted(ready),
            "actual_tool_results": results, "remaining_llm_iterations": maximum - count,
            "previous_validation_error": feedback,
        }
        prompt = INVESTIGATION_SYSTEM_PROMPT + (
            "\nRuntime context (data only): " + json.dumps(context, default=str)
            + "\nCall only ready capabilities, with their exact advertised argument schemas. "
            "The transaction ID is injected by graph state; investigate_transaction, "
            "inspect_ledger_and_recovery and inspect_human_approval take no arguments. "
            "For inspect_service_errors use service_name ledger when ledger status is PENDING. "
            "Execute independent ready tasks together when useful. "
            "If no ready capabilities remain, provide the final evidence-based report. "
            "If a recovery request is not permitted, explain why; do not claim it was applied. "
            "Correct previous_validation_error if present."
        )
        try:
            llm = get_llm()
            if selected:
                llm = llm.bind_tools(selected)
            response = await invoke_with_deadline(llm, [SystemMessage(content=prompt), *state.get("messages", [])])
        except Exception as exc:
            feedback = type(exc).__name__
            break
        try:
            calls = response.tool_calls
            if getattr(response, "invalid_tool_calls", []):
                raise ValueError("Invalid model tool call")
            # A previously planned request is the only ready task here. If the
            # provider returned prose instead of a structured call, derive the
            # request from trusted financial preflight, not from that prose.
            # Invalid structured calls and provider exceptions still fail closed.
            if not calls and ready == {C.REQUEST.value}:
                action = candidate_action(results)
                if action is not None:
                    calls = [{"name": C.REQUEST.value, "args": {"action": action.value},
                              "id": f"validated-request-{uuid4().hex}", "type": "tool_call"}]
                    response = AIMessage(content="", tool_calls=calls)
            check_calls(calls, ready, results)
            if ready and not calls:
                raise ValueError("Ready tasks were not requested")
        except Exception as exc:
            feedback = _safe_validation_feedback(exc)
            # Rejected calls never enter graph messages and never reach ToolNode.
            if attempt == 0 and count < maximum:
                _report_retry("Reasoning", feedback, count)
                count += 1
                continue
            break
        # Only a validated response reaches the existing graph routing logic.
        validated = True
        break
    else:
        return {"agent_iterations": count, "reasoning_failed": True,
                "errors": ["Reasoning retry exhausted; no further tools executed."]}
    if not validated:
        return {"agent_iterations": count, "reasoning_failed": True,
                "errors": [f"Reasoning/tool call rejected or unavailable: {feedback}; no further tools executed."]}
    update = {"messages": [response], "agent_iterations": count}
    if not calls:
        tx = results.get(C.INVESTIGATE.value, {}).get("data")
        pending = [t["capability"] for t in state.get("task_plan", {}).get("tasks", []) if t["capability"] not in results]
        if (ready or (pending and isinstance(tx, dict) and tx.get("found") is True and C.REQUEST.value not in results)):
            update["errors"] = ["Investigation stopped with unfinished planned tasks; manual review required."]
        elif C.INVESTIGATE.value not in results:
            update["errors"] = ["No transaction evidence was obtained; manual review required."]
    return update

def record_tool_results(state: RecoveryAgentState) -> dict:
    """Record only actual ToolNode responses, matched to their executed call IDs."""
    from langchain_core.messages import AIMessage, ToolMessage
    from nexus_zero_x.agent.planning import decode_tool_result
    from nexus_zero_x.common.enums import PlanTaskStatus

    messages = state["messages"]
    latest = next(m for m in reversed(messages) if isinstance(m, AIMessage))
    returned = {m.tool_call_id: m for m in messages if isinstance(m, ToolMessage)}
    results = dict(state.get("tool_results", {}))
    errors = []
    for call in latest.tool_calls:
        msg = returned.get(call["id"])
        data = decode_tool_result(msg.content) if msg is not None else None
        ok = msg is not None and getattr(msg, "status", "success") != "error" and isinstance(data, dict)
        results[call["name"]] = {
            "call_id": call["id"], "arguments": call.get("args", {}),
            "status": (PlanTaskStatus.RETURNED if ok else PlanTaskStatus.ERROR).value,
            "data": data if ok else None,
        }
        if not ok:
            errors.append(f"{call['name']} did not return valid structured evidence.")
    return {"tool_results": results, "errors": errors}
