
"""Shared state and validated data models for the recovery agent."""

from datetime import datetime
from decimal import Decimal
from operator import add
from typing import Annotated, Any, TypedDict

from langchain_core.messages import AnyMessage
from langgraph.graph.message import add_messages

from pydantic import BaseModel, ConfigDict, Field

from nexus_zero_x.common.enums import (
    AuditSeverity,
    ClassificationType,
    FailureType,
    LedgerStatus,
    PaymentStatus,
    TransactionScenario,
    TransactionStatus,
    RecoveryAction,
)


class InvestigationInput(BaseModel):
    """Validated input required to start a transaction investigation."""

    # Prevent passing any field not define in the model 
    model_config = ConfigDict(extra="forbid")

    transaction_id: str = Field(min_length=1)
    incident_id: str | None = None
    correlation_id: str | None = None



class TransactionSnapshot(BaseModel):
    """Complete transaction snapshot used for recovery investigation."""
    
    model_config = ConfigDict(extra="forbid")   

    # Core transaction information
    transaction_id: str
    sender_id: str
    receiver_id: str
    amount: Decimal
    status: TransactionStatus

    # Original PaySim information
    paysim_step: int | None = None
    paysim_type: str | None = None
    old_balance_orig: Decimal | None = None
    new_balance_orig: Decimal | None = None
    old_balance_dest: Decimal | None = None
    new_balance_dest: Decimal | None = None
    is_fraud: bool = False

    # Payment and Ledger information
    payment_service_status: PaymentStatus | None = None
    ledger_service_status: LedgerStatus | None = None

    # Idempotency and tracing
    idempotency_key: str | None = None
    correlation_id: str | None = None

    # Failure and retry information
    simulation_scenario: TransactionScenario | None = None
    failure_injected: bool = False
    failure_type: FailureType | None = None
    retry_count: int = 0
    recovery_required: bool = False

    # Service-node information
    payment_service_node: str | None = None
    ledger_service_node: str | None = None

    # Duplicate and dataset metadata
    duplicate_of: str | None = None
    is_synthetic: bool = True
    is_generated_transaction: bool = False

    # Timestamps
    simulation_timestamp: datetime | None = None
    created_at: datetime | None = None
    updated_at: datetime | None = None


class AuditEvent(BaseModel):
    """Normalized audit event retrieved during transaction investigation."""

    model_config = ConfigDict(extra="forbid")

    log_id: int
    transaction_id: str
    service_name: str
    event_type: str
    severity: AuditSeverity
    actor: str 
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
    goal: str
    task_plan: dict[str, Any]
    plan_history: Annotated[list[dict[str, Any]], add]
    tool_results: dict[str, dict[str, Any]]
    planning_failed: bool
    reasoning_failed: bool
    allow_recovery_request: bool

    posted_pair: bool
    transaction: TransactionSnapshot | None
    audit_events: Annotated[list[AuditEvent], add]

    classification: ClassificationResult | None
    recovery_proposal: RecoveryProposal | None
    errors: Annotated[list[str], add]

    messages: Annotated[list[AnyMessage], add_messages]
    agent_iterations: int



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
