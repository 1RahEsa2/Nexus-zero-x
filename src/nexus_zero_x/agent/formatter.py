from langchain_core.messages import AIMessage, ToolMessage
from nexus_zero_x.common.enums import AgentCapability as C


def format_agent_response(result: dict) -> None:

    print("\n" + "=" * 60)
    print("NEXUS ZERO X - AI INVESTIGATION")
    print("=" * 60)

    print(f"Transaction: {result.get('transaction_id')}")
    print(f"Goal: {result.get('goal', '(not supplied)')}")
    previous = None
    for event in result.get("plan_history", []):
        plan = event["plan"]
        print(f"\n--- Runtime plan: {event['kind']} (LLM iteration {event['iteration']}) ---")
        print(plan["rationale"])
        current = {t["capability"] for t in plan["tasks"]}
        if previous is not None:
            print("  Added: " + (", ".join(sorted(current - previous)) or "none"))
            print("  Removed/completed: " + (", ".join(sorted(previous - current)) or "none"))
        previous = current
        for task in plan["tasks"]:
            dependencies = ", ".join(task["depends_on"]) or "none"
            print(f"  {task['capability']}: {task['objective']} (depends on: {dependencies})")
        if not plan["tasks"]:
            print("  No remaining tasks.")
    print(f"LLM iterations: {result.get('agent_iterations', 0)}")

    print("\n--- Agent Activity ---")

    final_response = None

    for message in result.get("messages", []):

        if isinstance(message, AIMessage):

            if len(message.tool_calls) > 1:
                print(f"Independent tool batch: {len(message.tool_calls)} calls")
            for tool in message.tool_calls:
                print(f"Tool requested: {tool['name']} {tool.get('args', {})}")

            if not message.tool_calls and message.content:
                final_response = message.content

        elif isinstance(message, ToolMessage):
            print(f"Tool returned: {message.name}")

    print("\n--- Actual Tool Outcomes ---")
    for name, item in result.get("tool_results", {}).items():
        print(f"{name}: {item['status']} (call ID: {item['call_id']})")
        data = item.get("data") or {}
        if name == C.REQUEST.value:
            print(f"  Request ID: {data.get('request_id')}; status: {data.get('status')}; action: {data.get('action')}")
        elif name in (C.HUMAN_STATUS.value, C.OPERATIONAL_EVIDENCE.value):
            # Report status without dumping potentially sensitive external payloads.
            print(f"  API status: {data.get('status', data.get('api_status', 'not reported'))}")
            print(f"  Source: {data.get('source', 'not confirmed')}")
            if name == C.OPERATIONAL_EVIDENCE.value:
                print(f"  Service: {data.get('service')}; issues: {data.get('issues_returned')}; correlation: {data.get('transaction_correlation')}")
            else:
                print(f"  Execution authorized by read-only API: {data.get('execution_authorized', False)}")
    print("\n--- Verified Agent Outcome (not execution) ---")
    actual = result.get("tool_results", {})
    request = actual.get(C.REQUEST.value)
    transaction = (actual.get(C.INVESTIGATE.value, {}).get("data") or {})
    if request:
        data = request.get("data") or {}
        print(f"Recovery request attempt: {data.get('status', 'UNKNOWN')}")
        print("No recovery execution is authorized or performed by the Agent.")
    elif transaction.get("found") is False:
        print("Transaction not found; no recovery requested.")
    elif result.get("errors"):
        print("Investigation incomplete or blocked; manual review required; no recovery requested.")
    else:
        print("No recovery requested. Review the financial findings below.")
    print("\n--- Agent Response ---")

    if final_response is not None:
        print(final_response)
    else:
        print("No final response generated.")

    if result.get("errors"):
        print("\n--- Investigation Warnings ---")

        for error in result["errors"]:
            print(error)

    print("=" * 60)
