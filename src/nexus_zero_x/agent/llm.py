
"""LLM configuration for the Nexus Zero X recovery agent."""


from langchain_openai import ChatOpenAI
import asyncio
import sys
from nexus_zero_x.core.config import settings, get_agent_settings



def get_llm() -> ChatOpenAI:
    """Create the configured OpenRouter chat model."""
    api_key = settings.OPENROUTER_API_KEY
    model = settings.OPENROUTER_MODEL
    base_url = settings.OPENROUTER_BASE_URL
    
    return ChatOpenAI(
        model=model,
        api_key=api_key,
        base_url=base_url,
        temperature=0,
        timeout=get_agent_settings().llm_http_timeout_seconds,
        max_retries=get_agent_settings().llm_max_retries,
    )


async def invoke_with_deadline(llm, messages):
    try:
        return await asyncio.wait_for(
            llm.ainvoke(messages),
            timeout=get_agent_settings().llm_call_deadline_seconds,
        )
    except TimeoutError:
        print("LLM DEADLINE EXCEEDED: stopping safely", file=sys.stderr)
        raise
