# Bunn-Tool-Orders

[← Workflow gallery](README.md) · [← Bunn-Pricing-Lookup](Bunn-Pricing-Lookup.md) · [Bunn-Tool-Training →](Bunn-Tool-Training.md)

**Delivery zones, deterministic quotes, the saved draft, and atomic order confirmation.**

![n8n canvas of Bunn-Tool-Orders: Order Tool Input, Get Live Prices & Zones, Route Order Action with three routes for zone check, draft saving and confirmation](../images/workflows/Bunn-Tool-Orders.png)

*Overview (17 nodes). `Route Order Action` has three outputs: zone check (top), save draft (middle), confirm (bottom). Both lower routes price the basket again from live Airtable data.*

![Close-up showing Save Draft (PostgreSQL) on the draft route and Confirm Order (one PostgreSQL transaction) followed by Email Queued? and Send Confirmation Email Now on the confirm route](../images/workflows/Bunn-Tool-Orders-closeup.png)

*Close-up: **`Save Draft (PostgreSQL)` only saves the draft — nothing is reserved.** Stock is deducted later, inside `Confirm Order (one PostgreSQL transaction)` on the lower route, together with the order, its items and the queued staff email.*

| | |
|---|---|
| **Area** | Sales and support |
| **State** | Published |
| **What starts it** | `Order Tool Input`, called by `check_delivery_zone`, `save_order_draft` and `confirm_order_draft` (`Order_Agent`). |
| **What it reads** | Live prices and zones ([Bunn-Pricing-Lookup](Bunn-Pricing-Lookup.md)), the customer's own draft. |
| **What it changes** | `bunn.order_drafts` when saving; on confirmation `orders`, `order_items`, `inventory`, `notification_outbox` (and the customer email if a receipt was requested) — in one transaction. |
| **Where its output goes** | A zone match, a saved draft, or a transaction result such as `{status: "confirmed", order_ref: "BN-ORD-000002"}` to the agent; `Send Confirmation Email Now` → [Bunn-Notification-Dispatcher](Bunn-Notification-Dispatcher.md). |
| **Export** | [`workflows/Bunn-Tool-Orders.json`](../../workflows/Bunn-Tool-Orders.json) (workflow ID `bunnWfOrders0001`) |

## Bunn example

The tested demo order: `save_order_draft` priced Brazil Cerrado 100 g, moka pot grind, delivery to Nasr City at 135 + 45 = EGP 180 and saved draft DR-000001. After the customer's yes, `Confirm Order (one PostgreSQL transaction)` returned `confirmed`, the order reference, and "Stock decremented in the same transaction. Staff notified to prepare it."

## Reliability notes

`bunn.confirm_order` returns a status instead of failing silently: `not_found`, `stale_revision`, `needs_explicit_confirmation` (no yes, or the yes came in the same turn as the draft), `missing_details`, `price_changed` (new revision, confirm again), `insufficient_stock`, `already_confirmed` (a replay returns the same order reference thanks to the unique idempotency key).

## Code

- Node `Confirm Order (one PostgreSQL transaction)`: [workflows/Bunn-Tool-Orders.json, lines 400–420](../../workflows/Bunn-Tool-Orders.json#L400-L420)
- Function: [`bunn.confirm_order` in database/schema.sql, lines 691–838](../../database/schema.sql#L691-L838)
- Draft: [`bunn.save_order_draft`](../../database/schema.sql#L620)
- Diagram: [customer order sequence](../ARCHITECTURE.md#1-customer-order-sequence)
