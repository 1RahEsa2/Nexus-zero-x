
"""Integration test for transaction investigation and classification."""

import asyncio

from nexus_zero_x.agent.graph import recovery_graph


async def main() -> None:
    """Run the recovery graph against representative transactions."""
    transaction_ids = [
        "PS-000001",
        "PS-000003",
        "PS-000010",
        "PS-000020",
    ]

    for transaction_id in transaction_ids:
        result = await recovery_graph.ainvoke(
            {"transaction_id": transaction_id}
        )

        transaction = result.get("transaction")
        classification = result.get("classification")
        proposal = result.get("recovery_proposal")

        print(f"\nTransaction: {transaction_id}")

        if transaction is None:
            print("Investigation failed:", result.get("errors", []))
            continue

        print("Payment:", transaction.payment_service_status)
        print("Ledger:", transaction.ledger_service_status)
        print("Transaction status:", transaction.status)

        if classification:
            print("Classification:", classification.classification)
            print("Recovery required:", classification.recovery_required)
            print("Reason:", classification.reason)


        if proposal:
            print("Proposed action:", proposal.action)
            print("Reason:", proposal.reason)
            print("Requires approval:", proposal.requires_human_approval)


if __name__ == "__main__":
    asyncio.run(main())
