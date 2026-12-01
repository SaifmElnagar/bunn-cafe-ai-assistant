# Setup guide

This guide installs the Bunn demo into **your own** n8n, PostgreSQL, Airtable, Notion, Telegram, OpenAI and Gmail accounts. All paths are relative to the repository root. Nothing in this repository contains credentials; you create them in your own n8n.

Shortest path: [database](#3-database-postgresql--pgvector) → [Airtable](#4-airtable) → [Notion](#5-notion) → [import](#6-import-the-workflows) → [credentials](#7-credentials) → [IDs](#8-required-ids-and-values) → [publish](#9-publish-in-dependency-order) → [index + smoke test](#10-first-run-and-smoke-test).

## 1. Versions

| Item | Value |
|---|---|
| n8n | **2.44.6** (self-hosted, Docker). Node `typeVersion`s in the exports match this release; other 2.x releases may need minor node updates. |
| PostgreSQL | 15+ with the **pgvector** extension (tested on `pgvector/pgvector:pg16`, pgvector 0.8.7) |
| Embeddings | OpenAI `text-embedding-3-small`, 1536 dimensions (indexing and retrieval must match) |
| Chat models | `gpt-4.1` coordinator (temperature 0.2), `gpt-5-mini` with low reasoning for the three specialists, `gpt-4.1-mini` for photo labels, Whisper for voice (English) |
| Timezone / currency | `Africa/Cairo` / EGP |

Node versions used: Telegram Trigger 1.2, Telegram 1.2, Postgres 2.6, Code 2, IF 2.2, Switch 3.2, Edit Fields 3.4, Execute Workflow 1.2, Execute Workflow Trigger 1.1, Schedule Trigger 1.2, Notion 3, Airtable 2.1, Gmail 2.1, Loop Over Items 3, HTTP Request 4.2, AI Agent 3.1, AI Agent Tool 3, OpenAI Chat Model 1.3, Postgres Chat Memory 1.3, Call n8n Workflow Tool 2.2, OpenAI 2.1.

## 2. What is in the repository

| Path | Purpose |
|---|---|
| [`workflows/`](../workflows) | The 13 portable workflow exports. **`Bunn-Telegram.json`** is the entry point. |
| [`database/schema.sql`](../database/schema.sql) | Schema `bunn`: 25 tables, 2 views, 42 functions (all business rules) |
| [`database/seed_demo.sql`](../database/seed_demo.sql) | Fictional demo shop: branches, products, stock, training dates, demo customers |
| [`database/tests_transactions.sql`](../database/tests_transactions.sql), [`database/tests_race.sql`](../database/tests_race.sql) | Database tests (no n8n needed) |
| [`airtable/`](../airtable) | `ProductPrices.csv`, `DeliveryZones.csv` templates |
| [`notion/`](../notion) | The four guides for the Notion knowledge base |
| [`v2/`](../v2) | The V1 → V2 content change used in test 3 |
| [`tests/`](../tests) | Images for the photo tests |
| [`docs/TESTS.md`](TESTS.md) | Five acceptance scenarios |

`Bunn-Setup-Check` (a manual, read-only credential check used in the original installation) is **not** exported: it was generated with instance-specific credential references. You do not need it; [`docs/workflows/Bunn-Setup-Check.md`](workflows/Bunn-Setup-Check.md) shows what it checks if you want to rebuild it.

## 3. Database (PostgreSQL + pgvector)

If you do not already have PostgreSQL with pgvector, start one next to n8n (choose your own password):

```powershell
docker run -d --name bunn-postgres -e POSTGRES_USER=bunn -e POSTGRES_PASSWORD=<choose-a-password> -e POSTGRES_DB=bunn -p 127.0.0.1:5433:5432 -v bunn-pgdata:/var/lib/postgresql/data pgvector/pgvector:pg16
```

`POSTGRES_USER`, `POSTGRES_PASSWORD` and `POSTGRES_DB` only take effect the first time the container starts with an empty volume.

Load schema and demo data (run from the repository root):

```powershell
docker cp database bunn-postgres:/tmp/bunn-db
```
```powershell
docker exec bunn-postgres psql -U bunn -d bunn -v ON_ERROR_STOP=1 -f /tmp/bunn-db/schema.sql -f /tmp/bunn-db/seed_demo.sql
```

Set the **staff (worker) mailbox**. Every confirmed order, booking and reschedule, and every hand-off ticket, is emailed there. Customers only get an email if they ask for one in the chat.

```powershell
docker exec bunn-postgres psql -U bunn -d bunn -c "UPDATE bunn.settings SET value = 'staff@example.com' WHERE key = 'staff_email';"
```

Optional database test (one transaction, rolled back; it does advance the reference counters):

```powershell
docker exec bunn-postgres psql -U bunn -d bunn -v ON_ERROR_STOP=1 -f /tmp/bunn-db/tests_transactions.sql
```

Demo dates are relative to the moment you load the seed (or run `SELECT bunn.demo_reset();`). The "Friday workshop" is the next Friday that is at least 2 days away.

## 4. Airtable

1. Create a base with two tables named exactly **ProductPrices** and **DeliveryZones**.
2. Import [`airtable/ProductPrices.csv`](../airtable/ProductPrices.csv) and [`airtable/DeliveryZones.csv`](../airtable/DeliveryZones.csv).
3. Field types: `Active` = Checkbox (text `true` also works). `Grams`, `PriceEGP`, `BaseGrams`, `MarkupPct`, `RoundUpToEGP`, `MinGrams`, `MaxGrams`, `StepGrams`, `FeeEGP` = Number. Everything else = text.
4. Create a personal access token with scopes `data.records:read` and `schema.bases:read` for this base.
5. Copy the **Base ID** (`app…` in the base URL). You will paste it in section 8.

Custom-weight rule (per SKU, in the `custom_weight_rule` rows): price = ceil((250 g price ÷ 250) × grams × (1 + MarkupPct/100) ÷ RoundUpToEGP) × RoundUpToEGP, from 100 g to 2000 g in 50 g steps. Example: 100 g Brazil Cerrado = ceil(300/250 × 100 × 1.10 / 5) × 5 = **EGP 135**.

## 5. Notion

1. Create a full-page **database** (for example "Bunn Library") with the default `Name` title property.
2. Create four pages named after the files in [`notion/`](../notion) and paste each file's content. Keep the clause IDs in the headings, and keep `Policy value: reschedule_deadline_hours = 24` as its own paragraph.
3. Create an internal integration (Notion → Settings → Integrations), copy its secret, then open the database → **⋯ → Connections** → add the integration.
4. Copy the database's **Data Source ID** (**⋯ → Manage data sources → Copy data source ID**). n8n's Notion node v3 uses the data-source API. You will paste it in section 8.

## 6. Import the workflows

All exports are **inactive and contain no credentials**. Importing adds new workflows; it does not change existing ones.

### Option A — CLI import (recommended: keeps the workflow IDs)

The files carry fixed IDs (`bunnWfTelegram01`, `bunnWfOrders0001`, …). Every cross-workflow reference (Execute Workflow nodes and AI tools) points to these IDs, so a CLI import resolves all of them automatically.

```powershell
docker exec n8n mkdir -p /home/node/bunn-import
```
```powershell
Get-ChildItem workflows\Bunn-*.json | ForEach-Object { docker cp $_.FullName "n8n:/home/node/bunn-import/$($_.Name)" }
```
```powershell
docker exec n8n n8n import:workflow --separate --input=/home/node/bunn-import
```

Replace `n8n` with your container name. Then refresh the editor.

### Option B — editor import

Import each file (**Workflows → Create workflow → ⋯ → Import from file → Save**) in this order: Pricing-Lookup, Notification-Dispatcher, Notion-Index-Page, Notion-Sync, Tool-Knowledge-Search, Tool-Catalog, Tool-Orders, Tool-Training, Tool-Support, Core-Agent, Telegram, Staff-Console, Test-Harness.

The editor gives each imported workflow a **new ID**, so re-select the target workflow (**From list**) in these nodes; input mappings are kept:

| Workflow | Caller node | Select |
|---|---|---|
| Bunn-Notion-Sync | `Index One Page` | Bunn-Notion-Index-Page |
| Bunn-Tool-Catalog | `Get Live Prices (Airtable)` | Bunn-Pricing-Lookup |
| Bunn-Tool-Orders | `Get Live Prices & Zones (Airtable)` | Bunn-Pricing-Lookup |
| Bunn-Tool-Orders | `Send Confirmation Email Now` | Bunn-Notification-Dispatcher |
| Bunn-Tool-Training | `Send Booking Email Now` | Bunn-Notification-Dispatcher |
| Bunn-Tool-Support | `Notify Staff Now` | Bunn-Notification-Dispatcher |
| Bunn-Core-Agent | `search_catalog` | Bunn-Tool-Catalog |
| Bunn-Core-Agent | `search_knowledge`, `lookup_policy` | Bunn-Tool-Knowledge-Search |
| Bunn-Core-Agent | `check_delivery_zone`, `save_order_draft`, `confirm_order_draft` | Bunn-Tool-Orders |
| Bunn-Core-Agent | `list_training_options`, `save_booking_proposal`, `confirm_booking`, `list_my_bookings`, `propose_reschedule`, `confirm_reschedule` | Bunn-Tool-Training |
| Bunn-Core-Agent | `get_my_orders_and_bookings`, `create_staff_handoff` | Bunn-Tool-Support |
| Bunn-Telegram | `Run Bunn Core (channel-agnostic)` | Bunn-Core-Agent |
| Bunn-Test-Harness | `Customer B: Save Proposal`, `Customer B: Confirm Proposal`, `Replay Confirmation` | Bunn-Tool-Training |
| Bunn-Test-Harness | `Run Dispatcher Now` | Bunn-Notification-Dispatcher |

## 7. Credentials

Create these in n8n (**Credentials → Add**) and select them in the listed nodes. A red ⚠ on a node means it still needs one.

| Credential | Used by (workflow: nodes) |
|---|---|
| **Postgres** (db `bunn`) | Every PostgreSQL node, plus `Conversation Memory (Postgres)` in Bunn-Core-Agent |
| **OpenAI** | Bunn-Telegram: Transcribe Voice, Read Product Label · Bunn-Core-Agent: the four "… Model (OpenAI)" nodes · Bunn-Notion-Index-Page: `OpenAI: Embed Chunks` · Bunn-Tool-Knowledge-Search: `OpenAI: Embed Question` (HTTP Request nodes using the predefined OpenAI credential) |
| **Telegram API** (bot token from @BotFather) | Bunn-Telegram: Trigger, Download Voice Message, Download Photo, Show Typing, Send Text Reply · Bunn-Staff-Console: Tell Customer |
| **Airtable Personal Access Token** | Bunn-Pricing-Lookup: both Airtable nodes |
| **Notion API** | Bunn-Notion-Sync: List Guides In Library · Bunn-Notion-Index-Page: Get All Page Blocks (nested) |
| **Gmail OAuth2** | Bunn-Notification-Dispatcher: Search Sent For Token, Send Email |

PostgreSQL host as seen from the n8n container: with the `docker run` above, use `host.docker.internal`, port `5433`, SSL off. If both containers share a user-defined Docker network, use the container name and port `5432`.

## 8. Required IDs and values

The exports contain placeholders where an account-specific ID belongs:

| Where | Replace with |
|---|---|
| Bunn-Pricing-Lookup → `Airtable: ProductPrices` **and** `Airtable: DeliveryZones` → Base | `YOUR_AIRTABLE_BASE_ID` → your Base ID (`app…`). Keep the table names. |
| Bunn-Notion-Sync → `Notion: List Guides In Library` → Data Source | `YOUR_NOTION_DATA_SOURCE_ID` → your data source ID (or pick it from the list) |
| `bunn.settings.staff_email` (SQL, section 3) | Your staff mailbox |
| `bunn.demo_link_tester(...)` (SQL, section 10) | Your own numeric Telegram user ID |

Telegram needs to reach n8n over **HTTPS** for the webhook: set n8n's `WEBHOOK_URL` to a public address (for example a Cloudflare Tunnel hostname).

## 9. Publish in dependency order

In n8n 2.x, production executions call the **published** version of a sub-workflow; an unpublished one fails with "Workflow is not active and cannot be executed". Publish in this order:

1. Bunn-Pricing-Lookup, Bunn-Tool-Knowledge-Search, Bunn-Tool-Catalog, Bunn-Tool-Orders, Bunn-Tool-Training, Bunn-Tool-Support, Bunn-Notion-Index-Page
2. Bunn-Notification-Dispatcher (starts its 5-minute retry schedule)
3. Bunn-Core-Agent
4. Bunn-Notion-Sync (starts the 10-minute incremental check; run the initial import first)
5. **Bunn-Telegram** last (registers the Telegram webhook)

Do not publish Bunn-Staff-Console or Bunn-Test-Harness; they are run manually. After editing a sub-workflow, publish it again. Importing leaves a workflow unpublished.

## 10. First run and smoke test

1. **Index Notion:** open Bunn-Notion-Sync → **Execute workflow** (trigger *Initial Import: All Guides*). Expected *Sync Summary*: 4 pages `activated`. Check:
   ```powershell
   docker exec bunn-postgres psql -U bunn -d bunn -c "SELECT bunn.active_policy('reschedule_deadline_hours');"
   ```
   Expected: value `24`, clause `SP-4.2`.
2. **Find your Telegram user ID:** message the bot once after publishing Bunn-Telegram, then:
   ```powershell
   docker exec bunn-postgres psql -U bunn -d bunn -c "SELECT external_user_id FROM bunn.inbound_updates ORDER BY id DESC LIMIT 1;"
   ```
3. **Link yourself to the demo data** (one own booking and one historical order at the V1 price; replace the values):
   ```powershell
   @'
   SELECT bunn.demo_link_tester('{"telegram_user_id":"123456789","email":"you@example.com","name":"Your name"}');
   '@ | docker exec -i bunn-postgres psql -U bunn -d bunn
   ```
4. **Smoke test:** in a private Telegram chat with your bot, send *What coffees do you have?*
   **Pass:** a text reply listing coffees and equipment with EGP prices; House Blend 250 g = EGP 280; Guatemala Huehuetenango is sold out. In n8n *Executions*: Bunn-Telegram → Bunn-Core-Agent ran `Product_and_Knowledge_Agent` → `search_catalog`, and `bunn.inbound_updates` shows the turn as `done`.

Then continue with [TESTS.md](TESTS.md).

## 11. Staff hand-off: returning a case to automation

When the assistant calls `create_staff_handoff`, a ticket `BN-TCK-…` is created and the linked order or booking is locked against automated changes; staff receive an email. To return it, open **Bunn-Staff-Console**, set `ticket_ref` and `staff_note` in *Ticket To Return*, and click **Execute workflow**. SQL alternative:

```sql
SELECT bunn.return_to_automation('{"ticket_ref":"BN-TCK-000001","staff_note":"Approved as an exception."}');
```

## 12. Design notes you may want to change

- **Confirmation and receipts:** the draft ends with "Does everything look right? Say yes to confirm." plus one optional receipt line. A plain "yes" places the order with no customer email. A receipt is sent only when the customer gives an address (on the draft or with the yes, passed as `notify_email`). The staff mailbox gets exactly one email per confirmed order. The reply quotes the exact `BN-ORD-…` reference returned by the database.
- **Explicit confirmation** = deterministic regex in *Prepare Coordinator Prompt* (Bunn-Core-Agent) plus a database rule: the confirming turn must come after the turn that showed that exact draft revision. Photos never count.
- **Message order:** `bunn.begin_turn()` waits up to 25 s until older turns of the same conversation finish.
- **Conversation ID:** server-generated, rotated after 24 h idle (`bunn.settings.conversation_idle_hours`); it is also the chat-memory key.
- **Another channel** (WhatsApp, Messenger): copy Bunn-Telegram and replace the trigger, normalizer, media download and send nodes. Bunn-Core-Agent is channel-agnostic.
- **Models:** change them in the four "… Model (OpenAI)" nodes and in *OpenAI: Read Product Label From Photo*. If you change the embedding model, change it in both HTTP nodes and re-index.
