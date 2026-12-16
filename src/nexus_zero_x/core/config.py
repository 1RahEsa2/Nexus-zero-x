"""Central configuration; public defaults in TOML, secrets from runtime only."""
from functools import lru_cache
from pathlib import Path
from typing import TYPE_CHECKING, Literal
import tomllib

from pydantic import Field, SecretStr
from pydantic_settings import BaseSettings, SettingsConfigDict

with Path(__file__).with_name("config.toml").open("rb") as config_file:
    _config = tomllib.load(config_file)

_defaults = _config["settings_defaults"]
_live = _config["live_database"]
_sandbox = _config["sandbox_validation"]
_roles = _config["service_roles"]
_service_names = _config["service_names"]
_observability = _config["observability"]
_slack_approval = _config["slack_approval"]
_slack_bridge = _config["slack_bridge"]
RECOVERY_REQUEST_URL = _config["recovery_request"]["url"]
RECOVERY_REQUEST_TIMEOUT = _config["recovery_request"]["timeout_seconds"]


class RuntimeSettings(BaseSettings):
    # Docker Compose injects each service's own environment variables.
    # No .env file is read inside Python.
    model_config = SettingsConfigDict(
        env_file=None, env_prefix="", hide_input_in_errors=True
    )

class ObservabilitySettings(RuntimeSettings):

    sentry_dsn: str = Field(
        default="",
        repr=False
    )

    sentry_environment: str = (
        _observability["environment"]
    )

    sentry_release: str = (
        _observability["release"]
    )

    sentry_traces_sample_rate: float = Field(
        default=_observability["traces_sample_rate"],
        ge=0.0,
        le=1.0
    )

    sentry_auth_token: str = Field(
    default="",
    repr=False
    )

    sentry_api_base_url: str = (
        _observability["api_base_url"]
    )

    sentry_organization: str = (
        _observability["organization"]
    )

    sentry_project: str = (
        _observability["project"]
    )

class Settings(RuntimeSettings):

    transaction_id: str | None = None
    
    # Preserve the original Agent / loader interface and environment names.
    main_db_name: str = _defaults["main_db_name"]
    main_db_user: str = _defaults["main_db_user"]
    main_db_password: str = Field(default="", repr=False)
    main_db_host: str = _defaults["main_db_host"]
    main_db_port: int = _defaults["main_db_port"]

    sandbox_db_name: str = _defaults["sandbox_db_name"]
    sandbox_db_user: str = _defaults["sandbox_db_user"]
    sandbox_db_password: str = Field(default="", repr=False)
    sandbox_db_host: str = _defaults["sandbox_db_host"]
    sandbox_db_port: int = _defaults["sandbox_db_port"]

    payment_db_user: str = ""
    payment_db_password: str = Field(default="", repr=False)
    ledger_db_user: str = ""
    ledger_db_password: str = Field(default="", repr=False)
    agent_db_user: str
    agent_db_password: str = Field(repr=False)

    tz: str = _defaults["tz"]
    n8n_webhook_url: str = Field(default="", repr=False)
    OPENROUTER_API_KEY: str = Field(default="", repr=False)
    OPENROUTER_MODEL: str = ""
    OPENROUTER_BASE_URL: str = ""
    service_name: str = ""
    recovery_request_api_key: str = Field(default="", repr=False)

    # --- Sentry observability ---
    
    # Sends events to your Sentry project.
    sentry_dsn: str = Field(default="")

    # Distinguishes development from production.
    sentry_environment: str = Field(default="development")

    # Identifies the application version.
    sentry_release: str = Field(default="")

    # Controls performance trace sampling.
    sentry_traces_sample_rate: float = Field(
        default=0.1,
        ge=0.0,
        le=1.0,
    )



@lru_cache(maxsize=1)
def get_settings() -> Settings:
    return Settings()


# Keep existing imports `from nexus_zero_x.core.config import settings`
# compatible without requiring Agent credentials in unrelated services.
if TYPE_CHECKING:
    settings: Settings


def __getattr__(name: str):
    if name == "settings":
        return get_settings()
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")


def _live_connection(user: str, password: str | None, variable: str) -> dict:
    if password is None:
        raise KeyError(variable)
    return {
        "host": _live["host"],
        "port": _live["port"],
        "dbname": _live["name"],
        "user": user,
        "password": password,
    }


class PaymentSettings(RuntimeSettings):
    service_name: str = _service_names["payment"]
    password: str | None = Field(
        default=None, validation_alias="NEXUS_PAYMENT_PASSWORD", repr=False
    )

    def connection_kwargs(self) -> dict:
        return _live_connection(
            _roles["payment"], self.password, "NEXUS_PAYMENT_PASSWORD"
        )


class LedgerSettings(RuntimeSettings):
    service_name: str = _service_names["ledger"]
    password: str | None = Field(
        default=None, validation_alias="OBSERVER_PASSWORD", repr=False
    )
    api_key: str = Field(default="", validation_alias="LEDGER_API_KEY", repr=False)

    def connection_kwargs(self) -> dict:
        return _live_connection(
            _roles["ledger"], self.password, "OBSERVER_PASSWORD"
        )


