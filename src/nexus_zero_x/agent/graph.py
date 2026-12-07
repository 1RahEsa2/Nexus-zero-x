
"""LangGraph workflow initialization for Nexus Zero X."""

from typing import Literal

from langgraph.graph import END, START, StateGraph

from nexus_zero_x.agent.nodes import (
    classify_transaction,
    investigate_transaction,
    propose_recovery
)
from nexus_zero_x.agent.state import RecoveryAgentState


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
