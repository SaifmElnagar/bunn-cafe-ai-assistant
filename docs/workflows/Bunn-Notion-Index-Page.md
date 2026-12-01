# Bunn-Notion-Index-Page

[← Workflow gallery](README.md) · [← Bunn-Notion-Sync](Bunn-Notion-Sync.md) · [Bunn-Tool-Knowledge-Search →](Bunn-Tool-Knowledge-Search.md)

**Indexes one Notion guide into pgvector as a staging version, then switches it live atomically.**

![n8n canvas of Bunn-Notion-Index-Page: Notion blocks, Build Sections & Chunks, Begin Staging Version, Changed?, OpenAI: Embed Chunks, Attach Embeddings, Stage Chunks, Activate Version (atomic switch), Index Result, with error outputs to Mark Version Failed](../images/workflows/Bunn-Notion-Index-Page.png)

*`Changed?` sends unchanged guides to `Skipped (unchanged or older)` before any OpenAI cost. Notice each step has a Success and an Error output; all errors converge on `Mark Version Failed (previous stays live)`.*

| | |
|---|---|
| **Area** | Knowledge and RAG |
| **State** | Published |
| **What starts it** | `When Called: Index One Notion Page`, called by `Index One Page` in Bunn-Notion-Sync. |
| **What it reads** | All blocks of the page (`Notion: Get All Page Blocks (nested)`); OpenAI embeddings (`text-embedding-3-small`, 1536 dims). |
| **What it changes** | `kb_documents`, `kb_versions`, `kb_chunks` (text + vector), `kb_policy_values`. |
| **Where its output goes** | `Index Result` (`activated`, version number, chunk count, policy values) back to the sync. |
| **Export** | [`workflows/Bunn-Notion-Index-Page.json`](../../workflows/Bunn-Notion-Index-Page.json) (workflow ID `bunnWfNotionPage`) |

## Bunn example

Clause SP-4.2 ("…up to 24 hours before the start…" plus the line `Policy value: reschedule_deadline_hours = 24`) became one chunk with heading path and clause ID, and a machine-readable policy value used by the booking tool.

## Reliability notes

Every error output goes to `Mark Version Failed (previous stays live)`. Customers keep getting answers from the last complete version; a half-indexed guide is never searchable.
