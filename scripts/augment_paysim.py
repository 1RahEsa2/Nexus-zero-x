"""
ransforming the original PaySim dataset into an augmented dataset
that simulates payment-system operations and failures for Nexus Zero X.
"""

from pathlib import Path

import numpy as np
import pandas as pd

from nexus_zero_x.common.enums import (
    FailureType,
    LedgerStatus,
    PaymentStatus,
    ServiceNode,
    TransactionScenario,
)


# --------------------------------------------------
# Configuration
# --------------------------------------------------

INPUT_FILE = Path("data/raw/transactions_subset.csv")
OUTPUT_FILE = Path("data/processed/paysim_augmented.csv")

RANDOM_SEED = 42

SIMULATION_START = pd.Timestamp("2026-01-01T00:00:00Z")


# --------------------------------------------------
# Load and validate source data
# --------------------------------------------------

def load_data() -> pd.DataFrame:
    if not INPUT_FILE.exists():
        raise FileNotFoundError(f"Input file not found: {INPUT_FILE}")

    df = pd.read_csv(INPUT_FILE)

    if df.empty:
        raise ValueError("The input CSV is empty.")

    required_columns = ["step"]

    missing_columns = [
        col for col in required_columns if col not in df.columns
    ]

    if missing_columns:
        raise ValueError(f"Missing required columns: {missing_columns}")

    df["step"] = pd.to_numeric(df["step"], errors="coerce")

    if df["step"].isna().any():
        raise ValueError("Column 'step' contains missing or invalid values.")

    if (df["step"] < 0).any():
        raise ValueError("Column 'step' cannot contain negative values.")

    return df


# --------------------------------------------------
# Generate operational metadata
# --------------------------------------------------

def augment_data(df: pd.DataFrame) -> pd.DataFrame:
    rng = np.random.default_rng(RANDOM_SEED)

    result = df.copy()
    row_count = len(result)

    # Deterministic identifiers
    transaction_ids = [
        f"PS-{i:06d}" for i in range(1, row_count + 1)
    ]

    result["transaction_id"] = transaction_ids

    result["idempotency_key"] = [
        f"idem-{transaction_id}" for transaction_id in transaction_ids
    ]

    result["correlation_id"] = [
        f"corr-{transaction_id}" for transaction_id in transaction_ids
    ]

    # Assign simulation scenarios
    scenarios = rng.choice(
        [
            TransactionScenario.COMPLETED.value, #Payment succeeded, ledger posted. No recovery needed.
            TransactionScenario.PAYMENT_FAILED.value, #Payment failed, ledger entry not created.
            TransactionScenario.LEDGER_PENDING.value, #Payment succeeded, but ledger posting is pending.
            TransactionScenario.UNCERTAIN.value, #A timeout occurred; actual payment and ledger outcomes are unknown.
        ],
        size=row_count,
        p=[0.80, 0.05, 0.10, 0.05],
    )

    payment_status = []
    ledger_status = []
    failure_types = []
    recovery_required = []

    for scenario in scenarios:

        if scenario == TransactionScenario.COMPLETED.value:
            payment_status.append(PaymentStatus.SUCCEEDED)
            ledger_status.append(LedgerStatus.POSTED)
            failure_types.append(None)
            recovery_required.append(False)

        elif scenario == TransactionScenario.PAYMENT_FAILED.value:
            payment_status.append(PaymentStatus.FAILED)
            ledger_status.append(LedgerStatus.NOT_CREATED)
            failure_types.append(FailureType.PAYMENT_SERVICE_ERROR)
            recovery_required.append(False)

        elif scenario == TransactionScenario.LEDGER_PENDING.value:
            payment_status.append(PaymentStatus.SUCCEEDED)
            ledger_status.append(LedgerStatus.PENDING)
            failure_types.append(FailureType.LEDGER_POSTING_FAILURE)
            recovery_required.append(True)

        else:
            # Observed status is unknown because of a timeout.
            payment_status.append(PaymentStatus.UNKNOWN)
            ledger_status.append(LedgerStatus.UNKNOWN)
            failure_types.append(FailureType.NETWORK_TIMEOUT)
            recovery_required.append(True)

    result["transaction_state"] = scenarios
    result["payment_service_status"] = payment_status
    result["ledger_service_status"] = ledger_status

    # Service instances
    result["payment_service_node"] = rng.choice(
        [
            ServiceNode.PAYMENT_01.value,
            ServiceNode.PAYMENT_02.value,
        ],
        size=row_count,
    )

    result["ledger_service_node"] = rng.choice(
        [
            ServiceNode.LEDGER_01.value,
            ServiceNode.LEDGER_02.value,
        ],
        size=row_count,
    )

    # Retry metadata
    result["retry_count"] = [
        0 if scenario == TransactionScenario.COMPLETED.value
        else int(rng.integers(0, 3))
        for scenario in scenarios
    ]

    # A failure was injected for every non-completed scenario.
    result["failure_injected"] = scenarios != TransactionScenario.COMPLETED.value

    result["failure_type"] = failure_types

    # Duplicate scenarios will be introduced in a later stage.
    result["duplicate_of"] = None

    result["recovery_required"] = recovery_required

    # PaySim is itself a synthetic dataset.
    result["is_synthetic"] = True

    # No additional transaction rows have been generated yet.
    result["is_generated_transaction"] = False

    # Generate simulated timestamps.
    result["simulation_timestamp"] = (
        SIMULATION_START
        + pd.to_timedelta(result["step"], unit="h")
    ).dt.strftime("%Y-%m-%dT%H:%M:%SZ")

    return result


# --------------------------------------------------
# Save and report
# --------------------------------------------------

def main() -> None:
    df = load_data()

    augmented = augment_data(df)

    OUTPUT_FILE.parent.mkdir(parents=True, exist_ok=True)

    augmented.to_csv(OUTPUT_FILE, index=False)

    print("\nAugmentation completed successfully.")
    print(f"Original rows: {len(df)}")
    print(f"Augmented rows: {len(augmented)}")
    print(f"Total columns: {len(augmented.columns)}")
    print(f"Output: {OUTPUT_FILE}")

    print("\nTransaction states:")
    print(augmented["transaction_state"].value_counts())

    print("\nRecovery-required transactions:")
    print(augmented["recovery_required"].sum())

    print("\nFailure-injected transactions:")
    print(augmented["failure_injected"].sum())

    print("\nMissing values in added metadata:")
    metadata_columns = [
        "transaction_id",
        "idempotency_key",
        "correlation_id",
        "transaction_state",
        "payment_service_status",
        "ledger_service_status",
        "payment_service_node",
        "ledger_service_node",
        "retry_count",
        "failure_injected",
        "failure_type",
        "duplicate_of",
        "recovery_required",
        "is_synthetic",
        "is_generated_transaction",
        "simulation_timestamp",
    ]

    print(augmented[metadata_columns].isna().sum())


if __name__ == "__main__":
    main()
