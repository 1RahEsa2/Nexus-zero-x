"""Validated runtime task plans and fail-closed scheduling (no external I/O)."""
import json
from decimal import Decimal, InvalidOperation
from typing import Any

from pydantic import BaseModel, ConfigDict, Field

from nexus_zero_x.common.enums import (
    AgentCapability as C, ApprovalAPIStatus, LedgerEntryType, LedgerStatus, PaymentStatus, PlanTaskStatus,
    RecoveryAction, RecoveryStatus, TransactionStatus,
)


class PlannedTask(BaseModel):
    model_config = ConfigDict(extra="forbid")
    capability: C
    objective: str = Field(min_length=1, max_length=500)
    depends_on: list[C] = Field(default_factory=list, max_length=len(C))


class TaskPlan(BaseModel):
    model_config = ConfigDict(extra="forbid")
    rationale: str = Field(min_length=1, max_length=1000)
    tasks: list[PlannedTask] = Field(max_length=len(C))


def evidence(results: dict, capability: C) -> dict | None:
    item = results.get(capability.value, {})
    if item.get("status") != PlanTaskStatus.RETURNED.value:
        return None
    value = item.get("data")
    return value if isinstance(value, dict) else None


def candidate_action(results: dict) -> RecoveryAction | None:
    """Conservative preflight only; the original SQL gates remain authoritative."""
    tx_result = evidence(results, C.INVESTIGATE)
    ledger = evidence(results, C.FINANCIAL_EVIDENCE)
    if not tx_result or tx_result.get("found") is not True or not ledger:
        return None
    try:
        tx = tx_result["transaction"]
        if (tx["is_synthetic"] is not True
                or tx["status"] != TransactionStatus.PROCESSING
                or tx["payment_service_status"] != PaymentStatus.SUCCEEDED
                or ledger["transaction_id"] != tx["transaction_id"]
                or any(r["status"] == RecoveryStatus.APPLIED for r in ledger["recovery_records"])):
            return None
        amount = Decimal(str(tx["amount"]))
        if not amount.is_finite() or amount <= 0:
            return None
        expected = {(tx["sender_id"], LedgerEntryType.DEBIT, amount), (tx["receiver_id"], LedgerEntryType.CREDIT, amount)}
        entries = ledger["ledger_entries"]
        actual = [(r["account_id"], r["entry_type"], Decimal(str(r["amount"]))) for r in entries]
        if len(actual) != len(set(actual)) or not set(actual) <= expected:
            return None
        receipt = ledger["payment_receipt"]
        if receipt is not None and (
            receipt["transaction_id"] != tx["transaction_id"]
            or receipt["sender_id"] != tx["sender_id"]
            or receipt["receiver_id"] != tx["receiver_id"]
            or Decimal(str(receipt["amount"])) != amount
            or not receipt["executed_at"]
        ):
            return None
        if tx["ledger_service_status"] == LedgerStatus.POSTED and set(actual) == expected:
            return RecoveryAction.MARK_COMPLETED
        if (tx["ledger_service_status"] == LedgerStatus.PENDING and receipt is not None
                and set(actual) < expected):
            return RecoveryAction.RESTORE_MISSING_LEDGER
    except (KeyError, TypeError, ValueError, InvalidOperation, AttributeError):
        return None
    return None


def validate_plan(plan: TaskPlan, results: dict, *, allow_request: bool = True) -> dict:
    """Reject duplicate, cyclic, unknown and unsafe plans; never silently add tasks."""
    tasks = {t.capability.value: t for t in plan.tasks}
    if len(tasks) != len(plan.tasks) or set(tasks) & set(results):
        raise ValueError("Duplicate or already attempted capability")
    available = set(tasks) | set(results)
    for name, task in tasks.items():
        deps = [d.value for d in task.depends_on]
        if len(deps) != len(set(deps)) or name in deps or not set(deps) <= available:
            raise ValueError("Invalid plan dependencies")
    resolved = set(results)
    while set(tasks) - resolved:
        ready = {name for name, task in tasks.items() if name not in resolved
                 and {d.value for d in task.depends_on} <= resolved}
        if not ready:
            raise ValueError("Cyclic plan dependencies")
        resolved |= ready
    tx_result = evidence(results, C.INVESTIGATE)
    if C.INVESTIGATE.value not in results:
        first = tasks.get(C.INVESTIGATE.value)
        if first is None or first.depends_on:
            raise ValueError("Transaction investigation must be ready first")
    if (C.INVESTIGATE.value not in results or (tx_result and tx_result.get("found") is True)):
        if C.FINANCIAL_EVIDENCE.value not in available:
            raise ValueError("Financial evidence is mandatory")
    if C.REQUEST.value in tasks:
        if not allow_request:
            raise ValueError("Investigation-only run cannot plan a recovery request")
        if not {C.INVESTIGATE.value, C.FINANCIAL_EVIDENCE.value,
                C.OPERATIONAL_EVIDENCE.value, C.HUMAN_STATUS.value} <= available:
            raise ValueError("Recovery requires both financial and external evidence tasks")
        # Dependencies may be indirect, but each outstanding evidence task must
        # precede a request; otherwise the financial gate could deadlock a plan.
        required = {C.INVESTIGATE.value, C.FINANCIAL_EVIDENCE.value,
                    C.OPERATIONAL_EVIDENCE.value, C.HUMAN_STATUS.value}
        closure = set()
        queue = [d.value for d in tasks[C.REQUEST.value].depends_on]
        while queue:
            dep = queue.pop()
            if dep not in closure:
                closure.add(dep)
                if dep in tasks:
                    queue.extend(d.value for d in tasks[dep].depends_on)
        if not (required - set(results)) <= closure:
            raise ValueError("Request dependencies must include unfinished evidence")
        if C.FINANCIAL_EVIDENCE.value in results and candidate_action(results) is None:
            raise ValueError("Financial evidence does not support a recovery request")
    return plan.model_dump(mode="json")


