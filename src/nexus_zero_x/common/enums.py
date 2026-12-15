"""
Centralized static value Enums for Nexus Zero X.

All enums use ``str, Enum`` so they remain compatible with Pydantic v2
and compare equal to their plain-string values (e.g. ``HealthStatus.HEALTHY == "healthy"``).

Dynamic values (environment variables, secrets, runtime-generated data, file paths,
column names, numeric seeds, probability weights, format strings, SQL queries, etc.)
are intentionally NOT placed in Enums per project guidelines.
"""

from enum import Enum


# ---------------------------------------------------------------------------
# Service & health
# ---------------------------------------------------------------------------

class ServiceName(str, Enum):
    """Canonical service names used as defaults when SERVICE_NAME env var is unset."""

    LEDGER = "ledger-service"
    PAYMENT = "payment-service"


class HealthStatus(str, Enum):
    """Health check status values."""

    HEALTHY = "healthy"


# ---------------------------------------------------------------------------
# Simulation scenarios (transaction_state)
# ---------------------------------------------------------------------------

class TransactionScenario(str, Enum):
    """PaySim augmentation scenarios assigned to each transaction."""

    COMPLETED = "COMPLETED"
    PAYMENT_FAILED = "PAYMENT_FAILED"
    LEDGER_PENDING = "LEDGER_PENDING"
    UNCERTAIN = "UNCERTAIN"


# ---------------------------------------------------------------------------
# Service-specific statuses
# ---------------------------------------------------------------------------

class PaymentStatus(str, Enum):
    """Payment service status values."""

    SUCCEEDED = "SUCCEEDED"
    FAILED = "FAILED"
    UNKNOWN = "UNKNOWN"


class LedgerStatus(str, Enum):
    """Ledger service status values."""

    POSTED = "POSTED"
    NOT_CREATED = "NOT_CREATED"
    PENDING = "PENDING"
    UNKNOWN = "UNKNOWN"


# ---------------------------------------------------------------------------
# Failure types
# ---------------------------------------------------------------------------

class FailureType(str, Enum):
    """Injected failure types used during augmentation."""

    PAYMENT_SERVICE_ERROR = "PAYMENT_SERVICE_ERROR"
    LEDGER_POSTING_FAILURE = "LEDGER_POSTING_FAILURE"
    NETWORK_TIMEOUT = "NETWORK_TIMEOUT"


# ---------------------------------------------------------------------------
# Service node identifiers
# ---------------------------------------------------------------------------

class ServiceNode(str, Enum):
    """Mock service node identifiers used during augmentation."""

    PAYMENT_01 = "payment-01"
    PAYMENT_02 = "payment-02"
    LEDGER_01 = "ledger-01"
    LEDGER_02 = "ledger-02"


# ---------------------------------------------------------------------------
# Database CHECK-constrained statuses (schema.sql)
# ---------------------------------------------------------------------------

class TransactionStatus(str, Enum):
    """Valid transaction.status values enforced by the database CHECK constraint."""

    PENDING = "PENDING"
    PROCESSING = "PROCESSING"
    COMPLETED = "COMPLETED"
    FAILED = "FAILED"
    UNCERTAIN = "UNCERTAIN"


class LedgerEntryType(str, Enum):
    """Valid ledger_entries.entry_type values enforced by the database CHECK constraint."""

    DEBIT = "DEBIT"
    CREDIT = "CREDIT"


class AuditSeverity(str, Enum):
    """Valid audit_logs.severity values enforced by the database CHECK constraint."""

    INFO = "INFO"
    WARNING = "WARNING"
    ERROR = "ERROR"
    CRITICAL = "CRITICAL"


class RecoveryStatus(str, Enum):
    """Valid recovery_records.status values enforced by the database CHECK constraint."""

    PROPOSED = "PROPOSED"
    VALIDATED = "VALIDATED"
    REJECTED = "REJECTED"
    APPLIED = "APPLIED"
    FAILED = "FAILED"


