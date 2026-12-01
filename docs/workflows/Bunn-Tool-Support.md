# Bunn-Tool-Support

[← Workflow gallery](README.md) · [← Bunn-Tool-Training](Bunn-Tool-Training.md) · [Bunn-Notion-Sync →](Bunn-Notion-Sync.md)

**After-sales lookups for the current customer only, and human hand-off tickets.**

![n8n canvas of Bunn-Tool-Support: Support Tool Input, Route Support Action, List My Orders & Bookings (owner only), Create Ticket & Mark Under Review, Email To Staff?, Notify Staff Now, Report Ticket Outcome](../images/workflows/Bunn-Tool-Support.png)

*Two routes chosen by `Route Support Action`: `list_my_records` (top) only reads the customer's own records; `create_handoff_ticket` (bottom) writes the ticket in `Create Ticket & Mark Under Review`, then `Email To Staff?` sends the staff email through `Notify Staff Now` (workflow `bunnWfNotify0001`).*

| | |
|---|---|
| **Area** | Sales and support |
| **State** | Published |
| **What starts it** | `Support Tool Input`, called by `get_my_orders_and_bookings` and `create_staff_handoff` (coordinator tools). |
| **What it reads** | `bunn.list_my_records` (the customer's own orders with agreed prices, bookings, open tickets). |
| **What it changes** | `bunn.create_ticket` writes `support_tickets`, marks the linked order/booking "under human review" and queues a staff email. |
| **Where its output goes** | Records or `BN-TCK-…` to the coordinator; `Notify Staff Now` → [Bunn-Notification-Dispatcher](Bunn-Notification-Dispatcher.md). |
| **Export** | [`workflows/Bunn-Tool-Support.json`](../../workflows/Bunn-Tool-Support.json) (workflow ID `bunnWfSupport001`) |

## Bunn example

"Show me my past orders." listed demo order BN-ORD-900001 at the agreed EGP 280 while Airtable already said EGP 310 for the same product — confirmed orders keep their price.

## Reliability notes

Ownership is enforced in SQL: someone else's reference looks exactly like a missing one. A case under human review cannot be changed by automation until staff return it with [Bunn-Staff-Console](Bunn-Staff-Console.md).
