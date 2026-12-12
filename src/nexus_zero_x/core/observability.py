"""Shared observability initialization for Nexus Zero X."""

import sentry_sdk

from nexus_zero_x.core.config import get_observability_settings


def initialize_sentry(service_name: str) -> None:
    """Initialize Sentry monitoring for an application service."""

    settings = get_observability_settings()

    if not settings.sentry_dsn:
        return

    sentry_sdk.init(
        dsn=settings.sentry_dsn,
        environment=settings.sentry_environment,
        release=settings.sentry_release or None,
        traces_sample_rate=settings.sentry_traces_sample_rate,
        data_collection={
            "user_info": False,
            "http_bodies": [],
            "database_query_data": False,
            "stack_frame_variables": False,
            "http_headers": {
                "request": {"mode": "off"}
            },
            "cookies": {"mode": "off"},
            "url_query_params": {"mode": "off"},
            "gen_ai": {
                "inputs": False,
                "outputs": False,
            },
        },
    )

    sentry_sdk.set_tag("service", service_name)
    sentry_sdk.set_tag("application", "nexus-zero-x")