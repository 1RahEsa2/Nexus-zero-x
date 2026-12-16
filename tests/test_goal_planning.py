"""Offline tests of the actual planner schema, scheduling and safety preflight."""
import json
import unittest

from nexus_zero_x.agent.planning import (
    TaskPlan, candidate_action, check_calls, parse_plan, ready_capabilities, validate_plan,
    retain_eligible_request,
)
from nexus_zero_x.common.enums import AgentCapability as C, RecoveryAction
from nexus_zero_x.core.config import AgentRuntimeSettings

I, F, S, H, R = (c.value for c in C)


def task(name, *deps):
    return {"capability": name, "objective": f"fixture objective {name}", "depends_on": list(deps)}


def plan(*tasks):
    return {"rationale": "fixture plan", "tasks": list(tasks)}


def returned(data):
    return {"status": "RETURNED", "data": data}


def fixtures(scenario="RESTORE_MISSING_LEDGER"):
    tx = {"transaction_id": "fixture-1", "sender_id": "A", "receiver_id": "B", "amount": "25.00", "status": "PROCESSING", "payment_service_status": "SUCCEEDED", "ledger_service_status": "PENDING", "is_synthetic": True}
    ledger = {"transaction_id": "fixture-1", "payment_receipt": {"transaction_id": "fixture-1", "sender_id": "A", "receiver_id": "B", "amount": "25.00", "executed_at": "2026-01-01T00:00:00Z"}, "ledger_entries": [{"account_id": "A", "entry_type": "DEBIT", "amount": "25.00"}], "recovery_records": []}
    if scenario == "MARK_COMPLETED":
        tx["ledger_service_status"] = "POSTED"
        ledger["ledger_entries"].append({"account_id": "B", "entry_type": "CREDIT", "amount": "25.00"})
    return {I: returned({"found": True, "transaction": tx}), F: returned(ledger), S: returned({"status": "SUCCESS", "source": "Sentry REST API"}), H: returned({"status": "NO_DECISION", "source": "n8n_slack", "execution_authorized": False})}


