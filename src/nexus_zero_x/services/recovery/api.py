from nexus_zero_x.core.config import get_recovery_settings
from nexus_zero_x.core.observability import initialize_sentry

import secrets
import psycopg

from typing import Literal
from fastapi import FastAPI, HTTPException, Header, Depends
from pydantic import BaseModel, Field


service_name = get_recovery_settings().service_name
initialize_sentry(service_name)

app = FastAPI(title="NEXUS ZERO X Secure Recovery Service")


# Execution API authentication

def require_api_key(
    api_key: str = Header(default="", alias="X-API-Key")
):
    expected = get_recovery_settings().api_key

    if not expected:
        raise HTTPException(503, "Service not configured")

    if not secrets.compare_digest(
        api_key.encode(), expected.encode()
    ):
        raise HTTPException(401, "Unauthorized")


# Restricted database connection

def get_connection():

    return psycopg.connect(
        **get_recovery_settings().connection_kwargs()
    )


# Execution request model

class RecoveryRequest(BaseModel):

    approval_id: int = Field(
        gt=0,
        le=9223372036854775807
    )


# Service health

@app.get("/health")
def health():

    return {
        "status": "running",
        "service": service_name
    }


# Database health

@app.get("/db-health")
def db_health(auth=Depends(require_api_key)):

    try:

        with get_connection() as conn:

            result = conn.execute(
                "SELECT current_user"
            ).fetchone()

        return {
            "database": "connected",
            "role": result[0]
        }

    except psycopg.Error:

        raise HTTPException(
            503, "Database unavailable"
        )


# Execute previously approved recovery.
# Existing execution behavior is preserved.

@app.post("/recovery/execute")
def execute_recovery(
    request: RecoveryRequest,
    auth=Depends(require_api_key)
):

    try:

        with get_connection() as conn:

            result = conn.execute(
                """
                SELECT
                    nexus_security.execute_verified_recovery(%s)
                """,
                (request.approval_id,)
            ).fetchone()

        return {
            "approval_id": request.approval_id,
            "status": "APPLIED",
            "message": result[0]
        }

    except psycopg.errors.RaiseException:

        raise HTTPException(
            409,
            "Recovery rejected by database security checks"
        )

    except psycopg.errors.InsufficientPrivilege:

        raise HTTPException(
            403,
            "Recovery permission denied"
        )

    except psycopg.Error:

        raise HTTPException(
            503,
            "Recovery database operation failed"
        )


# Separate authentication for Agent requests

def require_request_api_key(
    api_key: str = Header(default="", alias="X-API-Key")
):

    expected = get_recovery_settings().request_api_key

    if not expected:
        raise HTTPException(
            503,
            "Request service not configured"
        )

    if not secrets.compare_digest(
        api_key.encode(), expected.encode()
    ):
        raise HTTPException(401, "Unauthorized")


# Autonomous Agent request model

class RecoveryPreparationRequest(BaseModel):

    transaction_id: str = Field(
        min_length=1,
        max_length=100,
        pattern=r"^[A-Za-z0-9][A-Za-z0-9_.:-]{0,99}$"
    )

    action: Literal[
        "MARK_COMPLETED",
        "RESTORE_MISSING_LEDGER"
    ] = "MARK_COMPLETED"


# Register the action selected by the AI Agent

@app.post("/recovery/request")
def request_recovery(
    request: RecoveryPreparationRequest,
    auth=Depends(require_request_api_key)
):

    try:

        with get_connection() as conn:

            result = conn.execute(
                """
                SELECT nexus_security.request_recovery_action(
                    %s,
                    %s
                )
                """,
                (
                    request.transaction_id,
                    request.action
                )
            ).fetchone()

        return result[0]

    except psycopg.errors.RaiseException:

        raise HTTPException(
            409,
            "Recovery request rejected by security checks"
        )

    except psycopg.errors.InsufficientPrivilege:

        raise HTTPException(
            403,
            "Recovery permission denied"
        )

    except psycopg.Error:

        raise HTTPException(
            503,
            "Recovery request failed"
        )
