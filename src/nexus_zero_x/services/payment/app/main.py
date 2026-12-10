from fastapi import FastAPI
from pydantic import BaseModel

from nexus_zero_x.common.enums import HealthStatus, ServiceName
from nexus_zero_x.core.config import settings

app = FastAPI(title="Nexus Zero X - Payment Service")


class HealthResponse(BaseModel):
    service: str
    status: str


@app.get("/health", response_model=HealthResponse)
async def health():
    return HealthResponse(
        service=settings.service_name or ServiceName.PAYMENT,
        status=HealthStatus.HEALTHY,
    )

