"""Direct goal-driven investigation CLI (no demo fixture required)."""
import argparse
import asyncio
from nexus_zero_x.agent.graph import run_goal
from nexus_zero_x.agent.formatter import format_agent_response


async def run_investigation(transaction_id: str, goal: str | None = None, *, investigate_only: bool = False) -> None:
    format_agent_response(await run_goal(transaction_id, goal, allow_recovery_request=not investigate_only))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("transaction_id")
    parser.add_argument("--goal")
    parser.add_argument("--investigate-only", action="store_true")
    args = parser.parse_args()
    asyncio.run(run_investigation(args.transaction_id, args.goal, investigate_only=args.investigate_only))


if __name__ == "__main__":
    main()