class RecoverySettings(RuntimeSettings):
    service_name: str = _service_names["recovery"]
    password: str | None = Field(
        default=None, validation_alias="NEXUS_RECOVERY_PASSWORD", repr=False
    )
    api_key: str = Field(default="", validation_alias="RECOVERY_API_KEY", repr=False)
    request_api_key: str = Field(
        default="", validation_alias="RECOVERY_REQUEST_API_KEY", repr=False
    )

    def connection_kwargs(self) -> dict:
        return _live_connection(
            _roles["recovery"], self.password, "NEXUS_RECOVERY_PASSWORD"
        )


class SandboxSettings(RuntimeSettings):
    password: str | None = Field(
        default=None, validation_alias="SANDBOX_PASSWORD", repr=False
    )

    def connection_kwargs(self, clone_db: str) -> dict:
        # The caller validates the clone name before opening the connection.
        if self.password is None:
            raise KeyError("SANDBOX_PASSWORD")
        return {
            "host": _sandbox["host"],
            "port": _sandbox["port"],
            "dbname": clone_db,
            "user": _sandbox["user"],
            "password": self.password,
        }



class SlackApprovalSettings(RuntimeSettings):
    """Centralized Slack/n8n approval configuration."""

    base_url: Literal["http://host.docker.internal:5678"] = (
        _slack_approval["base_url"]
    )

    agent_status_path: Literal["/webhook/nexus-agent-approval"] = (
        _slack_approval["agent_status_path"]
    )

    request_path: Literal["/webhook/nexus-approval"] = (
        _slack_approval["request_path"]
    )

    status_path: Literal["/webhook/nexus-approval-status"] = (
        _slack_approval["status_path"]
    )

    http_timeout_seconds: float = Field(
        default=_slack_approval["http_timeout_seconds"],
        gt=0,
        le=30,
    )

    approval_timeout_hours: int = Field(
        default=_slack_approval["approval_timeout_hours"],
        gt=0,
    )

    poll_interval_seconds: int = Field(
        default=_slack_approval["poll_interval_seconds"],
        gt=0,
    )

    agent_read_token: SecretStr = Field(
        default=SecretStr(""),
        validation_alias="N8N_AGENT_READ_TOKEN",
        repr=False,
    )

    @property
    def agent_status_url(self) -> str:
        return self.base_url.rstrip("/") + self.agent_status_path


class SlackBridgeSettings(RuntimeSettings):
    """Restricted recovery approval bridge settings."""

    db_host: str = _slack_bridge["db_host"]

    db_port: int = Field(
        default=_slack_bridge["db_port"],
        ge=1,
        le=65535,
    )

    db_name: str = _slack_bridge["db_name"]

    db_user: Literal["nexus_slack_bridge"] = (
        _slack_bridge["db_user"]
    )

    db_password: SecretStr = Field(
        validation_alias="NEXUS_SLACK_BRIDGE_PASSWORD",
        repr=False,
        min_length=1,
    )

    approval_token: SecretStr = Field(
        validation_alias="N8N_APPROVAL_TOKEN",
        repr=False,
        min_length=1,
    )


@lru_cache(maxsize=1)
def get_payment_settings() -> PaymentSettings:
    return PaymentSettings()

@lru_cache(maxsize=1)
def get_ledger_settings() -> LedgerSettings:
    return LedgerSettings()

@lru_cache(maxsize=1)
def get_recovery_settings() -> RecoverySettings:
    return RecoverySettings()

@lru_cache(maxsize=1)
def get_sandbox_settings() -> SandboxSettings:
    return SandboxSettings()

@lru_cache(maxsize=1)
def get_observability_settings() -> ObservabilitySettings:
    return ObservabilitySettings()

@lru_cache(maxsize=1)
def get_slack_approval_settings() -> SlackApprovalSettings:
    return SlackApprovalSettings()

@lru_cache
def get_slack_bridge_settings() -> SlackBridgeSettings:
    return SlackBridgeSettings()


class AgentRuntimeSettings(RuntimeSettings):
    llm_http_timeout_seconds: float = Field(default=_config['agent']['llm_http_timeout_seconds'], gt=0, le=120)
    llm_call_deadline_seconds: float = Field(default=_config['agent']['llm_call_deadline_seconds'], gt=0, le=180)
    llm_max_retries: int = Field(default=_config['agent']['llm_max_retries'], ge=0, le=2)
    recovery_goal: str = Field(default=_config["agent"]["default_recovery_goal"], min_length=1, max_length=2000)
    max_llm_iterations: int = Field(default=_config["agent"]["max_llm_iterations"], ge=3, le=32)

    @property
    def recursion_limit(self) -> int:
        return 3 * self.max_llm_iterations + 5


@lru_cache(maxsize=1)
def get_agent_settings() -> AgentRuntimeSettings:
    return AgentRuntimeSettings()
