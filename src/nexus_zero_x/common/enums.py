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