def ready_capabilities(plan: dict, results: dict) -> set[str]:
    """Enforce plan dependencies and original investigation-first rule."""
    if C.REQUEST.value in results:
        return set()
    ready = {t["capability"] for t in plan.get("tasks", [])
             if t["capability"] not in results and set(t["depends_on"]) <= set(results)}
    if C.INVESTIGATE.value not in results:
        return ready & {C.INVESTIGATE.value}
    tx = evidence(results, C.INVESTIGATE)
    if not tx or tx.get("found") is not True:
        return set()
    required = {C.INVESTIGATE.value, C.FINANCIAL_EVIDENCE.value,
                C.OPERATIONAL_EVIDENCE.value, C.HUMAN_STATUS.value}
    approval = evidence(results, C.HUMAN_STATUS)
    operational = evidence(results, C.OPERATIONAL_EVIDENCE)
    if (not required <= set(results) or candidate_action(results) is None
            or not approval or not operational
            or approval.get("status") in {ApprovalAPIStatus.REJECTED, ApprovalAPIStatus.CONFLICT}):
        ready.discard(C.REQUEST.value)
    return ready


def retain_eligible_request(plan: dict, previous_plan: dict, results: dict, *, allow_request: bool) -> dict:
    """Do not silently discard a previously planned, now eligible request.

    Only retain a previously selected task after all existing readiness gates pass.
    Never create a new request task from an unplanned model response.
    """
    if not allow_request or plan.get("tasks"):
        return plan
    if ready_capabilities(previous_plan, results) != {C.REQUEST.value}:
        return plan
    task = next(t for t in previous_plan["tasks"] if t["capability"] == C.REQUEST.value)
    retained = TaskPlan.model_validate({
        "rationale": "Retained previously planned recovery request after verified evidence; request only.",
        "tasks": [task],
    })
    return validate_plan(retained, results, allow_request=allow_request)


def parse_plan(content: Any, results: dict, *, allow_request: bool = True) -> dict:
    if not isinstance(content, str):
        raise ValueError("Planner did not return text")
    text = content.strip()
    if text.startswith("```json") and text.endswith("```"):
        text = text[7:-3].strip()
    elif text.startswith("```") and text.endswith("```"):
        text = text[3:-3].strip()
    return validate_plan(TaskPlan.model_validate_json(text), results, allow_request=allow_request)


def check_calls(calls: list[dict], ready: set[str], results: dict) -> None:
    names = [call.get("name") for call in calls]
    if len(names) != len(set(names)) or not set(names) <= ready:
        raise ValueError("Tool call is not an eligible runtime-plan task")
    if len({call.get("id") for call in calls}) != len(calls) or any(not c.get("id") for c in calls):
        raise ValueError("Missing or duplicate tool call ID")
    for call in calls:
        if call["name"] == C.REQUEST.value:
            if (len(calls) != 1 or set(call.get("args", {})) != {"action"}
                    or call.get("args", {}).get("action") != candidate_action(results)):
                raise ValueError("Recovery action does not match verified financial evidence")
        if call["name"] in {C.INVESTIGATE.value, C.FINANCIAL_EVIDENCE.value, C.HUMAN_STATUS.value} and call.get("args"):
            raise ValueError("Transaction context must be injected by graph state")
        if call["name"] == C.OPERATIONAL_EVIDENCE.value:
            args = call.get("args", {})
            tx = (evidence(results, C.INVESTIGATE) or {}).get("transaction", {})
            if set(args) != {"service_name"} or args.get("service_name") not in {"payment", "ledger", "secure-recovery"}:
                raise ValueError("Unknown operational service")
            if tx.get("ledger_service_status") == LedgerStatus.PENDING and args.get("service_name") != "ledger":
                raise ValueError("Pending ledger requires ledger operational evidence")


def decode_tool_result(content: Any) -> Any:
    try:
        return json.loads(content) if isinstance(content, str) else content
    except (ValueError, TypeError):
        return None
