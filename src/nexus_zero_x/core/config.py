"""Application configuration powered by pydantic-settings.

All settings are defined here with sensible defaults taken from .env.
env_file=None is set so the physical .env file is **never** read;
configuration comes from this module or from environment variables injected
at runtime (e.g. Docker Compose environment / env_file at the
orchestration layer).
"""

from pydantic import Field
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    #the physical `.env` file is never read directly
    model_config = SettingsConfigDict(env_file=None, env_prefix="")

    # --- Main database ---
    main_db_name: str = Field(default="nexus_main")
    main_db_user: str = Field(default="nexus_app")
    main_db_password: str = Field(
        default="KP7RTMT9pMiVnT0UUGovWyq76XweXnccrKteuWFUZUM"
    )
    main_db_host: str = Field(default="main_db")
    main_db_port: int = Field(default=5432)

    # --- Sandbox database ---
    sandbox_db_name: str = Field(default="nexus_sandbox")
    sandbox_db_user: str = Field(default="nexus_sandbox")
    sandbox_db_password: str = Field(
        default="Zv0r483CYFKSbU8YSX-X4OQk9RBqN2AXmG0_KoaWxHU"
    )
    sandbox_db_host: str = Field(default="sandbox_db")
    sandbox_db_port: int = Field(default=5432)

    # --- Timezone ---
    tz: str = Field(default="Asia/Amman")

    # --- N8N webhook ---
    n8n_webhook_url: str = Field(default="")

    # --- Service name (mock services). Empty falls back to the service default. ---
    service_name: str = Field(default="")


settings = Settings()
