# Bunn Cafe AI Assistant

**A Telegram sales, training and support assistant for a (fictional) Cairo specialty-coffee shop, built in n8n with four cooperating AI agents, PostgreSQL + pgvector, Airtable, Notion and Gmail.**

Customers chat in English by text, voice or photo. Bunn shows the menu with live prices and stock, answers policy questions with cited clauses, takes pickup and delivery orders, books workshops and courses, and hands difficult cases to staff. Every order and booking is committed in a PostgreSQL transaction, and staff are emailed to prepare it.

n8n 2.44.6 · PostgreSQL 16 + pgvector · OpenAI (gpt-4.1, gpt-5-mini, Whisper, text-embedding-3-small) · Airtable · Notion · Gmail · Telegram

## What a customer can do — one tested order

*Tested demo scenario, run end-to-end on the live installation (stored n8n executions; customer details redacted).*

1. The customer sends a **photo** of a coffee bag: Guatemala Huehuetenango. It is sold out, so Bunn replies with **two in-stock alternatives**: Colombia Huila (EGP 340 / 250 g) and Brazil Cerrado (EGP 300 / 250 g).
2. The customer sends a **voice note**: *"100 grams of the second one, ground for a moka pot, delivered to Nasr City."*
3. Bunn resolves "the second one" to **Brazil Cerrado**, prices 100 g from the live Airtable 250 g price with the custom-weight rule (ceil(300 / 250 × 100 × 1.1 / 5) × 5 = **EGP 135**), adds the Nasr City delivery fee (**EGP 45**), asks for the address, and shows a saved draft: **EGP 180**, pay on delivery.
4. The customer says **yes**. One database transaction creates the order with its reference (`BN-ORD-…`), deducts **100 g** from the Heliopolis branch's stock and queues a **"prepare this order" email to the shop worker**. Bunn replies with the order reference. No customer email is sent unless the customer asks for a receipt.

