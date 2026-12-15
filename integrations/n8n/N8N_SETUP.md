# NEXUS ZERO X — n8n approval workflow setup

Import `nexus-human-recovery-approval.json` into your n8n workspace. This is a single workflow with three independent webhook-triggered branches. It is deliberately inactive and contains no credential references or real Slack workspace identifiers. Do not overwrite the team's working workflow.

## 1. Credentials

Create two independent n8n Header Auth credentials. Use the matching locally generated `.env` values described in the project README.

| Webhook nodes | Header name | Secret value |
|---|---|---|
| Webhook; Status Webhook | `X-Nexus-Approval-Token` | `N8N_APPROVAL_TOKEN` |
| Agent Webhook | `X-Nexus-Agent-Token` | `N8N_AGENT_READ_TOKEN` |

Attach the first credential to both bridge webhook nodes and the second credential only to Agent Webhook. The Agent token must contain exactly 64 hexadecimal characters. Never include the values in Git. Connect your own Slack credential to the Slack send-and-wait node. Use the n8n Slack credential setup instructions and the organization's authorized Slack app/account.

## 2. Authorized Slack identity

Replace the placeholder `REPLACE_WITH_SLACK_USER_ID` with the independent authorized approver's Slack user ID, and `REPLACE_WITH_SLACK_CHANNEL_ID` with the designated channel ID, in:

- Send message and wait for response: channel and approvers fields.
- Validate Decision: JavaScript constants.
- Format Approval Status: JavaScript identity comparisons.
- Format Agent Approval: JavaScript identity comparisons.

Ensure the same identities are configured in `database/security/23-slack_approval_functions.sql` before creating a fresh database. For an existing database, changes require an authorized reviewed migration; editing the source file alone does not update an installed function. Do not remove identity checks.

## 3. Data table

Create a new n8n Data Table named `nexus_approval_decisions` with the following columns:

| Type | Column names |
|---|---|
| Number | `approval_id`, `evidence_id` |
| String | `request_id`, `transaction_id`, `proposed_action`, `decision`, `approver_id`, `channel_id`, `message_id`, `responded_at`, `expires_at`, `source` |

Select this same table in all three nodes: Insert row, Get row(s), Get row(s)1. Preserve the existing column mapping and lookup filters. Do not import historical decision rows.

## 4. Activate and verify

After configuring credentials, Slack identities and the data table, activate or publish the workflow as appropriate for your n8n version. Use the production webhook URLs, not test URLs:

- POST `/webhook/nexus-approval`
- POST `/webhook/nexus-approval-status`
- POST `/webhook/nexus-agent-approval`

Configure the n8n base URL in the project according to its main README. Follow the README's PostgreSQL Slack bridge password setup as well. Run the approved synthetic demonstration through the normal recovery orchestrator. Never simulate a human approval by inserting decision rows or invoking protected SQL functions directly.

The original workflow was used in the team's live Slack approval/rejection tests. This sanitized export was statically checked for its 13 nodes, preserved connections, separate header-authentication settings and removed workspace references; it has not yet been imported or run in a new n8n instance.

## Known limitations

The decision table stores completed human responses. A status lookup for a request with no recorded response returns `PENDING`, even if the Slack waiting period has elapsed; the Agent lookup returns `NO_DECISION`. Expiry of an actual unanswered request has not been end-to-end verified. PostgreSQL independently enforces approval deadlines and secure execution authorization. Do not disable those checks.

The Agent endpoint treats multiple decisions for the same transaction ID as `CONFLICT` rather than choosing one automatically. This preserves fail-closed behavior for ambiguous evidence.
