
"""Shared SQLAlchemy asynchronous database utilities."""

from sqlalchemy.engine import URL
from sqlalchemy.ext.asyncio import (
    AsyncEngine,
    AsyncSession,
    async_sessionmaker,
    create_async_engine,
)


def create_database_engine(
    *,
    username: str,
    password: str,
    host: str,
    port: int,
    database: str,
    echo: bool = False,
) -> AsyncEngine:
    """Create an asynchronous PostgreSQL engine.

    URL.create safely handles special characters in credentials.

    Args:
        username: Database login username.
        password: Database login password.
        host: Database hostname.
        port: Database port.
        database: Database name.
        echo: Whether SQL statements should be logged.

    Returns:
        Configured asynchronous SQLAlchemy engine.
    """
    database_url = URL.create(
        drivername="postgresql+asyncpg",
        username=username,
        password=password,
        host=host,
        port=port,
        database=database,
    )

    return create_async_engine(
        database_url,
        echo=echo,
        pool_pre_ping=True,
    )


def create_session_factory(
    engine: AsyncEngine,
) -> async_sessionmaker[AsyncSession]:
    """Create a reusable asynchronous session factory.

    Args:
        engine: SQLAlchemy asynchronous engine.

    Returns:
        Configured asynchronous session factory.
    """
    return async_sessionmaker(
        bind=engine,
        class_=AsyncSession,
        expire_on_commit=False,
    )
