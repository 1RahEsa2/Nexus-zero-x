from nexus_zero_x.core.config import get_payment_settings
import psycopg

from fastapi import FastAPI, HTTPException
from pydantic import BaseModel, Field
from decimal import Decimal
from .transfer import transfer, DuplicateTransactionError
from nexus_zero_x.core.observability import initialize_sentry

service_name = get_payment_settings().service_name
initialize_sentry(service_name)

app = FastAPI(title="NEXUS ZERO X Payment Service")



# Transaction request model
class TransferRequest(BaseModel):
    sender: str
    receiver: str
    amount: Decimal = Field(
        gt=0,
        max_digits=12,
        decimal_places=2
    )
    tx_id: str


# Check server status
@app.get("/health")
def health():
    return {"status": "running"}


# Check database connection
@app.get("/db-health")
def db_health():

    with psycopg.connect(
        **get_payment_settings().connection_kwargs()
    ) as conn:

        with conn.cursor() as cur:
            cur.execute("SELECT 1")
            result = cur.fetchone()

    return {
        "database": "connected",
        "result": result[0]
    }


# Execute financial transaction
@app.post("/transfer")
def create_transfer(request: TransferRequest):

    try:
        return transfer(
            request.sender,
            request.receiver,
            request.amount,
            request.tx_id
        )

    except DuplicateTransactionError as e:
        raise HTTPException(
            status_code=409,
            detail=str(e)
        )

    except ValueError as e:
        raise HTTPException(
            status_code=400,
            detail=str(e)
        )
