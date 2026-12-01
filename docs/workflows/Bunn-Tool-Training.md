# Bunn-Tool-Training

[← Workflow gallery](README.md) · [← Bunn-Tool-Orders](Bunn-Tool-Orders.md) · [Bunn-Tool-Support →](Bunn-Tool-Support.md)

**Training options, booking proposals, atomic seat reservation and policy-checked rescheduling.**

![n8n canvas of Bunn-Tool-Training: Route Training Action with six PostgreSQL nodes merging into Collect Training Result, Email To Send?, Send Booking Email Now and Report Result + Email Outcome](../images/workflows/Bunn-Tool-Training.png)

*Six actions, six database functions, one shared exit. Notice the safety rules are not visible on the canvas: they live inside the PostgreSQL functions such as `Confirm Booking (atomic seat reservation)`.*

| | |
|---|---|
| **Area** | Sales and support |
| **State** | Published |
| **What starts it** | `Training Tool Input`, called by six tools of `Training_and_Booking_Agent` and by [Bunn-Test-Harness](Bunn-Test-Harness.md) ("customer B"). |
| **What it reads** | `training_offerings`, `training_slots`, `training_meetings`, and the active policy value `reschedule_deadline_hours` from the knowledge base. |
| **What it changes** | `booking_proposals`, `bookings`, `booking_changes`, `training_slots.seats_taken`, `notification_outbox`. |
| **Where its output goes** | Options, a proposal `BP-…`, a booking `BN-BKG-…` or a change `CHG-…` to the agent; emails via [Bunn-Notification-Dispatcher](Bunn-Notification-Dispatcher.md). |
| **Export** | [`workflows/Bunn-Tool-Training.json`](../../workflows/Bunn-Tool-Training.json) (workflow ID `bunnWfTraining01`) |

## Bunn example

Last-seat race: customer A and customer B both hold proposals for the last seat of `SES-HB-ZAM-A`. `bunn.confirm_booking` locks the slot row (`SELECT … FOR UPDATE`); the first commit wins (`BN-BKG-000001`), the second gets `slot_full` plus the nearest alternative (`SES-HB-HEL-B`). Replaying the winner's confirmation returns `already_confirmed` with the same reference.

## Reliability notes

Rescheduling locks both slots in a fixed order and re-checks the deadline from the active Notion version (stored as `policy_snapshot`). If the target fills before the customer says yes, the result is `target_full` and the original booking is untouched.
