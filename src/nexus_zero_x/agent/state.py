
"""Shared state and validated data models for the recovery agent."""

from datetime import datetime
from decimal import Decimal
from operator import add
from typing import Annotated, Any, TypedDict

from pydantic import BaseModel, ConfigDict, Field

from nexus_zero_x.common.enums import (
    AuditSeverity,
    ClassificationType,
    FailureType,
    LedgerStatus,
    PaymentStatus,
    TransactionScenario,
    TransactionStatus,
    RecoveryAction
)


class InvestigationInput(BaseModel):
    """Validated input required to start a transaction investigation."""

    # Prevent passing any field not define in the model 
    model_config = ConfigDict(extra="forbid")

    transaction_id: str = Field(min_length=1)
    incident_id: str | None = None
    correlation_id: str | None = None


class TransactionSnapshot(BaseModel):
    """Validated snapshot of the transaction data retrieved from the database."""

    model_config = ConfigDict(extra="forbid")

    transaction_id: str
    sender_id: str
    receiver_id: str
    amount: Decimal
    status: TransactionStatus

    correlation_id: str | None = None
    simulation_scenario: TransactionScenario | None = None

    payment_service_status: PaymentStatus | None = None
    ledger_service_status: LedgerStatus | None = None

    retry_count: int = Field(default=0, ge=0)
    failure_injected: bool = False
    failure_type: FailureType | None = None
    recovery_required: bool = False


class AuditEvent(BaseModel):
    """Normalized audit event retrieved during transaction investigation."""

    model_config = ConfigDict(extra="forbid")

    service_name: str
    event_type: str
    severity: AuditSeverity
    actor: str | None = None
    message: str
    details: dict[str, Any] = Field(default_factory=dict)
    created_at: datetime


class ClassificationResult(BaseModel):
    """Validated result of the transaction classification step."""

    model_config = ConfigDict(extra="forbid")

    classification: ClassificationType
    recovery_required: bool
    reason: str = Field(min_length=1)


class RecoveryProposal(BaseModel):
    """A deterministic recovery recommendation awaiting review."""
    model_config = ConfigDict(extra="forbid")

    action: RecoveryAction
    reason: str = Field(min_length=1)
    requires_human_approval: bool



class RecoveryAgentState(TypedDict, total=False):
    """Shared state passed between LangGraph recovery workflow nodes."""

    transaction_id: str
    incident_id: str | None
    correlation_id: str | None

    transaction: TransactionSnapshot | None
    audit_events: Annotated[list[AuditEvent], add]

    classification: ClassificationResult | None
    recovery_proposal: RecoveryProposal | None
    errors: Annotated[list[str], add]



class SandboxSimulationRequest(BaseModel):
    """Request to simulate a proposed recovery action."""
    model_config = ConfigDict(extra="forbid")

    transaction_id: str = Field(min_length=1)
    action: RecoveryAction
    correlation_id: str | None = None


class InvariantResult(BaseModel):
    """Result of checking one financial invariant."""
    model_config = ConfigDict(extra="forbid")

    name: str
    passed: bool
    details: str


class SandboxSimulationResult(BaseModel):
    """Validated result returned by the sandbox."""
    model_config = ConfigDict(extra="forbid")

    simulation_id: str
    success: bool
    before_state: TransactionSnapshot | None = None
    after_state: TransactionSnapshot | None = None
    invariant_results: list[InvariantResult] = Field(
        default_factory=list
    )
    error: str | None = None
