from fastapi import FastAPI
from pydantic import BaseModel
import os

app = FastAPI(title="Nexus Zero X - Payment Service")


class HealthResponse(BaseModel):
    service: str
    status: str


@app.get("/health", response_model=HealthResponse)
async def health():
    return HealthResponse(
        service=os.getenv("SERVICE_NAME", "payment-service"),
        status="healthy",
    )