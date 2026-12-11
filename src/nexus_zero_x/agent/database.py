
"""Database connection management for the recovery agent."""

from functools import lru_cache

from sqlalchemy.engine import URL
from sqlalchemy.ext.asyncio import AsyncEngine, create_async_engine

from nexus_zero_x.core.config import settings


@lru_cache(maxsize=1)
def get_main_engine() -> AsyncEngine:
    """Create and reuse the asynchronous main database engine.

    The agent uses this engine for read-only investigation.
    Connection settings are loaded from the pydantic-settings config,
    which reads environment variables (or defaults) instead of os.environ.
    """
    # It safely handles special characters in passwords.
    database_url = URL.create(
        drivername="postgresql+asyncpg",
        username=settings.agent_db_user,
        password=settings.agent_db_password,
        host=settings.main_db_host,
        port=settings.main_db_port,
        database=settings.main_db_name,
    )

    return create_async_engine(
        database_url,
        pool_pre_ping=True,
    )
