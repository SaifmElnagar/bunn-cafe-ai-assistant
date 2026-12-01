# Bunn-Notification-Dispatcher

[← Workflow gallery](README.md) · [← Bunn-Tool-Knowledge-Search](Bunn-Tool-Knowledge-Search.md) · [Bunn-Staff-Console →](Bunn-Staff-Console.md)

**Sends queued emails from the outbox through Gmail with retries, without ever sending one twice.**

![n8n canvas of Bunn-Notification-Dispatcher: two triggers, Claim Due Notifications, Loop Each Email, ambiguity check with Gmail search, simulated-outage switch, Gmail: Send Email, crash simulation, Mark Sent and Mark Failed nodes](../images/workflows/Bunn-Notification-Dispatcher.png)

*Overview (18 nodes). Every "Mark …" node returns to `Loop Each Email`. The two "Demo: …" IF nodes are test switches controlled from Bunn-Test-Harness; in normal use both answer false.*

![Close-up of Previous Attempt Ambiguous?, Gmail: Search Sent For Token, Already In Sent?, Demo: Simulated Gmail Outage? and Gmail: Send Email](../images/workflows/Bunn-Notification-Dispatcher-closeup.png)

*Close-up of the duplicate-safe path: before resending an ambiguous email, the dispatcher searches Gmail Sent for its token (`Already In Sent?` → `Mark Sent (found in Gmail Sent)`).*

| | |
|---|---|
| **Area** | Email and operations |
| **State** | Published |
| **What starts it** | `When Called: Send Event Email` (right after a confirmation) and `Every 5 Minutes: Retry Due Emails`. |
| **What it reads** | `bunn.notification_outbox` via `bunn.claim_notifications` (`FOR UPDATE SKIP LOCKED`); Gmail Sent folder when a previous attempt is ambiguous. |
| **What it changes** | Outbox status: `sending` → `sent` / `failed` (back-off 2, 4, 6 … max 30 min) / `dead` after 6 attempts. |
| **Where its output goes** | Gmail messages; `Report Notification Status` (`staff_notified`, customer `email_sent`) to the caller. |
| **Export** | [`workflows/Bunn-Notification-Dispatcher.json`](../../workflows/Bunn-Notification-Dispatcher.json) (workflow ID `bunnWfNotify0001`) |

## Bunn example

Receipt test B produced two rows in one group: `staff_order:BN-ORD-000002` (worker mailbox) and `order_confirmed:BN-ORD-000002` (the receipt the customer asked for). Receipt test A produced only the staff row.

## Reliability notes

If n8n crashed right after Gmail accepted a message, the row stays `sending`; after 5 minutes `Previous Attempt Ambiguous?` → `Gmail: Search Sent For Token` looks for the row's unique token and marks it sent instead of resending. A Gmail failure never rolls back the order.
