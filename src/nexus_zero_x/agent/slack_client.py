
"""Asynchronous read-only Slack approval client."""

import asyncio
import re

import httpx

from pydantic import ValidationError

from nexus_zero_x.core.config import (
    get_slack_approval_settings,
)

from nexus_zero_x.common.enums import (
    ApprovalAPIStatus,
    ApprovalSource,
    ApprovalHeader,
)


async def fetch_human_approval(
    transaction_id: str,
) -> dict:

    try:
        settings = get_slack_approval_settings()

    except (OSError, KeyError, ValueError, ValidationError):
        return {
            "status": ApprovalAPIStatus.INVALID_CONFIGURATION.value
        }

    token = settings.agent_read_token.get_secret_value()

    if not token:
        return {
            "status": ApprovalAPIStatus.NOT_CONFIGURED.value
        }

    if not re.fullmatch(r"[0-9a-fA-F]{64}", token):
        return {
            "status": ApprovalAPIStatus.INVALID_CONFIGURATION.value
        }

    if not re.fullmatch(
        r"[a-zA-Z0-9_-]{1,128}", transaction_id
    ):
        return {
            "status": ApprovalAPIStatus.INVALID_REQUEST.value
        }

    try:
        async with asyncio.timeout(
            settings.http_timeout_seconds
        ):
            async with httpx.AsyncClient(
                timeout=settings.http_timeout_seconds,
                trust_env=False,
                follow_redirects=False,
            ) as client:

                response = await client.post(
                    settings.agent_status_url,
                    headers={
                        ApprovalHeader.AGENT_READ.value: token
                    },
                    json={
                        "transaction_id": transaction_id
                    },
                )

                response.raise_for_status()
                result = response.json()

        if not isinstance(result, dict):
            return {
                "status": ApprovalAPIStatus.INVALID_RESPONSE.value
            }

        try:
            status = ApprovalAPIStatus(result.get("status"))

        except (ValueError, TypeError):
            return {
                "status": ApprovalAPIStatus.INVALID_RESPONSE.value
            }

        allowed_statuses = {
            ApprovalAPIStatus.APPROVED,
            ApprovalAPIStatus.REJECTED,
            ApprovalAPIStatus.PENDING,
            ApprovalAPIStatus.NO_DECISION,
            ApprovalAPIStatus.EXPIRED,
            ApprovalAPIStatus.CONFLICT,
            ApprovalAPIStatus.INVALID_DECISION,
            ApprovalAPIStatus.INVALID_REQUEST,
        }

        if status not in allowed_statuses:
            return {
                "status": ApprovalAPIStatus.INVALID_RESPONSE.value
            }

        if status not in {
            ApprovalAPIStatus.INVALID_REQUEST,
            ApprovalAPIStatus.INVALID_DECISION,
        }:
            if result.get("transaction_id") != transaction_id:
                return {
                    "status": ApprovalAPIStatus.INVALID_RESPONSE.value
                }

        if status in {
            ApprovalAPIStatus.APPROVED,
            ApprovalAPIStatus.REJECTED,
        }:
            if (
                result.get("source")
                != ApprovalSource.SLACK.value
                or result.get("execution_authorized")
                is not False
            ):
                return {
                    "status": ApprovalAPIStatus.INVALID_RESPONSE.value
                }

        return {
            "status": status.value,
            "transaction_id": transaction_id,
            "source": ApprovalSource.N8N_SLACK.value,
            "execution_authorized": False,
        }

    except httpx.HTTPStatusError as exc:
        return {
            "status": ApprovalAPIStatus.UNAVAILABLE.value,
            "http_status": exc.response.status_code,
        }

    except (httpx.RequestError, TimeoutError):
        return {
            "status": ApprovalAPIStatus.UNAVAILABLE.value
        }

    except ValueError:
        return {
            "status": ApprovalAPIStatus.INVALID_RESPONSE.value
        }
