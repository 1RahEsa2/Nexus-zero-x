
"""Read-only Sentry operational evidence client."""

import httpx

from nexus_zero_x.core.config import (
    get_observability_settings,
)

async def fetch_service_errors(service_name: str) -> dict:

    settings = get_observability_settings()

    if service_name not in (
        "payment",
        "ledger",
        "secure-recovery",
    ):
        return {"status": "INVALID_SERVICE"}

    if not settings.sentry_auth_token:
        return {"status": "NOT_CONFIGURED"}

    base_url = settings.sentry_api_base_url.rstrip("/")

    if base_url not in (
        "https://sentry.io",
        "https://us.sentry.io",
        "https://de.sentry.io",
    ):
        return {"status": "INVALID_API_HOST"}

    url = (
        f"{base_url}/api/0/organizations/"
        f"{settings.sentry_organization}/issues/"
    )

    headers = {
        "Authorization": (
            f"Bearer {settings.sentry_auth_token}"
        )
    }

    params = {
        "project": settings.sentry_project,
        "environment": settings.sentry_environment,
        "query": (
            f"service:{service_name} level:error"
        ),
        "statsPeriod": "24h",
        "sort": "date",
        "limit": 5,
    }

    try:
        async with httpx.AsyncClient(
            timeout=10,
            trust_env=False,
            follow_redirects=False,
        ) as client:

            response = await client.get(
                url,
                headers=headers,
                params=params,
            )

            response.raise_for_status()
            data = response.json()

        if not isinstance(data, list):
            return {"status": "INVALID_RESPONSE"}

        issues = [
            {
                "issue_id": item.get("id"),
                "level": item.get("level"),
                "event_count": item.get("count"),
                "last_seen": item.get("lastSeen"),
                "issue_status": item.get("status"),
            }
            for item in data[:5]
        ]

        return {
            "source": "Sentry REST API",
            "status": "SUCCESS",
            "service": service_name,
            "period": "24h",
            "issues_returned": len(issues),
            "issues": issues,
            "transaction_correlation": "NOT_VERIFIED",
        }

    except httpx.HTTPStatusError as exc:
        return {
            "status": "UNAVAILABLE",
            "http_status": exc.response.status_code,
        }

    except (httpx.HTTPError, ValueError):
        return {"status": "UNAVAILABLE"}