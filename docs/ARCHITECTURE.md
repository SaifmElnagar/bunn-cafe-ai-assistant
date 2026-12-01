# Architecture for engineers

Three diagrams, each followed by the code that implements it. Workflow names and node labels are exactly as they appear in n8n; table and function names are exactly as they appear in [`database/schema.sql`](../database/schema.sql).

- [1. Customer order sequence](#1-customer-order-sequence)
- [2. RAG lifecycle](#2-rag-lifecycle)
- [3. Database relationships](#3-database-relationships)
- [Where the order-confirmation transaction lives](#where-the-order-confirmation-transaction-lives)

## 1. Customer order sequence

```mermaid
sequenceDiagram
    autonumber
    actor C as Customer (Telegram)
    participant TG as Bunn-Telegram
    participant CO as Bunn-Core-Agent<br/>Bunn Coordinator
    participant OA as Order_Agent
    participant OR as Bunn-Tool-Orders
    participant AT as Airtable<br/>(via Bunn-Pricing-Lookup)
    participant PG as PostgreSQL<br/>schema bunn
    participant ND as Bunn-Notification-Dispatcher<br/>+ Gmail

    C->>TG: "100 g of the second one, moka pot, Nasr City" (voice)
    TG->>TG: Whisper transcript, register_inbound (dedupe), begin_turn
    TG->>CO: Run Bunn Core (text + customer_id + turn_id)
    CO->>OA: tool call: price and save this basket
    OA->>OR: save_order_draft(items_json, fulfillment_json)
    OR->>AT: live prices + delivery zones
    AT-->>OR: Brazil Cerrado 250 g = 300 → 100 g = 135; Nasr City fee 45
    OR->>PG: bunn.save_order_draft → DR-000001 rev 1 (nothing reserved)
    CO-->>C: draft 135 + 45 = EGP 180 — "Say yes to confirm."
    C->>TG: "yes"
    TG->>CO: Run Bunn Core (confirm_signal computed by code = YES)
    CO->>OA: tool call: confirm the draft
    OA->>OR: confirm_order_draft(draft_ref)
    OR->>AT: re-price with live data
    OR->>PG: bunn.confirm_order — ONE transaction
    Note over PG: owner + revision + later turn + live price<br/>lock stock rows → insert order + items<br/>inventory −100 g → queue staff email
    PG-->>OR: confirmed, order_ref BN-ORD-…
    OR->>ND: Send Confirmation Email Now
    ND->>PG: claim → Gmail send → mark sent
    CO-->>C: "Confirmed. Order reference BN-ORD-…"
```

The model chooses *which* tool to call and supplies only business arguments (`items_json`, `fulfillment_json`, `draft_ref`). The customer identity, conversation, turn and the confirmation signal are bound by the workflow, so the model cannot confirm for another customer or invent a "yes". Prices are computed in code from Airtable, never by the model. Stock changes only in step 15, inside one PostgreSQL transaction; email is queued in the same transaction and sent afterwards, so a Gmail outage cannot lose or duplicate an order.

## 2. RAG lifecycle

```mermaid
flowchart TD
    A["Notion database: 4 guides"] --> B{"Bunn-Notion-Sync"}
    B -- "manual: Initial Import: All Guides" --> C["Select Pages To Index<br/>(all pages)"]
    B -- "every 10 min: incremental" --> D["Select Pages To Index<br/>(last_edited_time newer than indexed)"]
    C --> E["Loop: One Page At A Time → Index One Page"]
    D --> E
    E --> F["Bunn-Notion-Index-Page<br/>Notion: Get All Page Blocks (nested)"]
    F --> G["Build Sections & Chunks<br/>heading path + clause ID, ≤1,400 chars<br/>'Policy value:' lines → policy values"]
    G --> H{"Begin Staging Version<br/>SHA-256 fingerprint changed?"}
    H -- "no" --> S["Skipped (unchanged or older)"]
    H -- "yes" --> I["OpenAI: Embed Chunks<br/>text-embedding-3-small, 1536 dims"]
    I --> J["Stage Chunks (not yet searchable)<br/>kb_chunks + kb_policy_values, status staging"]
    J --> K["Activate Version (atomic switch)<br/>old → superseded, new → active,<br/>kb_documents.active_version_id = new"]
    I -. error .-> X["Mark Version Failed<br/>(previous stays live)"]
    J -. error .-> X
    K --> R["Retrieval: Bunn-Tool-Knowledge-Search<br/>bunn.kb_search joins ON active_version_id"]
    K --> P["Booking rules: bunn.active_policy()<br/>same active version"]
```

A guide edit never leaves the knowledge base half-updated: the new version is complete before the single `Activate Version (atomic switch)` transaction makes it visible, and any failure leaves the previous version live. Retrieval cannot see staged, failed or superseded chunks because [`bunn.kb_search`](../database/schema.sql#L1466-L1477) joins on `kb_documents.active_version_id`. The booking tool reads the machine-readable `reschedule_deadline_hours` from the same version, so the clause the bot cites and the rule it enforces cannot disagree. Prices are not in Notion at all, so a price change needs no re-embedding.

Implementation: [`bunn.kb_begin_version`, `kb_stage_chunks`, `kb_activate_version`, `kb_fail_version`](../database/schema.sql#L1356-L1446) · [Bunn-Notion-Index-Page.json](../workflows/Bunn-Notion-Index-Page.json) · [Bunn-Notion-Sync.json](../workflows/Bunn-Notion-Sync.json) · [Bunn-Tool-Knowledge-Search.json](../workflows/Bunn-Tool-Knowledge-Search.json)

## 3. Database relationships

```mermaid
erDiagram
    customers ||--o{ customer_identities : "known as"
    customers ||--o{ order_drafts : "builds"
    customers ||--o{ orders : "places"
    order_drafts ||--o| orders : "confirmed into"
    orders ||--|{ order_items : "contains"
    products ||--o{ order_items : "sold as"
    products ||--o{ inventory : "stocked as"
    branches ||--o{ inventory : "holds"
    branches ||--o{ orders : "fulfils"
    orders ||..o{ notification_outbox : "group_key = orders.ref"

    customers {
        uuid id PK
        text display_name
        text email
    }
    customer_identities {
        text channel PK
        text external_user_id PK
        uuid customer_id FK
    }
    order_drafts {
        uuid id PK
        text ref
        int revision
        jsonb quote
        bigint quoted_turn_id
    }
    orders {
        uuid id PK
        text ref "BN-ORD-…"
        uuid customer_id FK
        uuid draft_id FK
        text idempotency_key UK
        numeric total_egp
        jsonb quote_snapshot
    }
    order_items {
        uuid order_id FK
        int line_no
        text sku FK
        numeric unit_price_egp
    }
    products {
        text sku PK
        text name
        text category
    }
    inventory {
        text branch_code FK
        text sku FK
        numeric on_hand
    }
    branches {
        text code PK
        text name
    }
    notification_outbox {
        bigint id PK
        text event_key UK
        text group_key
        text audience "staff | customer"
        text status
    }
```

`order_items.unit_price_egp`, `orders.total_egp` and `orders.quote_snapshot` freeze the agreed prices, so a confirmed order never changes when Airtable does. `orders.idempotency_key` (`order:<draft id>:<revision>`) is unique, so replaying a confirmation returns the existing order. `notification_outbox.event_key` is unique (one `staff_order:<ref>` per order); its `group_key` ties the staff email and the optional customer receipt to the order reference. This is a focused subset: the full schema also covers training, bookings, support tickets, conversation memory and the knowledge base.

## Where the order-confirmation transaction lives

| Layer | Link |
|---|---|
| n8n node | `Confirm Order (one PostgreSQL transaction)` in [`workflows/Bunn-Tool-Orders.json` (lines 400–420)](../workflows/Bunn-Tool-Orders.json#L400-L420): `SELECT bunn.confirm_order($1::jsonb) AS r;` |
| SQL function | [`bunn.confirm_order` in `database/schema.sql` (lines 691–838)](../database/schema.sql#L691-L838) |
| Draft step (no stock change) | `Save Draft (PostgreSQL)` → [`bunn.save_order_draft` (line 620)](../database/schema.sql#L620) |
| Last-seat lock (bookings) | [`bunn.confirm_booking` (line 946)](../database/schema.sql#L946) |
| Duplicate Telegram updates | [`bunn.register_inbound` (line 423)](../database/schema.sql#L423) |
| Email outbox claim | [`bunn.claim_notifications` (line 1288)](../database/schema.sql#L1288) |
| Tests | [`database/tests_transactions.sql`](../database/tests_transactions.sql), [`database/tests_race.sql`](../database/tests_race.sql) |

`$1` is a query parameter: n8n sends one JSON text (customer ID, draft reference, revision, turn ID, confirmation signal, fresh quote, optional receipt address) separately from the SQL, and the function reads it with `p->>'field'`. Customer text never becomes part of the SQL string.
