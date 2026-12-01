# Bunn-Tool-Knowledge-Search

[← Workflow gallery](README.md) · [← Bunn-Notion-Index-Page](Bunn-Notion-Index-Page.md) · [Bunn-Notification-Dispatcher →](Bunn-Notification-Dispatcher.md)

**Vector search over the active version of each guide, returning citable passages.**

![n8n canvas of Bunn-Tool-Knowledge-Search: Knowledge Tool Input, OpenAI: Embed Question, Search Active Knowledge (pgvector), Format Citations](../images/workflows/Bunn-Tool-Knowledge-Search.png)

*Four nodes. The active-version filter is not on the canvas; it is the `JOIN … ON active_version_id` inside `bunn.kb_search`.*

| | |
|---|---|
| **Area** | Knowledge and RAG |
| **State** | Published |
| **What starts it** | `Knowledge Tool Input`, called by `search_knowledge` (product agent) and `lookup_policy` (training agent). |
| **What it reads** | `bunn.kb_search` (pgvector `<=>` distance, joined on `active_version_id`) and `bunn.active_policy('reschedule_deadline_hours')`. |
| **What it changes** | Nothing. |
| **Where its output goes** | `Format Citations` → ranked passages with guide, section, clause ID, version and relevance, plus a citation rule, to the agent. |
| **Export** | [`workflows/Bunn-Tool-Knowledge-Search.json`](../../workflows/Bunn-Tool-Knowledge-Search.json) (workflow ID `bunnWfKnowledge1`) |

## Bunn example

"Can I reschedule my training booking if the session starts in 36 hours?" returned Store Policies SP-4.2 as the top passage (relevance 0.698) with the value 24, so the answer was "yes" with the clause cited. After the 48-hour change the same question returned version 2 and the answer became "no".

## Reliability notes

The n8n PGVector Store node cannot join on the version table, so retrieval is a parameterised PostgreSQL function; staged, failed and superseded chunks are invisible by construction.
