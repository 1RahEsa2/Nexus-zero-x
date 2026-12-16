"""Exercise safe retries with controlled model outputs; no external I/O."""
import json
import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch
from langchain_core.messages import AIMessage
from nexus_zero_x.agent.nodes import plan_incident, reason_about_incident
from test_goal_planning import I, F, S, H, R, plan, task, fixtures


class GoalRetryTests(unittest.IsolatedAsyncioTestCase):
    def state(self, **kwargs):
        return {"goal": "Investigate evidence", "transaction_id": "fixture-1", "tool_results": {},
                "agent_iterations": 0, "allow_recovery_request": True, "messages": [], **kwargs}

    def model(self, *responses):
        mock = SimpleNamespace(ainvoke=AsyncMock(side_effect=responses))
        mock.bind_tools = lambda tools: mock
        return mock

    async def test_planner_corrects_invalid_dependencies(self):
        model = self.model(AIMessage(content=json.dumps(plan(task(I), task(F, "inspect_service_errors")))),
                           AIMessage(content=json.dumps(plan(task(I), task(F, I)))))
        with patch("nexus_zero_x.agent.nodes.get_llm", return_value=model):
            result = await plan_incident(self.state())
        self.assertEqual(result["agent_iterations"], 2)
        self.assertFalse(result.get("planning_failed"))
        self.assertIn("Invalid plan dependencies", model.ainvoke.call_args.args[0][-1].content)

    async def test_invalid_plan_stays_blocked(self):
        invalid = AIMessage(content=json.dumps(plan(task(I))))
        model = self.model(invalid, invalid)
        with patch("nexus_zero_x.agent.nodes.get_llm", return_value=model):
            result = await plan_incident(self.state())
        self.assertTrue(result["planning_failed"])
        self.assertEqual(result["agent_iterations"], 2)
        self.assertIn("Financial evidence is mandatory", result["errors"][0])
        self.assertNotIn("task_plan", result)

    async def test_reasoning_rejects_wrong_tool_and_corrects(self):
        bad = AIMessage(content="", tool_calls=[{"name": R, "args": {"action": "MARK_COMPLETED"}, "id": "bad", "type": "tool_call"}])
        good = AIMessage(content="", tool_calls=[{"name": I, "args": {}, "id": "good", "type": "tool_call"}])
        model = self.model(bad, good)
        with patch("nexus_zero_x.agent.nodes.get_llm", return_value=model):
            result = await reason_about_incident(self.state(task_plan=plan(task(I), task(F, I))))
        self.assertEqual(result["agent_iterations"], 2)
        self.assertEqual(result["messages"], [good])
        self.assertNotIn("reasoning_failed", result)

    async def test_reasoning_retry_provider_failure_does_not_forward_rejected_call(self):
        bad = AIMessage(content="", tool_calls=[{"name": R, "args": {"action": "MARK_COMPLETED"}, "id": "bad", "type": "tool_call"}])
        model = self.model(bad, RuntimeError("do not expose this"))
        with patch("nexus_zero_x.agent.nodes.get_llm", return_value=model):
            result = await reason_about_incident(self.state(task_plan=plan(task(I), task(F, I))))
        self.assertTrue(result["reasoning_failed"])
        self.assertNotIn("messages", result)
        self.assertNotIn("do not expose this", str(result))

    async def test_last_turn_never_permits_recovery(self):
        from nexus_zero_x.core.config import AgentRuntimeSettings
        limit = AgentRuntimeSettings().max_llm_iterations
        bad = AIMessage(content="", tool_calls=[{"name": R, "args": {"action": "MARK_COMPLETED"}, "id": "bad", "type": "tool_call"}])
        model = self.model(bad)
        with patch("nexus_zero_x.agent.nodes.get_llm", return_value=model):
            result = await reason_about_incident(self.state(agent_iterations=limit - 1, task_plan=plan(task(I), task(F, I))))
        self.assertTrue(result["reasoning_failed"])
        self.assertEqual(result["agent_iterations"], limit)
        self.assertNotIn("messages", result)

    async def test_text_fallback_respects_final_turn_and_read_only(self):
        from nexus_zero_x.core.config import get_agent_settings
        limit = get_agent_settings().max_llm_iterations
        for flags in ({"agent_iterations": limit - 1}, {"allow_recovery_request": False}):
            with self.subTest(flags=flags):
                model = self.model(AIMessage(content="<tool_call>request_recovery</tool_call>"))
                with patch("nexus_zero_x.agent.nodes.get_llm", return_value=model):
                    result = await reason_about_incident(self.state(
                        task_plan=plan(task(R, F, S, H)), tool_results=fixtures(), **flags))
                self.assertFalse(result["messages"][0].tool_calls)

    async def test_wrong_structured_request_is_not_replaced_by_fallback(self):
        bad = AIMessage(content="", tool_calls=[{"name": R, "args": {"action": "MARK_COMPLETED"}, "id": "bad", "type": "tool_call"}])
        model = self.model(bad, bad)
        with patch("nexus_zero_x.agent.nodes.get_llm", return_value=model):
            result = await reason_about_incident(self.state(
                task_plan=plan(task(R, F, S, H)), tool_results=fixtures()))
        self.assertTrue(result["reasoning_failed"])
        self.assertNotIn("messages", result)
