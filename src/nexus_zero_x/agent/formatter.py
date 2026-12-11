from langchain_core.messages import AIMessage, ToolMessage


def format_agent_response(result: dict) -> None:

    print("\n" + "=" * 60)
    print("NEXUS ZERO X - AI INVESTIGATION")
    print("=" * 60)

    print(f"Transaction: {result.get('transaction_id')}")
    print(f"LLM iterations: {result.get('agent_iterations', 0)}")

    print("\n--- Agent Activity ---")

    final_response = None

    for message in result.get("messages", []):

        if isinstance(message, AIMessage):

            for tool in message.tool_calls:
                print(f"Tool requested: {tool['name']}")

            if not message.tool_calls and message.content:
                final_response = message.content

        elif isinstance(message, ToolMessage):
            print(f"Tool returned: {message.name}")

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