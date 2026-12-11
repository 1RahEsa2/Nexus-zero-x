"""Entry point for running the Nexus Zero X recovery agent as a module.

Usage:
    python -m nexus_zero_x.agent
    TRANSACTION_ID=abc123 python -m nexus_zero_x.agent
"""
import asyncio
import os

from nexus_zero_x.agent.graph import autonomous_graph
from nexus_zero_x.agent.state import RecoveryAgentState
from nexus_zero_x.agent.formatter import format_agent_response


async def main() -> None:
    transaction_id = os.getenv("TRANSACTION_ID")
    if not transaction_id:
        print(
            "Nexus Zero X recovery agent is running. "
            "Set TRANSACTION_ID to start an investigation."
        )
        return

    initial_state: RecoveryAgentState = {
        "transaction_id": transaction_id,
    }
    result = await autonomous_graph.ainvoke(initial_state)
    format_agent_response(result)


if __name__ == "__main__":
    asyncio.run(main())
