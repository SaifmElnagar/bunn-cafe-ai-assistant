# Bunn-Notion-Sync

[← Workflow gallery](README.md) · [← Bunn-Tool-Support](Bunn-Tool-Support.md) · [Bunn-Notion-Index-Page →](Bunn-Notion-Index-Page.md)

**Finds new or changed Notion guides and indexes them one at a time.**

![n8n canvas of Bunn-Notion-Sync: manual and 10-minute triggers, Notion: List Guides In Library, Load Indexed State, Reconcile Removed Pages, Select Pages To Index, Anything To Index?, Loop: One Page At A Time, Index One Page, Sync Summary](../images/workflows/Bunn-Notion-Sync.png)

*Two triggers, one pipeline. `Index One Page` calls workflow `bunnWfNotionPage` and returns to `Loop: One Page At A Time` after each guide.*

| | |
|---|---|
| **Area** | Knowledge and RAG |
| **State** | Published |
| **What starts it** | `Every 10 Minutes: Check For Notion Changes` (published timer) or `Initial Import: All Guides` (manual). |
| **What it reads** | The Notion database (data source ID is a placeholder) and `bunn.kb_doc_states()`. |
| **What it changes** | `Reconcile Removed Pages` hides guides that disappeared from Notion (skipped for safety if Notion returns an empty list). |
| **Where its output goes** | `Index One Page` → [Bunn-Notion-Index-Page](Bunn-Notion-Index-Page.md) per page; `Sync Summary` lists `activated` or `skipped` per guide. |
| **Export** | [`workflows/Bunn-Notion-Sync.json`](../../workflows/Bunn-Notion-Sync.json) (workflow ID `bunnWfNotionSync`) |

## Bunn example

After the Store Policies edit (rescheduling deadline 24 → 48 hours), a sync run reported Store Policies `activated, version 2, policies {reschedule_deadline_hours: 48}` and the other three guides `skipped, unchanged_fingerprint`.

## Reliability notes

Incremental mode only selects pages whose `last_edited_time` is newer than the indexed version; full mode sends all pages and unchanged ones are skipped by fingerprint, so no embeddings are wasted.