Follow this order node by node in the [**workflow gallery →**](docs/workflows/README.md#follow-the-demo-order)

## Architecture

```mermaid
flowchart TB
    U(["Customer in Telegram<br/>text · voice · photo"]) --> TG["Bunn-Telegram<br/>voice → Whisper · photo → label facts"]
    TG --> CO

    subgraph CORE["Bunn-Core-Agent · 4 AI agents"]
        CO{{"Bunn Coordinator<br/>gpt-4.1 + Postgres memory"}}
        CO --> PA["Product_and_<br/>Knowledge_Agent"]
        CO --> OA["Order_Agent"]
        CO --> TA["Training_and_<br/>Booking_Agent"]
    end

    subgraph TOOLS["Tool workflows · code + SQL, no AI"]
        direction LR
        CAT["Bunn-Tool-<br/>Catalog"]
        KS["Bunn-Tool-<br/>Knowledge-Search"]
        ORD["Bunn-Tool-<br/>Orders"]
        TRN["Bunn-Tool-<br/>Training"]
        SUP["Bunn-Tool-<br/>Support"]
    end

    PA --> CAT
    PA --> KS
    OA --> ORD
    TA --> TRN
    TA --> KS
    CO --> SUP

    TOOLS ==> PG[("PostgreSQL + pgvector<br/>orders · stock · bookings<br/>versioned knowledge · email outbox")]
    CAT --> PRI["Bunn-Pricing-Lookup"] --> AT[("Airtable<br/>live prices · delivery zones")]
    ORD --> PRI
    ORD --> ND["Bunn-Notification-<br/>Dispatcher"] --> GM(["Gmail → worker mailbox<br/>+ receipt on request"])
    NO[("Notion<br/>4 shop guides")] --> NS["Bunn-Notion-Sync<br/>→ Bunn-Notion-Index-Page"] --> PG
```

More diagrams (order sequence, RAG lifecycle, database relationships) with links straight into the SQL: [**docs/ARCHITECTURE.md**](docs/ARCHITECTURE.md).

## What runs where

**Telegram** is the implemented channel. `Bunn-Telegram` is the only channel-specific workflow; `Bunn-Core-Agent` receives plain text plus a customer ID and could serve another channel adapter unchanged.

| Concept | In Bunn |
|---|---|
| **Workflow** | An n8n workflow. 14 exist in the live project: 11 published (they run on Telegram messages, timers or calls from other workflows) and 3 manual helpers (`Bunn-Staff-Console`, `Bunn-Test-Harness`, `Bunn-Setup-Check`). |
| **Agent** | An AI Agent node that can call tools. There are exactly **four**, all in `Bunn-Core-Agent`: the coordinator (gpt-4.1) and three specialists (gpt-5-mini, low reasoning). |
| **Tool** | What an agent may call. Every tool is a *Call n8n Workflow Tool* node that runs one of the `Bunn-Tool-…` workflows; the agent supplies only business fields, while customer ID, turn and confirmation signal are bound by the workflow. |
| **Portable exports** | **13** JSON files in [`workflows/`](workflows). The 14th live workflow, `Bunn-Setup-Check`, is a setup-time credential check built with instance-specific references, so it is documented but not exported ([why](docs/workflows/Bunn-Setup-Check.md)). |

All 14 workflows with screenshots: [**docs/workflows/**](docs/workflows/README.md)

| Conversation | Sales and support | Knowledge and RAG | Email and operations |
|---|---|---|---|
| [Bunn-Telegram](docs/workflows/Bunn-Telegram.md) | [Bunn-Tool-Catalog](docs/workflows/Bunn-Tool-Catalog.md) | [Bunn-Notion-Sync](docs/workflows/Bunn-Notion-Sync.md) | [Bunn-Notification-Dispatcher](docs/workflows/Bunn-Notification-Dispatcher.md) |
| [Bunn-Core-Agent](docs/workflows/Bunn-Core-Agent.md) | [Bunn-Pricing-Lookup](docs/workflows/Bunn-Pricing-Lookup.md) | [Bunn-Notion-Index-Page](docs/workflows/Bunn-Notion-Index-Page.md) | [Bunn-Staff-Console](docs/workflows/Bunn-Staff-Console.md) |
| | [Bunn-Tool-Orders](docs/workflows/Bunn-Tool-Orders.md) | [Bunn-Tool-Knowledge-Search](docs/workflows/Bunn-Tool-Knowledge-Search.md) | [Bunn-Test-Harness](docs/workflows/Bunn-Test-Harness.md) |
| | [Bunn-Tool-Training](docs/workflows/Bunn-Tool-Training.md) | | [Bunn-Setup-Check](docs/workflows/Bunn-Setup-Check.md) |
| | [Bunn-Tool-Support](docs/workflows/Bunn-Tool-Support.md) | | |

## Engineering decisions

- **Prices come from Airtable, at the moment they are needed.** The shop owner edits prices in a spreadsheet-like table; `Bunn-Pricing-Lookup` is the only place they are read, and code (not the model) computes every quote. A price change is live on the next message and needs no redeploy and no re-embedding. Confirmed orders store a snapshot of the agreed prices, so history never changes.
- **Policies come from versioned Notion content.** Guides are chunked by heading with clause IDs, embedded into pgvector as a *staging* version, and switched live in one transaction. Retrieval only sees the active version, and machine-readable lines such as `Policy value: reschedule_deadline_hours = 24` are stored with that version, so the clause Bunn cites and the rule the booking tool enforces always come from the same document version. A failed re-index leaves the previous version live.
- **Confirmation happens in a PostgreSQL transaction, not in the model.** [`bunn.confirm_order`](database/schema.sql#L691-L838) checks ownership, the current draft revision, that the "yes" came in a *later* message than the draft, and live prices; it then locks the stock rows, writes the order and items, deducts stock and queues the staff email — all or nothing. The n8n side is a single node: [`Confirm Order (one PostgreSQL transaction)`](workflows/Bunn-Tool-Orders.json#L400-L420).
- **Reliability example — the last seat.** Two customers confirm the last workshop seat at the same moment. `bunn.confirm_booking` locks the slot row (`SELECT … FOR UPDATE`); the first commit wins, the second waits, sees the slot full and gets `slot_full` with the nearest alternative. **Duplicate Telegram delivery** is handled separately: a unique key on the update ID makes the second copy a no-op (`Duplicate Update — Ignored`), and a repeated confirmation returns `already_confirmed` with the *same* order reference.
- **Email through an outbox.** Transactions only queue emails; `Bunn-Notification-Dispatcher` sends them with back-off retries and checks Gmail's Sent folder before resending an ambiguous one. A Gmail outage never loses or duplicates an order.

## Test evidence and limits

Evidence is labelled by source: **observed** = stored n8n executions and live database rows from the original installation (29–30 Nov 2026); **earlier report** = recorded during the project's test sessions, not re-run for this repository.

| Scenario ([details](docs/TESTS.md)) | Result | Evidence |
|---|---|---|
| 1. Photo → voice → delivery order (EGP 135 + 45 = 180) | Order committed, stock −100 g, one staff email | Observed. The run used an earlier release that needed one extra confirmation turn; fixed since. |
| 2. Unreadable photo + "I also want to learn to make coffee" | One focused question; both requests kept; draft + training dates in one reply | Observed (replies); SQL pass checks not re-run after the data reset |
| 3. Policy 24 h → 48 h in Notion, price 280 → 310 in Airtable | "Yes" became "No" from the new version; new price quoted; old order kept EGP 280 | Observed + database records (document versions 1–3) |
| 4. Last seat, duplicate Telegram update, email outage | Customer A confirmed, duplicate ignored; customer B `slot_full` with alternative; replay returned same reference; email retried | Telegram part observed; customer-B and retry steps from the earlier report |
| 5. Someone else's booking; target slot fills before "yes" | "Not found on your account"; original booking preserved; then moved (`CHG-000001`) | Observed |
| Receipt test A: plain "yes" | Reference in Telegram = database row; 1 staff email, 0 customer emails | Observed + database records |
| Receipt test B: "yes, and email me a receipt" | 1 staff email + 1 customer receipt | Observed + database records |

- **Database tests:** [`database/tests_transactions.sql`](database/tests_transactions.sql) reported **64 PASS** on the final schema (earlier report). [`database/tests_race.sql`](database/tests_race.sql) is a two-session test of the last-seat lock.
- **Emails:** each sent email has a Gmail message ID, which shows Gmail accepted it; recipient inboxes were not inspected during the tests.
- **Observed latency:** median **23.6 s** from message received to reply sent across 51 test messages (all releases). On the final release, draft turns took 24.6–44.3 s and the confirming "yes" 14.0–15.4 s; the slowest turns (74–87 s) asked for two things at once.
- **Limits of the demo:** fictional shop and data; English only; private Telegram chats only; replies are text only; no online payment (pay on pickup or delivery); one channel implemented; a Notion editor must keep a clause's text and its `Policy value:` line consistent (not detected automatically). No production traffic, uptime or business results are claimed.

## Explore or run it

**Explore (10 minutes):** read the [workflow gallery](docs/workflows/README.md) in the order of the demo, then [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). For a 57-page beginner-friendly walk-through of the whole system (Docker, SQL, RAG, operations), open the [project guide (PDF)](docs/Bunn-Project-Guide.pdf).

**Run it with your own accounts:** follow [**docs/SETUP.md**](docs/SETUP.md). In short:

1. Start PostgreSQL with pgvector and load [`database/schema.sql`](database/schema.sql) and [`database/seed_demo.sql`](database/seed_demo.sql); set the staff mailbox.
2. Create the Airtable base from [`airtable/`](airtable) and the Notion database from [`notion/`](notion).
3. Import the 13 files in [`workflows/`](workflows) with the n8n CLI (keeps the `bunnWf…` IDs that the workflows use to call each other).
4. Create your own credentials (Postgres, OpenAI, Telegram, Airtable, Notion, Gmail) and replace the two placeholders `YOUR_AIRTABLE_BASE_ID` and `YOUR_NOTION_DATA_SOURCE_ID`.
5. Run `Bunn-Notion-Sync` once to index the guides, then publish the sub-workflows first and `Bunn-Telegram` last.
6. Smoke test: ask your bot *"What coffees do you have?"* — then run the five scenarios in [docs/TESTS.md](docs/TESTS.md).

## Repository contents

| Path | Contents |
|---|---|
| [`workflows/`](workflows) | 13 n8n workflow exports (inactive, no credentials) |
| [`database/`](database) | Schema and business functions, demo seed, database tests |
| [`airtable/`](airtable), [`notion/`](notion) | Price and delivery-zone templates; the four shop guides |
| [`v2/`](v2) | The content change used in test 3 (policy 24 → 48 h, price 280 → 310) |
| [`tests/`](tests) | Synthetic label photos used in tests 1 and 2 |
| [`docs/`](docs) | [Setup](docs/SETUP.md), [tests](docs/TESTS.md), [architecture](docs/ARCHITECTURE.md), [workflow gallery](docs/workflows/README.md), [project guide PDF](docs/Bunn-Project-Guide.pdf) |

All names, customers, addresses and prices are fictional demo data. The repository contains no credentials, API keys, personal contact details or production data.
