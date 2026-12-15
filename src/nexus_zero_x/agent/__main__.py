
"""Entry point for the Nexus Zero X recovery agent."""

import argparse
import asyncio
import sentry_sdk

from nexus_zero_x.core.config import get_settings
from nexus_zero_x.core.observability import initialize_sentry

from nexus_zero_x.agent.graph import run_goal
from nexus_zero_x.agent.formatter import format_agent_response


async def main() -> None:

    parser = argparse.ArgumentParser(description="Investigate a transaction from a recovery goal")
    parser.add_argument("--transaction-id")
    parser.add_argument("--goal")
    parser.add_argument("--investigate-only", action="store_true", help="Disable recovery requests regardless of model output")
    parser.add_argument("--incident-id")
    parser.add_argument("--correlation-id")
    args = parser.parse_args()
    settings = get_settings()

    initialize_sentry(settings.service_name)

    try:
        transaction_id = args.transaction_id or settings.transaction_id

        if not transaction_id:
            print(
                "Nexus Zero X recovery agent is running. "
                "Set TRANSACTION_ID to start an investigation."
            )
            return

        result = await run_goal(transaction_id, args.goal,
                                incident_id=args.incident_id, correlation_id=args.correlation_id,
                                allow_recovery_request=not args.investigate_only)

        format_agent_response(result)

    except Exception as exc:
        sentry_sdk.capture_exception(exc)
        raise

    finally:
        sentry_sdk.flush(timeout=10)


if __name__ == "__main__":
    asyncio.run(main())
