# Bunn-Staff-Console

[← Workflow gallery](README.md) · [← Bunn-Notification-Dispatcher](Bunn-Notification-Dispatcher.md) · [Bunn-Test-Harness →](Bunn-Test-Harness.md)

**Lets staff return a hand-off case to automation and tell the customer.**

![n8n canvas of Bunn-Staff-Console: Staff: Run Manually, Ticket To Return, Resolve Ticket (return to automation), Notify Customer On Telegram?, Telegram: Tell Customer](../images/workflows/Bunn-Staff-Console.png)

*Edit `Ticket To Return`, then run. Staff never type customer IDs: the chat is looked up from the ticket.*

| | |
|---|---|
| **Area** | Email and operations |
| **State** | Manual (not published) |
| **What starts it** | `Staff: Run Manually` (Execute workflow in the editor). |
| **What it reads** | `Ticket To Return`: `ticket_ref`, `staff_note`, `notify_customer`. |
| **What it changes** | `bunn.return_to_automation` resolves the ticket and removes the "under human review" lock from the linked order or booking. |
| **Where its output goes** | `Telegram: Tell Customer` → "Update on your case BN-TCK-…: …" to the customer's most recent chat. |
| **Export** | [`workflows/Bunn-Staff-Console.json`](../../workflows/Bunn-Staff-Console.json) (workflow ID `bunnWfStaffCons1`) |

## Bunn example

Set `ticket_ref` = `BN-TCK-000001`, `staff_note` = "Approved as an exception.", run it; the bot can change that booking again.

## Reliability notes

Not run on the live installation; the same function was exercised by the database tests.
