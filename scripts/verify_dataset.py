"""Read-only integrity checks of the shipped PaySim CSVs. No database writes."""
import csv
import hashlib
import json
from collections import Counter
from datetime import datetime
from decimal import Decimal
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def verify(root=ROOT):
    raw_path = root / "data/raw/transactions_subset.csv"
    augmented_path = root / "data/processed/paysim_augmented.csv"
    with raw_path.open(newline="", encoding="utf-8") as f:
        reader = csv.DictReader(f)
        fields = reader.fieldnames
        raw = list(reader)
    with augmented_path.open(newline="", encoding="utf-8") as f:
        augmented = list(csv.DictReader(f))
    assert raw and augmented, "Empty dataset"
    assert all(x["is_generated_transaction"] in ("True", "False") for x in augmented)
    originals = [x for x in augmented if x["is_generated_transaction"] == "False"]
    generated = [x for x in augmented if x["is_generated_transaction"] == "True"]
    assert Counter(tuple(x[k] for k in fields) for x in raw) == Counter(tuple(x[k] for k in fields) for x in originals), "Raw PaySim fields differ"
    for key in ("transaction_id", "idempotency_key", "correlation_id"):
        vals = [x[key] for x in augmented]
        assert all(vals) and len(set(vals)) == len(vals), f"Missing or duplicate {key}"
    status_pairs = {"COMPLETED": ("SUCCEEDED", "POSTED"), "PAYMENT_FAILED": ("FAILED", "NOT_CREATED"), "LEDGER_PENDING": ("SUCCEEDED", "PENDING"), "UNCERTAIN": ("UNKNOWN", "UNKNOWN")}
    for row in augmented:
        value = Decimal(row["amount"])
        assert value.is_finite() and value > 0, "Invalid amount"
        assert row["is_synthetic"] == "True", "Unexpected non-synthetic row"
        assert (row["payment_service_status"], row["ledger_service_status"]) == status_pairs[row["transaction_state"]], "Status pair mismatch"
        datetime.fromisoformat(row["simulation_timestamp"].replace("Z", "+00:00"))
    ids = {row["transaction_id"] for row in augmented}
    nonexistent = "NEXUS-NONEXISTENT-CHECK"
    assert nonexistent not in ids
    return {"raw_rows": len(raw), "augmented_rows": len(augmented), "original_rows": len(originals), "generated_rows": len(generated), "scenarios": dict(Counter(x["transaction_state"] for x in augmented)), "sample_original": originals[0]["transaction_id"] if originals else None, "sample_generated": generated[0]["transaction_id"] if generated else None, "nonexistent_in_csv": nonexistent, "raw_sha256": hashlib.sha256(raw_path.read_bytes()).hexdigest(), "augmented_sha256": hashlib.sha256(augmented_path.read_bytes()).hexdigest(), "csv_integrity": "PASS", "database_availability": "NOT_TESTED"}


if __name__ == "__main__":
    print(json.dumps(verify(), indent=2))
