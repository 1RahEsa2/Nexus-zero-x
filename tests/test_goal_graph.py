"""Run with the project's locked LangGraph dependencies. All I/O is mocked.

This tests real StateGraph/ToolNode scheduling, not live LLM or external APIs.
"""
import asyncio
import json
import os
import unittest
from contextlib import ExitStack
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

# Dummy test values only; no real credentials are needed or printed.
os.environ.setdefault("AGENT_DB_USER", "offline-test")
os.environ.setdefault("AGENT_DB_PASSWORD", "offline-test")

from langchain_core.messages import AIMessage
from nexus_zero_x.agent.graph import run_goal
from test_goal_planning import fixtures, plan, task, I, F, S, H, R


class ScriptedLLM:
    """Provider double: plans based on actual returned evidence, then uses ready tools."""
    def __init__(self, case, log, bound=(), omit_request=False):
        self.case, self.log, self.bound = case, log, bound
        self.omit_request = omit_request

    def bind_tools(self, tools):
        names = tuple(t.name for t in tools)
        self.log.append(("bound", names))
        return ScriptedLLM(self.case, self.log, names, self.omit_request)

    async def ainvoke(self, messages):
        system = messages[0].content
        self.log.append(("llm", "planning" if "You are now the planning node" in system else "reasoning"))
        if "You are now the planning node" in system:
            ctx = json.loads(messages[-1].content)
            results = ctx["actual_tool_results"]
            can_request = ctx["allow_recovery_request"]
            if I not in results:
                tasks = [task(I), task(F, I)]
                if can_request:
                    tasks += [task(S, I), task(H, I), task(R, F, S, H)]
            elif not results[I]["data"]["found"]:
                tasks = []
            elif F not in results:
                tasks = [task(F, I)]
                if can_request and self.case not in ("healthy", "unsupported"):
                    tasks += [task(S, I), task(H, I), task(R, F, S, H)]
            elif can_request and self.case in ("MARK_COMPLETED", "RESTORE_MISSING_LEDGER"):
                tasks = [] if self.omit_request else [task(R, F, S, H)]
            else:
                tasks = []
            return AIMessage(content=json.dumps(plan(*tasks)))
        if not self.bound:
            return AIMessage(content="Fixture report: recovery is never executed by the agent.")
        if self.omit_request and self.bound == (R,):
            return AIMessage(content="<tool_call>request_recovery</tool_call>")
        args = {S: {"service_name": "ledger"}, R: {"action": self.case}}
        calls = [{"name": name, "args": args.get(name, {}), "id": f"call-{name}", "type": "tool_call"} for name in self.bound]
        return AIMessage(content="", tool_calls=calls)


class GoalGraphTests(unittest.IsolatedAsyncioTestCase):
    async def exercise(self, case, *, allow_request=True, omit_request=False):
        log, posts = [], []
        r = fixtures("MARK_COMPLETED" if case in ("MARK_COMPLETED", "healthy") else "RESTORE_MISSING_LEDGER")
        tx = r[I]["data"]["transaction"]
        ledger = r[F]["data"]
        if case == "healthy": tx["status"] = "COMPLETED"
        if case == "unsupported": tx["status"] = "UNCERTAIN"
        if case == "conflict": ledger["ledger_entries"][0]["amount"] = "99.00"
        # A barrier proves the three independent tools really overlap in ToolNode.
        parallel = case in ("MARK_COMPLETED", "RESTORE_MISSING_LEDGER", "conflict", "rejected") and allow_request
        arrived = set()
        gate = asyncio.Event()

        async def meet(name):
            arrived.add(name)
            if len(arrived) == 3: gate.set()
            if parallel: await asyncio.wait_for(gate.wait(), 5)

        async def ledger_fetch(_):
            await meet(F)
            return ledger["ledger_entries"], ledger["recovery_records"]

        async def sentry_fetch(_):
            await meet(S)
            return r[S]["data"]

        async def slack_fetch(_):
            await meet(H)
            if case == "rejected": return {"status": "REJECTED", "execution_authorized": False}
            return r[H]["data"]

        class RequestClient:
            def __init__(self, **kwargs): pass
            async def __aenter__(self): return self
            async def __aexit__(self, *args): return False
            async def post(self, url, **kwargs):
                posts.append(kwargs["json"])
                return SimpleNamespace(status_code=200, json=lambda: {"request_id": 42, "status": "REQUESTED", "action": kwargs["json"]["action"]})

        model = ScriptedLLM(case, log, omit_request=omit_request)
        snapshot = None if case == "missing" else SimpleNamespace(model_dump=lambda **kw: tx)
        with ExitStack() as stack:
            for target, replacement in {
                "nodes.get_llm": lambda: model,
                "tools.fetch_investigation_data": AsyncMock(return_value=(snapshot, [])),
                "tools.fetch_ledger_and_recovery_data": ledger_fetch,
                "tools.fetch_payment_receipt": AsyncMock(return_value=ledger["payment_receipt"]),
                "tools.fetch_service_errors": sentry_fetch,
                "tools.fetch_human_approval": slack_fetch,
                "tools.settings": SimpleNamespace(recovery_request_api_key="offline-test"),
                "tools.httpx.AsyncClient": RequestClient,
            }.items():
                stack.enter_context(patch("nexus_zero_x.agent." + target, replacement))
            result = await run_goal("fixture-1", "Investigate actual evidence and request only eligible recovery", allow_recovery_request=allow_request)
        self.assertLessEqual(result["agent_iterations"], 8)
        self.assertEqual(result["agent_iterations"], sum(e[0] == "llm" for e in log))
        self.assertEqual(result["plan_history"][0]["kind"], "initial")
        self.assertGreaterEqual(len(result["plan_history"]), 2)
        self.assertEqual(next(e[1] for e in log if e[0] == "bound"), (I,))
        if parallel: self.assertEqual(arrived, {F, S, H})
        self.assertFalse(result.get("errors"), result.get("errors"))
        return result, posts

    async def test_supported_scenarios(self):
        for case in ("MARK_COMPLETED", "RESTORE_MISSING_LEDGER"):
            with self.subTest(case=case):
                result, posts = await self.exercise(case)
                self.assertEqual(posts, [{"transaction_id": "fixture-1", "action": case}])
                self.assertEqual(set(result["tool_results"]), {I, F, S, H, R})
                self.assertEqual(result["tool_results"][R]["data"]["status"], "REQUESTED")

    async def test_omitted_request_and_text_only_call(self):
        for case in ("MARK_COMPLETED", "RESTORE_MISSING_LEDGER"):
            with self.subTest(case=case):
                result, posts = await self.exercise(case, omit_request=True)
                self.assertEqual(posts, [{"transaction_id": "fixture-1", "action": case}])
                self.assertEqual(result["tool_results"][R]["data"]["status"], "REQUESTED")

    async def test_non_recovery_cases(self):
        for case in ("healthy", "unsupported", "missing", "conflict", "rejected"):
            with self.subTest(case=case):
                result, posts = await self.exercise(case)
                self.assertEqual(posts, [])
                self.assertNotIn(R, result["tool_results"])

    async def test_read_only_mode(self):
        result, posts = await self.exercise("RESTORE_MISSING_LEDGER", allow_request=False)
        self.assertEqual(posts, [])
        self.assertEqual(set(result["tool_results"]), {I, F})

    async def test_invalid_id(self):
        with self.assertRaises(ValueError):
            await run_goal("bad id with spaces", "Investigate")


if __name__ == "__main__":
    unittest.main()
