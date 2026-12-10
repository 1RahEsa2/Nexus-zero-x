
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

from nexus_zero_x.agent.constants import MAX_AGENT_ITERATIONS
from nexus_zero_x.agent.nodes import reason_about_incident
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


def route_after_reasoning(state: RecoveryAgentState) -> Literal["tools", "end", "limit"]:
    """Choose whether to execute a tool, finish, or stop at the iteration limit."""

    last_message = state["messages"][-1]

    if not isinstance(last_message, AIMessage) or not last_message.tool_calls:
        return "end"

    if state.get("agent_iterations", 0) >= MAX_AGENT_ITERATIONS:
        return "limit"

    return "tools"


def stop_at_iteration_limit(state: RecoveryAgentState) -> dict:
    """Record that the agent reached its maximum reasoning iterations."""

    return {
        "errors": ["Maximum agent reasoning iterations reached."]
    }

def build_autonomous_graph():
    """Build the bounded autonomous investigation workflow."""

    tools = INVESTIGATION_TOOLS

    builder = StateGraph(RecoveryAgentState)

    builder.add_node("reason", reason_about_incident)
    builder.add_node("tools", ToolNode(tools))
    builder.add_node("iteration_limit", stop_at_iteration_limit)

    builder.add_edge(START, "reason")

    builder.add_conditional_edges(
        "reason",
        route_after_reasoning,
        {
            "tools": "tools",
            "end": END,
            "limit": "iteration_limit",
        },
    )

    builder.add_edge("tools", "reason")
    builder.add_edge("iteration_limit", END)

    return builder.compile()


autonomous_graph = build_autonomous_graph()
