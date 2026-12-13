
"""Asynchronous Slack approval authorization bridge."""

import argparse
import asyncio
import json

from datetime import datetime
from uuid import UUID, uuid4

import asyncpg
import httpx

from nexus_zero_x.core.config import (
    get_slack_approval_settings,
    get_slack_bridge_settings,
)

from nexus_zero_x.common.enums import (
    ApprovalAPIStatus,
    ApprovalHeader,
    ApprovalSource,
    SlackBridgeStatus,
)


async def connect_database():

    settings = get_slack_bridge_settings()

    return await asyncpg.connect(
        host=settings.db_host,
        port=settings.db_port,
        database=settings.db_name,
        user=settings.db_user,
        password=settings.db_password.get_secret_value(),
        timeout=10,
        command_timeout=15,
    )


async def call_n8n(path: str, payload: dict) -> dict:

    config = get_slack_approval_settings()
    bridge = get_slack_bridge_settings()

    if path not in {
        config.request_path,
        config.status_path,
    }:
        raise ValueError("Unexpected approval endpoint")

    async with asyncio.timeout(
        config.http_timeout_seconds
    ):
        async with httpx.AsyncClient(
            timeout=config.http_timeout_seconds,
            trust_env=False,
            follow_redirects=False,
        ) as client:

            response = await client.post(
                config.base_url + path,
                headers={
                    ApprovalHeader.ORCHESTRATOR.value:
                        bridge.approval_token.get_secret_value()
                },
                json=payload,
            )

            response.raise_for_status()

            result = response.json()

            if not isinstance(result, dict):
                raise ValueError("Invalid n8n response")

            return result


async def process_approval(approval_id: int) -> dict:

    config = get_slack_approval_settings()

    # Register or retrieve the persistent request.
    connection = await connect_database()

    try:
        raw = await connection.fetchval(
            """
            SELECT nexus_security.register_slack_approval(
                $1::bigint
            )
            """,
            approval_id,
        )

        request = json.loads(raw)

    finally:
        await connection.close()

    # Submit only newly registered requests.
    if request.pop("new_request"):

        try:
            await call_n8n(
                config.request_path,
                request,
            )

        except (
            httpx.HTTPError,
            TimeoutError,
            ValueError,
        ):
            return {
                "status":
                    SlackBridgeStatus.SUBMISSION_UNKNOWN.value,
                "approval_id": approval_id,
                "request_id": request["request_id"],
            }

        return {
            "status": ApprovalAPIStatus.PENDING.value,
            "approval_id": approval_id,
            "request_id": request["request_id"],
        }

    # Resume an existing request without resubmitting.
    decision = await call_n8n(
        config.status_path,
        {
            "request_id": request["request_id"]
        },
    )

    status = decision.get("status")

    if status not in {
        ApprovalAPIStatus.APPROVED.value,
        ApprovalAPIStatus.REJECTED.value,
    }:
        if status not in {
            ApprovalAPIStatus.PENDING.value,
            ApprovalAPIStatus.EXPIRED.value,
            ApprovalAPIStatus.CONFLICT.value,
            ApprovalAPIStatus.INVALID_DECISION.value,
        }:
            status = ApprovalAPIStatus.INVALID_RESPONSE.value

        return {
            "status": status,
            "approval_id": approval_id,
            "request_id": request["request_id"],
        }

    # Match the decision to the original trusted request.
    for field in (
        "request_id",
        "approval_id",
        "transaction_id",
        "evidence_id",
        "proposed_action",
    ):
        if decision.get(field) != request[field]:
            return {
                "status":
                    ApprovalAPIStatus.INVALID_RESPONSE.value
            }

    if decision.get("source") != ApprovalSource.SLACK.value:
        return {
            "status":
                ApprovalAPIStatus.INVALID_DECISION.value
        }

    # Register authorization using the restricted DB role.
    connection = await connect_database()

    try:
        result = await connection.fetchval(
            """
            SELECT nexus_security.record_slack_decision(
                $1::uuid,
                $2::bigint,
                $3::bigint,
                $4::text,
                $5::text,
                $6::text,
                $7::text,
                $8::text,
                $9::text,
                $10::timestamptz,
                $11::text
            )
            """,
            UUID(request["request_id"]),
            request["approval_id"],
            request["evidence_id"],
            request["transaction_id"],
            request["proposed_action"],
            status,
            decision["approver_id"],
            decision["channel_id"],
            decision["message_id"],
            datetime.fromisoformat(
                decision["responded_at"]
            ),
            decision["source"],
        )

    finally:
        await connection.close()

    return {
        "status": result,
        "approval_id": approval_id,
        "request_id": request["request_id"],
    }


async def check_connections():

    connection = await connect_database()

    try:
        user = await connection.fetchval(
            "SELECT session_user"
        )

    finally:
        await connection.close()

    if user != get_slack_bridge_settings().db_user:
        raise ValueError("Unexpected database identity")

    config = get_slack_approval_settings()

    result = await call_n8n(
        config.status_path,
        {"request_id": str(uuid4())},
    )

    if result.get("status") != ApprovalAPIStatus.PENDING.value:
        raise ValueError("Unexpected status API response")

    return {
        "status": SlackBridgeStatus.CONNECTED.value,
        "database_user": user,
        "n8n": SlackBridgeStatus.CONNECTED.value,
    }


async def main():

    parser = argparse.ArgumentParser()

    group = parser.add_mutually_exclusive_group(
        required=True
    )

    group.add_argument("--approval-id", type=int)
    group.add_argument("--check", action="store_true")

    args = parser.parse_args()

    try:
        if args.check:
            result = await check_connections()
        else:
            result = await process_approval(
                args.approval_id
            )

        result["poll_interval_seconds"] = (
            get_slack_approval_settings().poll_interval_seconds
        )

        print(json.dumps(result))

    except asyncpg.PostgresError as exc:
        print(json.dumps({
            "status": SlackBridgeStatus.DATABASE_ERROR.value,
            "sqlstate": exc.sqlstate,
        }))
        raise SystemExit(1)

    except (httpx.HTTPError, TimeoutError):
        print(json.dumps({
            "status": ApprovalAPIStatus.UNAVAILABLE.value
        }))
        raise SystemExit(1)

    except (ValueError, TypeError, KeyError, OSError):
        print(json.dumps({
            "status":
                ApprovalAPIStatus.INVALID_CONFIGURATION.value
        }))
        raise SystemExit(1)


if __name__ == "__main__":
    asyncio.run(main())
