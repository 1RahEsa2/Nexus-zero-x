"""Backward-compatible access to centralized agent runtime settings."""
from nexus_zero_x.core.config import get_agent_settings


def __getattr__(name: str):
    if name == "MAX_AGENT_ITERATIONS":
        return get_agent_settings().max_llm_iterations
    raise AttributeError(name)
