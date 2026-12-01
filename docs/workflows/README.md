# Workflow gallery

All 14 Bunn workflows, each with a real screenshot of its live n8n canvas and what it starts from, reads, changes and returns. Follow the [tested demo order](#follow-the-demo-order) through them, or jump to one below.

| Area | Workflow | State | What it does |
|---|---|---|---|
| Conversation | [`Bunn-Telegram`](Bunn-Telegram.md) | Published | Telegram adapter: turns a text, voice or photo message into text, runs the core, sends the reply. |
| Conversation | [`Bunn-Core-Agent`](Bunn-Core-Agent.md) | Published | Channel-agnostic brain: a coordinator agent with memory, three specialist agents and their tools. |
| Sales and support | [`Bunn-Tool-Catalog`](Bunn-Tool-Catalog.md) | Published | Product search with live stock from PostgreSQL and live prices from Airtable. |
| Sales and support | [`Bunn-Pricing-Lookup`](Bunn-Pricing-Lookup.md) | Published | The only place prices and delivery fees are read: builds one price book from two Airtable tables. |
| Sales and support | [`Bunn-Tool-Orders`](Bunn-Tool-Orders.md) | Published | Delivery zones, deterministic quotes, the saved draft, and atomic order confirmation. |
| Sales and support | [`Bunn-Tool-Training`](Bunn-Tool-Training.md) | Published | Training options, booking proposals, atomic seat reservation and policy-checked rescheduling. |
| Sales and support | [`Bunn-Tool-Support`](Bunn-Tool-Support.md) | Published | After-sales lookups for the current customer only, and human hand-off tickets. |
| Knowledge and RAG | [`Bunn-Notion-Sync`](Bunn-Notion-Sync.md) | Published | Finds new or changed Notion guides and indexes them one at a time. |
| Knowledge and RAG | [`Bunn-Notion-Index-Page`](Bunn-Notion-Index-Page.md) | Published | Indexes one Notion guide into pgvector as a staging version, then switches it live atomically. |
| Knowledge and RAG | [`Bunn-Tool-Knowledge-Search`](Bunn-Tool-Knowledge-Search.md) | Published | Vector search over the active version of each guide, returning citable passages. |
| Email and operations | [`Bunn-Notification-Dispatcher`](Bunn-Notification-Dispatcher.md) | Published | Sends queued emails from the outbox through Gmail with retries, without ever sending one twice. |
| Email and operations | [`Bunn-Staff-Console`](Bunn-Staff-Console.md) | Manual (not published) | Lets staff return a hand-off case to automation and tell the customer. |
| Email and operations | [`Bunn-Test-Harness`](Bunn-Test-Harness.md) | Manual (not published) | Deterministic helpers for the acceptance tests: a second customer, replays, an email outage, a full slot. |
| Email and operations | [`Bunn-Setup-Check`](Bunn-Setup-Check.md) | Manual (not published) · live-only, no export | Read-only check that every credential works: PostgreSQL, OpenAI, knowledge search, Airtable. |

**Counts (verified on the live installation):** 14 workflows in the n8n project folder · 11 published · 3 manual helpers (Staff-Console, Test-Harness, Setup-Check) · 13 portable exports in [`workflows/`](../../workflows). `Bunn-Setup-Check` is live-only — [why](Bunn-Setup-Check.md).

## Follow the demo order

A customer photographs a sold-out coffee, then asks by voice for "100 grams of the second one, ground for a moka pot, delivered to Nasr City", then says yes.

1. [Bunn-Telegram](Bunn-Telegram.md) — the photo becomes label facts, the voice note a transcript.
2. [Bunn-Core-Agent](Bunn-Core-Agent.md) — the coordinator asks `Product_and_Knowledge_Agent` for alternatives, later `Order_Agent` for the order.
3. [Bunn-Tool-Catalog](Bunn-Tool-Catalog.md) + [Bunn-Pricing-Lookup](Bunn-Pricing-Lookup.md) — two in-stock alternatives with live prices.
4. [Bunn-Tool-Orders](Bunn-Tool-Orders.md) — draft at 135 + 45 = EGP 180, then the confirmation transaction (order reference, stock −100 g, staff email queued).
5. [Bunn-Notification-Dispatcher](Bunn-Notification-Dispatcher.md) — the worker email is sent; no receipt, because the customer did not ask for one.

The same journey as a diagram: [customer order sequence](../ARCHITECTURE.md#1-customer-order-sequence).

## Reading the screenshots

Screenshots were taken in the live n8n 2.44.6 editor (dark theme). Solid lines are the normal execution path; dashed lines are AI connections (model, memory, tool). Small numbers on some nodes are item counts from the editor's last run. Click any image on GitHub to open it at full size.
