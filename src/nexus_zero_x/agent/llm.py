
"""LLM configuration for the Nexus Zero X recovery agent."""


from langchain_openai import ChatOpenAI
from nexus_zero_x.core.config import settings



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
        max_retries=2,
    )
