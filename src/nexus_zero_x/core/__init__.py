"""Core configuration and shared utilities for Nexus Zero X."""

__all__ = ["settings"]


def __getattr__(name):

    if name == "settings":
        from nexus_zero_x.core.config import get_settings
        return get_settings()

    raise AttributeError(
        f"module {__name__!r} has no attribute {name!r}"
    )