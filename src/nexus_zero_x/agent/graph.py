
"""LangGraph workflow initialization for Nexus Zero X."""

from typing import Literal

from langgraph.graph import END, START, StateGraph

from nexus_zero_x.agent.nodes import (
    classify_transaction,
    investigate_transaction,
    propose_recovery
)
from nexus_zero_x.agent.state import RecoveryAgentState

from langgraph.prebuilt import ToolNode
from langchain_core.messages import AIMessage

from nexus_zero_x.agent.nodes import reason_about_incident, plan_incident, record_tool_results
from nexus_zero_x.core.config import get_agent_settings
from nexus_zero_x.common.enums import AgentCapability
from langchain_core.messages import HumanMessage
import re
from nexus_zero_x.agent.tools import INVESTIGATION_TOOLS


def route_after_investigation(
    state: RecoveryAgentState,
) -> Literal["classify", "end"]:
    """Route to classification only when a transaction was found."""
    if state.get("transaction") is not None:
        return "classify"

    return "end"


def build_graph():
    """Build and compile the transaction investigation workflow."""
    builder = StateGraph(RecoveryAgentState)

    builder.add_node("investigate_transaction", investigate_transaction)
    builder.add_node("classify_transaction", classify_transaction)
    builder.add_node("propose_recovery", propose_recovery)

    builder.add_edge(START, "investigate_transaction")

    builder.add_conditional_edges(
        "investigate_transaction",
        route_after_investigation,
        {
            "classify": "classify_transaction",
            "end": END,
        },
    )

    builder.add_edge("classify_transaction", "propose_recovery")
    builder.add_edge("propose_recovery", END)

    return builder.compile()


recovery_graph = build_graph()


def route_after_reasoning(state: RecoveryAgentState) -> Literal["tools", "end"]:
    if state.get("reasoning_failed"):
        return "end"
    last_message = state["messages"][-1]
    if not isinstance(last_message, AIMessage) or not last_message.tool_calls:
        return "end"
    return "tools"


def route_after_plan(state: RecoveryAgentState) -> Literal["reason", "end"]:
    return "end" if state.get("planning_failed") else "reason"


def route_after_tools(state: RecoveryAgentState) -> Literal["plan", "reason"]:
    # A request is already an external action; do not repeat or replan it.
    if AgentCapability.REQUEST.value in state.get("tool_results", {}):
        return "reason"
    if state.get("agent_iterations", 0) + 1 >= get_agent_settings().max_llm_iterations:
        return "reason"
    return "plan"


def build_autonomous_graph():
    """Existing asynchronous ToolNode, with runtime planning and adaptation."""
    builder = StateGraph(RecoveryAgentState)
    builder.add_node("plan", plan_incident)
    builder.add_node("reason", reason_about_incident)
    builder.add_node("tools", ToolNode(INVESTIGATION_TOOLS))
    builder.add_node("record_results", record_tool_results)
    builder.add_edge(START, "plan")
    builder.add_conditional_edges("plan", route_after_plan, {"reason": "reason", "end": END})
    builder.add_conditional_edges("reason", route_after_reasoning, {"tools": "tools", "end": END})
    builder.add_edge("tools", "record_results")
    builder.add_conditional_edges("record_results", route_after_tools, {"plan": "plan", "reason": "reason"})
    return builder.compile()


autonomous_graph = build_autonomous_graph()


async def run_goal(transaction_id: str, goal: str | None = None, *, incident_id: str | None = None, correlation_id: str | None = None, allow_recovery_request: bool = True) -> dict:
    """Public non-demo entry point: explicit goal plus one pinned transaction."""
    settings = get_agent_settings()
    if not isinstance(transaction_id, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.:-]{0,99}", transaction_id):
        raise ValueError("Invalid transaction ID format")
    goal = settings.recovery_goal if goal is None else goal.strip()
    if not goal or len(goal) > 2000:
        raise ValueError("Recovery goal must contain 1–2000 characters")
    initial: RecoveryAgentState = {
        "transaction_id": transaction_id, "goal": goal, "allow_recovery_request": allow_recovery_request,
        "incident_id": incident_id, "correlation_id": correlation_id,
        "messages": [HumanMessage(content=f"Goal: {goal}\nTransaction: {transaction_id}")],
        "agent_iterations": 0, "tool_results": {}, "plan_history": [],
    }
    return await autonomous_graph.ainvoke(initial, config={"recursion_limit": settings.recursion_limit})
