
"""Test the OpenRouter connection."""

import asyncio

from nexus_zero_x.agent.llm import get_llm


async def main() -> None:
    """Send a basic test request to the configured LLM."""
    llm = get_llm()

    response = await llm.ainvoke(
        "Reply with exactly: Nexus Zero X LLM connection successful."
    )

    print(response.content)


if __name__ == "__main__":
    asyncio.run(main())
