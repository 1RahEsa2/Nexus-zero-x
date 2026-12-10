
"""CLI entry point for autonomous transaction investigations."""

import argparse
import asyncio

from langchain_core.messages import AIMessage, HumanMessage
from nexus_zero_x.agent.graph import autonomous_graph
from nexus_zero_x.agent.state import RecoveryAgentState


async def run_investigation(transaction_id: str) -> None:
    """Run an autonomous investigation for the supplied transaction."""

    
    initial_state: RecoveryAgentState = {
        "transaction_id": transaction_id,
        "messages": [
            HumanMessage(
                content=f"Investigate transaction {transaction_id}."
            )
        ],
        "agent_iterations": 0,
    }

    result = await autonomous_graph.ainvoke(
        initial_state,
        config={"recursion_limit": 15},
    )

    print(f"\nTransaction: {transaction_id}")
    print(f"LLM iterations: {result.get('agent_iterations', 0)}")

    print("\n--- Agent activity ---")

    for message in result.get("messages", []):
        if isinstance(message, AIMessage):
            if message.tool_calls:
                for tool_call in message.tool_calls:
                    print(f"Tool requested: {tool_call['name']}")
            elif message.content:
                print(f"\nAgent response:\n{message.content}")

        elif message.type == "tool":
            print(f"Tool result: {message.content}")

    if result.get("errors"):
        print("\nInvestigation warnings:")
        for error in result["errors"]:
            print(f"- {error}")


def main() -> None:
    """Parse CLI arguments and start the investigation."""

    parser = argparse.ArgumentParser(
        description="Run an autonomous financial transaction investigation."
    )
    parser.add_argument(
        "transaction_id",
        help="Transaction identifier to investigate.",
    )

    args = parser.parse_args()
    asyncio.run(run_investigation(args.transaction_id))


if __name__ == "__main__":
    main()