class ClassificationType(str, Enum):
    """Canonical transaction classifications produced by the recovery agent."""

    HEALTHY = "HEALTHY"
    PAYMENT_FAILURE = "PAYMENT_FAILURE"
    LEDGER_FAILURE = "LEDGER_FAILURE"
    UNCERTAIN = "UNCERTAIN"
    INCONSISTENT = "INCONSISTENT"
    UNKNOWN = "UNKNOWN"

class RecoveryAction(str, Enum):
    """Actions the recovery agent may recommend."""
    MARK_COMPLETED = "MARK_COMPLETED"
    RESTORE_MISSING_LEDGER = "RESTORE_MISSING_LEDGER"
    NO_ACTION = "NO_ACTION"
    POST_LEDGER_ENTRY = "POST_LEDGER_ENTRY"
    VERIFY_PAYMENT_STATUS = "VERIFY_PAYMENT_STATUS"
    MANUAL_REVIEW = "MANUAL_REVIEW"

class AgentMessage(str, Enum):
    """Centralized messages used by the recovery agent."""

    MISSING_TRANSACTION_ID = "Missing transaction_id in agent state."
    TRANSACTION_NOT_FOUND = "Transaction not found: {transaction_id}"
    MISSING_CLASSIFICATION = "Cannot propose recovery without classification."

    HEALTHY_TRANSACTION = (
        "Transaction is consistent; no recovery is needed."
    )
    PAYMENT_FAILED = (
        "Payment failed and no ledger entry was created."
    )
    LEDGER_POSTING_PENDING = (
        "Payment succeeded but ledger posting is pending."
    )
    PAYMENT_OUTCOME_UNKNOWN = (
        "Payment outcome must be verified before any recovery attempt."
    )
    INCONSISTENT_TRANSACTION = (
        "Transaction statuses are inconsistent and require investigation."
    )
    UNKNOWN_CLASSIFICATION = (
        "Transaction classification is unknown."
    )


# ---------------------------------------------------------------------------
# Slack / n8n approval API
# ---------------------------------------------------------------------------

class ApprovalAPIStatus(str, Enum):
    """External human approval API statuses."""

    APPROVED = "APPROVED"
    REJECTED = "REJECTED"
    PENDING = "PENDING"
    NO_DECISION = "NO_DECISION"
    EXPIRED = "EXPIRED"
    CONFLICT = "CONFLICT"

    NOT_CONFIGURED = "NOT_CONFIGURED"
    INVALID_CONFIGURATION = "INVALID_CONFIGURATION"
    INVALID_REQUEST = "INVALID_REQUEST"
    INVALID_RESPONSE = "INVALID_RESPONSE"
    INVALID_DECISION = "INVALID_DECISION"
    UNAVAILABLE = "UNAVAILABLE"


class ApprovalSource(str, Enum):
    """Human approval evidence sources."""

    SLACK = "slack"
    N8N_SLACK = "n8n_slack"


class ApprovalHeader(str, Enum):
    """Authentication headers for the approval API."""

    AGENT_READ = "X-Nexus-Agent-Token"
    ORCHESTRATOR = "X-Nexus-Approval-Token"

class SlackBridgeStatus(str, Enum):
    """Internal approval bridge operation statuses."""

    CONNECTED = "CONNECTED"
    SUBMISSION_UNKNOWN = "SUBMISSION_UNKNOWN"
    DATABASE_ERROR = "DATABASE_ERROR"


class AgentCapability(str, Enum):
    INVESTIGATE = "investigate_transaction"
    FINANCIAL_EVIDENCE = "inspect_ledger_and_recovery"
    OPERATIONAL_EVIDENCE = "inspect_service_errors"
    HUMAN_STATUS = "inspect_human_approval"
    REQUEST = "request_recovery"


class PlanTaskStatus(str, Enum):
    PENDING = "PENDING"
    RETURNED = "RETURNED"
    ERROR = "ERROR"
