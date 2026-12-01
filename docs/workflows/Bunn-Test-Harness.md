# Bunn-Test-Harness

[← Workflow gallery](README.md) · [← Bunn-Staff-Console](Bunn-Staff-Console.md) · [Bunn-Setup-Check →](Bunn-Setup-Check.md)

**Deterministic helpers for the acceptance tests: a second customer, replays, an email outage, a full slot.**

![n8n canvas of Bunn-Test-Harness: Run Test Action, Choose Test Action, Route Test Action with seven test routes](../images/workflows/Bunn-Test-Harness.png)

*One switch, seven test actions. The "Customer B …" and "Replay …" routes call `bunnWfTraining01`, the same tool workflow the Telegram bot uses.*

| | |
|---|---|
| **Area** | Email and operations |
| **State** | Manual (not published) |
| **What starts it** | `Run Test Action` (manual). Set `action` in `Choose Test Action`. |
| **What it reads** | Demo customer "Laila" (fictional) and test settings. |
| **What it changes** | Test data only: proposals and bookings for customer B, `simulate_email_failure`, due emails, a full slot. |
| **Where its output goes** | Calls [Bunn-Tool-Training](Bunn-Tool-Training.md) exactly as the bot would, or [Bunn-Notification-Dispatcher](Bunn-Notification-Dispatcher.md). |
| **Export** | [`workflows/Bunn-Test-Harness.json`](../../workflows/Bunn-Test-Harness.json) (workflow ID `bunnWfTestHarnes`) |

## Bunn example

Actions: `customer_b_propose`, `customer_b_confirm`, `replay_last_booking_confirmation`, `email_outage_on`, `email_outage_off`, `retry_due_emails`, `fill_slot` — the building blocks of the last-seat and email-outage scenario.

## Reliability notes

Never run it against a shop with real customers.
