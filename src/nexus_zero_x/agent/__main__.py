
"""Entry point for the Nexus Zero X recovery agent."""

import asyncio
import sentry_sdk

from nexus_zero_x.core.config import get_settings
from nexus_zero_x.core.observability import initialize_sentry

from nexus_zero_x.agent.graph import autonomous_graph
from nexus_zero_x.agent.state import RecoveryAgentState
from nexus_zero_x.agent.formatter import format_agent_response


async def main() -> None:

    settings = get_settings()

    initialize_sentry(settings.service_name)

    try:
        transaction_id = settings.transaction_id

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

    except Exception as exc:
        sentry_sdk.capture_exception(exc)
        raise

    finally:
        sentry_sdk.flush(timeout=10)


if __name__ == "__main__":
    asyncio.run(main())