class GoalPlanningTests(unittest.TestCase):
    def test_dynamic_initial_plan_limits_ready_tools(self):
        p = parse_plan(json.dumps(plan(task(I), task(F, I), task(S, I), task(H, I), task(R, F, S, H))), {})
        self.assertEqual(ready_capabilities(p, {}), {I})
        self.assertEqual(ready_capabilities(p, {I: fixtures()[I]}), {F, S, H})

    def test_different_plans_change_eligible_tools(self):
        results = {I: fixtures()[I]}
        a = parse_plan(json.dumps(plan(task(F, I), task(H, F))), results)
        b = parse_plan(json.dumps(plan(task(F, I), task(H, I))), results)
        self.assertEqual(ready_capabilities(a, results), {F})
        self.assertEqual(ready_capabilities(b, results), {F, H})

    def test_adaptation_removes_unsupported_request(self):
        results = fixtures()
        results[F]["data"]["ledger_entries"][0]["amount"] = "99"
        self.assertIsNone(candidate_action(results))
        self.assertEqual(ready_capabilities(plan(task(R)), results), set())
        p = parse_plan(json.dumps(plan()), results)
        self.assertEqual(p["tasks"], [])

    def test_supported_missing_ledger(self):
        self.assertEqual(candidate_action(fixtures()), RecoveryAction.RESTORE_MISSING_LEDGER)

    def test_supported_mark_completed(self):
        self.assertEqual(candidate_action(fixtures("MARK_COMPLETED")), RecoveryAction.MARK_COMPLETED)

    def test_healthy(self):
        r = fixtures("MARK_COMPLETED")
        r[I]["data"]["transaction"]["status"] = "COMPLETED"
        self.assertIsNone(candidate_action(r))

    def test_not_found(self):
        r = {I: returned({"found": False})}
        self.assertEqual(ready_capabilities(plan(task(F), task(R)), r), set())
        self.assertEqual(parse_plan(json.dumps(plan()), r)["tasks"], [])

    def test_uncertain_failed_nonsynthetic(self):
        for field, value in [("status", "UNCERTAIN"), ("status", "FAILED"), ("is_synthetic", False), ("payment_service_status", "UNKNOWN")]:
            r = fixtures()
            r[I]["data"]["transaction"][field] = value
            self.assertIsNone(candidate_action(r))

    def test_missing_receipt(self):
        r = fixtures()
        r[F]["data"]["payment_receipt"] = None
        self.assertIsNone(candidate_action(r))

    def test_conflicting_receipt_and_duplicate(self):
        r = fixtures()
        r[F]["data"]["payment_receipt"]["receiver_id"] = "C"
        self.assertIsNone(candidate_action(r))
        r = fixtures()
        r[F]["data"]["ledger_entries"] *= 2
        self.assertIsNone(candidate_action(r))

    def test_applied_recovery_blocks_repetition(self):
        r = fixtures()
        r[F]["data"]["recovery_records"] = [{"status": "APPLIED"}]
        self.assertIsNone(candidate_action(r))
        r = fixtures()
        r[R] = returned({"status": "REQUESTED"})
        self.assertEqual(ready_capabilities(plan(task(R)), r), set())

    def test_external_calls_required_before_request(self):
        r = fixtures()
        p = plan(task(R, F, S, H))
        self.assertEqual(ready_capabilities(p, r), {R})
        for missing in (S, H, F):
            incomplete = dict(r)
            del incomplete[missing]
            self.assertEqual(ready_capabilities(p, incomplete), set())

    def test_rejected_or_conflicting_human_status(self):
        for status in ("REJECTED", "CONFLICT"):
            r = fixtures()
            r[H]["data"]["status"] = status
            self.assertNotIn(R, ready_capabilities(plan(task(R)), r))

    def test_unavailable_external_api_is_not_approval(self):
        r = fixtures()
        r[H]["data"] = {"status": "UNAVAILABLE"}
        r[S]["data"] = {"status": "UNAVAILABLE"}
        # A request is not execution; downstream approval still required.
        self.assertEqual(ready_capabilities(plan(task(R)), r), {R})
        self.assertIsNone(r[H]["data"].get("execution_authorized"))

    def test_invalid_or_unplanned_tool_call(self):
        for call in ({"name": "execute_recovery", "id": "x", "args": {}}, {"name": F, "id": "x", "args": {}}, {"name": I, "id": "x", "args": {"transaction_id": "other"}}):
            with self.assertRaises(ValueError):
                check_calls([call], {I}, {})

    def test_wrong_recovery_action(self):
        r = fixtures()
        with self.assertRaises(ValueError):
            check_calls([{"name": R, "id": "x", "args": {"action": "MARK_COMPLETED"}}], {R}, r)
        check_calls([{"name": R, "id": "x", "args": {"action": "RESTORE_MISSING_LEDGER"}}], {R}, r)

    def test_duplicate_cyclic_malformed_plans(self):
        invalid = [plan(task(I), task(F), task(F)), plan(task(I, F), task(F, I)), plan(task(I), task(F, "unknown")), plan(task(I)), plan(task(I), task(F), task(R))]
        for p in invalid:
            with self.assertRaises(ValueError):
                parse_plan(json.dumps(p), {})
        with self.assertRaises(ValueError):
            parse_plan("not JSON", {})

    def test_request_dependencies_must_precede_request(self):
        with self.assertRaises(ValueError):
            parse_plan(json.dumps(plan(task(I), task(F, R), task(S), task(H), task(R))), {})

    def test_investigation_only(self):
        with self.assertRaises(ValueError):
            validate_plan(TaskPlan.model_validate(plan(task(I), task(F), task(S), task(H), task(R))), {}, allow_request=False)

    def test_pending_requires_ledger_service(self):
        r = {I: fixtures()[I]}
        with self.assertRaises(ValueError):
            check_calls([{"name": S, "id": "x", "args": {"service_name": "payment"}}], {S}, r)
        check_calls([{"name": S, "id": "x", "args": {"service_name": "ledger"}}], {S}, r)

    def test_retain_eligible_request_only(self):
        previous = plan(task(R, F, S, H))
        r = fixtures()
        retained = retain_eligible_request(plan(), previous, r, allow_request=True)
        self.assertEqual(ready_capabilities(retained, r), {R})
        self.assertEqual(retain_eligible_request(plan(), plan(), r, allow_request=True)["tasks"], [])
        self.assertEqual(retain_eligible_request(plan(), previous, r, allow_request=False)["tasks"], [])
        for missing in (I, F, S, H):
            incomplete = dict(r)
            del incomplete[missing]
            self.assertEqual(retain_eligible_request(plan(), previous, incomplete, allow_request=True)["tasks"], [])
        for status in ("REJECTED", "CONFLICT"):
            blocked = fixtures()
            blocked[H]["data"]["status"] = status
            self.assertEqual(retain_eligible_request(plan(), previous, blocked, allow_request=True)["tasks"], [])
        r[R] = returned({"status": "FAILED"})
        self.assertEqual(retain_eligible_request(plan(), previous, r, allow_request=True)["tasks"], [])

    def test_configurable_budget(self):
        s = AgentRuntimeSettings()
        import os
        self.assertEqual(s.max_llm_iterations, int(os.environ.get("MAX_LLM_ITERATIONS", "12")))
        self.assertEqual(AgentRuntimeSettings(max_llm_iterations=8).max_llm_iterations, 8)
        self.assertGreaterEqual(s.recursion_limit, 2 * s.max_llm_iterations + 2)
        self.assertEqual(AgentRuntimeSettings(max_llm_iterations=12).max_llm_iterations, 12)


if __name__ == "__main__":
    unittest.main()
