
from pathlib import Path

import numpy as np
import pandas as pd


# --------------------------------------------------
# Configuration
# --------------------------------------------------

INPUT_FILE = Path("data/raw/transactions_subset.csv")
OUTPUT_FILE = Path("data/processed/paysim_augmented.csv")

RANDOM_SEED = 42

# All timestamps are simulated, not actual transaction dates.
SIMULATION_START = pd.Timestamp("2026-01-01T00:00:00Z")


# --------------------------------------------------
# Load source data
# --------------------------------------------------

def load_data() -> pd.DataFrame:
    if not INPUT_FILE.exists():
        raise FileNotFoundError(
            f"Input file not found: {INPUT_FILE}"
        )

    df = pd.read_csv(INPUT_FILE)

    if df.empty:
        raise ValueError("The input CSV is empty.")

    if "step" not in df.columns:
        raise ValueError(
            "Expected PaySim column 'step' was not found."
        )

    return df


# --------------------------------------------------
# Generate operational metadata
# --------------------------------------------------

def augment_data(df: pd.DataFrame) -> pd.DataFrame:
    rng = np.random.default_rng(RANDOM_SEED)

    result = df.copy()
    row_count = len(result)

    # Unique, deterministic IDs based on row position.
    transaction_ids = [
        f"PS-{i:06d}" for i in range(1, row_count + 1)
    ]

    result["transaction_id"] = transaction_ids
    result["idempotency_key"] = [
        f"idem-{transaction_id}"
        for transaction_id in transaction_ids
    ]
    result["correlation_id"] = [
        f"corr-{transaction_id}"
        for transaction_id in transaction_ids
    ]

    # Assign operational scenarios.
    # These probabilities are simulation assumptions,
    # not probabilities inferred from PaySim.
    scenarios = rng.choice(
        [
            "COMPLETED",
            "PAYMENT_FAILED",
            "LEDGER_PENDING",
            "UNCERTAIN",
        ],
        size=row_count,
        p=[0.80, 0.05, 0.10, 0.05],
    )

    payment_status = []
    ledger_status = []
    failure_types = []
    recovery_required = []

    for scenario in scenarios:
        if scenario == "COMPLETED":
            payment_status.append("SUCCEEDED")
            ledger_status.append("POSTED")
            failure_types.append(None)
            recovery_required.append(False)

        elif scenario == "PAYMENT_FAILED":
            payment_status.append("FAILED")
            ledger_status.append("NOT_CREATED")
            failure_types.append("PAYMENT_SERVICE_ERROR")
            recovery_required.append(False)

        elif scenario == "LEDGER_PENDING":
            payment_status.append("SUCCEEDED")
            ledger_status.append("PENDING")
            failure_types.append("LEDGER_POSTING_FAILURE")
            recovery_required.append(True)

        else:  # UNCERTAIN
            payment_status.append("UNKNOWN")
            ledger_status.append("UNKNOWN")
            failure_types.append("NETWORK_TIMEOUT")
            recovery_required.append(True)

    result["transaction_state"] = scenarios
    result["payment_service_status"] = payment_status
    result["ledger_service_status"] = ledger_status

    # Simulated service instances.
    result["payment_service_node"] = rng.choice(
        ["payment-01", "payment-02"],
        size=row_count,
    )

    result["ledger_service_node"] = rng.choice(
        ["ledger-01", "ledger-02"],
        size=row_count,
    )

    # Operational metadata.
    result["retry_count"] = [
        0 if scenario == "COMPLETED"
        else int(rng.integers(0, 3))
        for scenario in scenarios
    ]

    result["failure_injected"] = [
        scenario != "COMPLETED"
        for scenario in scenarios
    ]

    result["failure_type"] = failure_types

    # We are not creating duplicate rows in this stage.
    # Duplicate scenarios can be added in a later test dataset.
    result["duplicate_of"] = None

    result["recovery_required"] = recovery_required

    # Original PaySim transactions are not synthetic.
    result["is_synthetic"] = False

    # PaySim's step represents an hourly simulation step.
    result["simulation_timestamp"] = (
        SIMULATION_START
        + pd.to_timedelta(result["step"], unit="h")
    ).astype(str)

    return result


# --------------------------------------------------
# Save and report
# --------------------------------------------------

def main() -> None:
    OUTPUT_FILE.parent.mkdir(parents=True, exist_ok=True)

    df = load_data()
    augmented = augment_data(df)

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
        "simulation_timestamp",
    ]

    print(augmented[metadata_columns].isna().sum())


if __name__ == "__main__":
    main()
