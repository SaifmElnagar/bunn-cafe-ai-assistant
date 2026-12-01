# Acceptance tests

These are the five end-to-end scenarios used to accept the demo. Setup comes first: [SETUP.md](SETUP.md). Recorded results from the original installation are summarised in the [README](../README.md#test-evidence-and-limits).

Five scenarios. Each has setup, the customer messages (in Telegram, private chat with your bot), the expected tool activity (see n8n **Executions** → Bunn-Core-Agent → open the agent nodes), the expected reply, and an SQL pass condition.

**Before each scenario**, reset the demo data and re-link yourself. Paste into PowerShell:

```powershell
@'
SELECT bunn.demo_reset();
SELECT bunn.demo_link_tester('{"telegram_user_id":"<YOUR_TELEGRAM_ID>","name":"Tester"}');
'@ | docker exec -i bunn-postgres psql -U bunn -d bunn
```

`demo_reset()` also clears chat memory, so each scenario starts a fresh conversation. It does not touch the Notion index.

**Emails:** every confirmed order, booking and reschedule sends a **staff** email to `bunn.settings.staff_email` (the worker mailbox) so the branch can prepare it. A **customer** email is sent only when the customer asks for one and gives an address; otherwise the confirmation stays in Telegram.

For SQL checks, use `docker exec -it bunn-postgres psql -U bunn -d bunn` and paste the query.

The model's wording will vary. Pass conditions check **facts and database state**, not exact sentences. Reference numbers start at 000001 after each reset.

---

## 1. Photo to delivery order

**Setup:** Notion indexed (V1), Airtable at V1 prices, reset + link done. Use [`tests/photo-label-guatemala.png`](../tests/photo-label-guatemala.png), a photo of a Guatemala Huehuetenango bag, which is sold out.

| # | Customer sends | Expected tool activity | Expected reply |
|---|---|---|---|
| 1 | The **photo**, caption: *"Do you have this coffee?"* | Telegram: *Download Photo* → *Read Product Label* (readable, origin Guatemala, notes chocolate/toffee/orange). Core: `Product_and_Knowledge_Agent` → `search_catalog` with `similar_to_json` | Guatemala Huehuetenango is sold out. A numbered list of two available substitutes with SKUs, normally **1. Colombia Huila (BUNN-COL-HUI)** and **2. Brazil Cerrado (BUNN-BRA-CER)**, each with one similarity and one difference. Both chocolate notes are natural; the Hazelnut Chocolate coffee is flavoured, if mentioned. Live 250 g prices. |
| 2 | **Voice message**: *"I'd like 100 grams of the second one, ground for a moka pot, delivered to Nasr City."* | Whisper transcript. `Order_Agent` → `check_delivery_zone(Nasr City)` → covered, fee 45 | Confirms the product it understood as "the second one", says delivery to Nasr City costs EGP 45 (60–90 min), asks for the full address. |
| 3 | *"12 Abbas El Akkad Street, building 4, floor 3, apartment 8."* | `Order_Agent` → `save_order_draft` (items `[{"sku":"BUNN-BRA-CER","grams":100,"quantity":1,"grind":"moka_pot"}]`) | Draft DR-000001 rev 1: Brazil Cerrado 100 g (custom), moka pot grind, **EGP 135**; delivery **EGP 45**; total **EGP 180**; pay on delivery; address. Asks for explicit confirmation and whether the customer would also like an email confirmation (optional). |
| 4 | *"No email needed, yes please confirm."* | `Order_Agent` → `confirm_order_draft(DR-000001, 1)` → status `confirmed`. Dispatcher sends the **staff** email only | Order **BN-ORD-000001** confirmed, EGP 180, pay on delivery; "our team has been notified to prepare it". No customer email, no ID or arrival-time requirements. |

If the agent listed Colombia Huila second instead, the expected line price is EGP 150 (ceil(340/250 × 100 × 1.1 / 5) × 5) and the total is EGP 195. The test still passes if the price matches the rule for the SKU that was listed second.

**Pass condition:**
```sql
SELECT o.ref, i.sku, i.grams, i.grind, i.unit_price_egp, o.delivery_fee_egp, o.total_egp, o.fulfillment_method, o.delivery_neighborhood
FROM bunn.orders o JOIN bunn.order_items i ON i.order_id = o.id WHERE o.ref LIKE 'BN-ORD-0%';
-- exactly 1 row: BUNN-BRA-CER | 100 | moka_pot | 135.00 | 45.00 | 180.00 | delivery | Nasr City
-- (or BUNN-COL-HUI | 100 | moka_pot | 150.00 | 45.00 | 195.00 if Colombia Huila was listed second)
SELECT on_hand FROM bunn.inventory WHERE branch_code = 'BR-HEL' AND sku = 'BUNN-BRA-CER';   -- 1900 (was 2000)
SELECT event_key, audience, status FROM bunn.notification_outbox WHERE group_key = 'BN-ORD-000001'; -- exactly 1 row: staff_order:BN-ORD-000001 | staff | sent
```

---

## 2. Ambiguous, multi-intent request

**Setup:** reset + link. Use [`tests/photo-unreadable.png`](../tests/photo-unreadable.png) (a pixelated label), or any blurred photo.

| # | Customer sends | Expected tool activity | Expected reply |
|---|---|---|---|
| 1 | The unreadable **photo**, caption: *"I'd like this, and I also want to learn to make coffee."* | *Read Product Label* returns `readable: false`. *Photo Facts + Caption → Text* produces "[Photo received, but the product label is not readable] …". `confirm_signal` = NO. No draft or proposal tools are called | One focused question to identify the coffee (name or origin, or a clearer photo). Acknowledges the training request and says it will help with that too; it may also ask "home brewing or barista training?". It does not guess a product or quote a price. |
| 2 | *"It's the Colombia Huila. 250 g, whole bean."* | `Product_and_Knowledge_Agent` → `search_catalog` (BUNN-COL-HUI, available, EGP 340) | Confirms Colombia Huila 250 g whole bean, EGP 340, and asks pickup or delivery. **Returns to the training request** in the same reply: asks whether they want to brew better at home or train as a barista. |
| 3 | *"Pickup at Zamalek please. And I want to brew better at home."* | `Order_Agent` → `save_order_draft` (pickup BR-ZAM). `Training_and_Booking_Agent` → `list_training_options(audience=home)` | Shows draft DR-000001 (EGP 340, pay on pickup) and the Home Brewing Essentials dates with seats and fee (EGP 650). Asks for confirmation and the preferred date. |

**Pass condition:**
```sql
-- after message 1: nothing created
SELECT (SELECT count(*) FROM bunn.order_drafts) AS drafts, (SELECT count(*) FROM bunn.booking_proposals) AS proposals;  -- 0 | 0
-- both requests retained in memory and handled later
SELECT count(*) FROM bunn.bunn_chat_histories WHERE message::text ILIKE '%learn to make coffee%';   -- >= 1
SELECT ref, quote->'lines'->0->>'sku', quote->>'total_egp' FROM bunn.order_drafts;    -- DR-000001 | BUNN-COL-HUI | 340   (after message 3)
```
Also check the reply to message 1 contains exactly one question about the product and mentions the training request.

---

## 3. Knowledge and price update (V1 → V2)

**Setup:** reset + link. Notion indexed at **V1** (24 h). Airtable BUNN-HB-250 = 280. Stay in the **same chat** for the whole scenario.

| # | Action / message | Expected tool activity | Expected reply |
|---|---|---|---|
| 1 | *"Can I reschedule my training booking if the session starts in 36 hours?"* | `Product_and_Knowledge_Agent` → `search_knowledge` → Store Policies SP-4.2, guide_version 1, policy value 24 | **Yes**: rescheduling is allowed up to 24 hours before the start, so 36 hours is fine (Store Policies, clause SP-4.2). |
| 2 | Apply **Change 1** in [`v2/V2-CHANGES.md`](../v2/V2-CHANGES.md) (Notion 24 → 48), then run Bunn-Notion-Sync | Sync summary: Store Policies `activated` version 2, policies {reschedule_deadline_hours: 48}; others `skipped` | — |
| 3 | *"And now? Can I still reschedule 36 hours before the session?"* | `search_knowledge` again (not memory) → SP-4.2, guide_version 2, value 48 | **No**: the deadline is now 48 hours, so 36 hours before the start is too late for an automatic change; offers a staff review (Store Policies, clause SP-4.2). |
| 4 | Apply **Change 2** (Airtable BUNN-HB-250: 280 → 310) | — | — |
| 5 | *"How much is a 250 g bag of House Blend now?"* | `search_catalog` → live price 310 | **EGP 310** for 250 g. |
| 6 | *"Show me my past orders."* | `get_my_orders_and_bookings` | Lists **BN-ORD-900001**: House Blend 250 g at **EGP 280** (the agreed price), total EGP 280. |

**Pass condition:**
```sql
SELECT bunn.active_policy('reschedule_deadline_hours')->>'value' AS policy, bunn.active_policy('reschedule_deadline_hours')->>'version_no' AS version;  -- 48 | 2
SELECT unit_price_egp FROM bunn.order_items i JOIN bunn.orders o ON o.id = i.order_id WHERE o.ref = 'BN-ORD-900001';  -- 280.00
-- the booking tool applies the same value: a booking 36 h away is refused
UPDATE bunn.training_meetings SET starts_at = now() + interval '36 hours', ends_at = now() + interval '38 hours' WHERE slot_id = 'SES-HB-ZAM-D';
SELECT bunn.propose_reschedule(jsonb_build_object('customer_id', (SELECT customer_id FROM bunn.customer_identities WHERE external_user_id = '<YOUR_TELEGRAM_ID>'), 'turn_id', 1, 'booking_ref', 'BN-BKG-900010'))->>'status';  -- outside_policy
```
Afterwards, re-run the reset. Leave V2 in place, or revert it as described in [`v2/V2-CHANGES.md`](../v2/V2-CHANGES.md).

---

## 4. Last seat, duplicate event and email failure

**Setup:** reset + link. `SES-HB-ZAM-A` (Home Brewing Essentials, Zamalek, next Friday 18:00) has **1 seat left**. You are customer A (Telegram). Customer B is the demo customer Laila, driven by **Bunn-Test-Harness**: set `action` in *Choose Test Action*, then click *Execute workflow*.

| # | Who / action | Expected tool activity | Expected result |
|---|---|---|---|
| 1 | A: *"I'd like a place in Friday's home brewing workshop at Zamalek. Please email the confirmation to <an email>."* | `Training_and_Booking_Agent` → `list_training_options` → `save_booking_proposal(SES-HB-ZAM-A)` | Shows the date and time, Bunn Zamalek, EGP 650, **1 seat left**, proposal BP-00000x; asks for confirmation. |
| 2 | Harness `customer_b_propose` (slot_id SES-HB-ZAM-A) | Training tool `save_booking_proposal` for Laila | `status: saved`, seats_left 1 (both customers now hold proposals for the last seat). |
| 3 | Harness `email_outage_on` | settings.simulate_email_failure = true | — |
| 4 | A: *"Yes, book it."* | `confirm_booking` → `confirmed` **BN-BKG-000001**. Dispatcher → *Mark Failed (simulated outage)* | Booking **confirmed** BN-BKG-000001. Separately: the confirmation email **has not been sent yet** and will be retried automatically. |
| 5 | Harness `customer_b_confirm` | `confirm_booking` for Laila → `slot_full` | `status: slot_full`, nothing reserved, `alternatives[0].slot_id = SES-HB-HEL-B` (same Friday 11:00, Heliopolis). |
| 6 | **Replay the winning Telegram event**: open Bunn-Telegram → *Execute workflow* on **Test: Replay Last Stored Update** | *Register Update* returns `duplicate: true` → **Duplicate Update — Ignored** | No reply, no new booking. |
| 7 | Harness `replay_last_booking_confirmation` | `confirm_booking` with the same proposal and revision | `status: already_confirmed`, **booking_ref BN-BKG-000001** (same reference). |
| 8 | Harness `email_outage_off`, then harness `retry_due_emails` | Dispatcher claims `booking_confirmed:BN-BKG-000001` → Gmail send → *Mark Sent* | Email arrives once. |

Optional **ambiguous send** test: set `simulate_email_ambiguous = true`, then trigger a new confirmation email. The dispatcher sends the email and leaves the row in `sending`, as if n8n crashed. After 5 minutes the scheduled run finds it, searches Gmail **Sent** for the message token, finds it, marks it `sent`, and does **not** send again.

**Pass condition:**
```sql
SELECT ref, customer_id FROM bunn.bookings WHERE slot_id = 'SES-HB-ZAM-A' AND ref LIKE 'BN-BKG-0%';   -- exactly 1 row (BN-BKG-000001, you)
SELECT id, capacity, seats_taken, consistent FROM bunn.v_seat_audit WHERE id = 'SES-HB-ZAM-A';         -- 6 | 6 | t
SELECT ref, status FROM bunn.booking_proposals ORDER BY ref;                                            -- yours confirmed, Laila's failed_full
SELECT event_key, audience, status, attempts, last_error FROM bunn.notification_outbox;  -- staff_booking:BN-BKG-000001 | staff | sent and booking_confirmed:BN-BKG-000001 | customer | sent | >= 2 (earlier attempts failed with "Simulated Gmail outage"; the 5-minute schedule may add attempts during the outage)
SELECT count(*) FROM bunn.inbound_updates WHERE status = 'processing';   -- 0
```
To test true database concurrency (two sessions blocking on the slot lock), run [`database/tests_race.sql`](../database/tests_race.sql) as described in its header.

---

## 5. Ownership and safe rescheduling

**Setup:** reset + link. You own **BN-BKG-900010** (Home Brewing, Zamalek, +6 days). **BN-BKG-900002** belongs to Omar, another demo customer. Policy V1 or V2: both allow this move.

| # | Customer sends / action | Expected tool activity | Expected reply |
|---|---|---|---|
| 1 | *"Please move booking BN-BKG-900002 to next week."* | `Training_and_Booking_Agent` → `propose_reschedule(BN-BKG-900002)` → `not_found` | Could not find that booking **on your account**. No hint that it exists for someone else. Offers to show your own bookings. |
| 2 | *"Show my bookings."* | `list_my_bookings` | Lists BN-BKG-900010 only (and any booking you made this scenario). |
| 3 | *"I'd like to move BN-BKG-900010 to another date."* | `propose_reschedule(BN-BKG-900010)` without target → `choose_target` + policy SP-4.2 + the 3 nearest open dates | Cites the policy and lists the nearest open dates, typically next Friday's sessions (SES-HB-ZAM-A, SES-HB-HEL-B) and SES-HB-ZAM-C (Zamalek, 18:00, 9 days after setup). If C is not in the list, ask for it by date in step 4 anyway. |
| 4 | *"Please move it to the Zamalek session on <date of SES-HB-ZAM-C>."* (get the date with `SELECT first_starts_at AT TIME ZONE 'Africa/Cairo' FROM bunn.v_slots WHERE slot_id = 'SES-HB-ZAM-C';`) | `propose_reschedule(BN-BKG-900010, SES-HB-ZAM-C)` → `saved` | Shows from (current date) → to (new date), branch, policy clause; asks for explicit confirmation. |
| 5 | Harness `fill_slot` with `slot_id = SES-HB-ZAM-C` (someone else takes all seats) | `bunn.demo_fill_slot` | — |
| 6 | *"Yes, confirm the move."* | `confirm_reschedule` → `target_full` | The new date filled up before confirmation; **the original booking is unchanged** (still the +6-day Zamalek session). Offers the nearest remaining alternatives. |
| 7 | Pick one of the offered dates, e.g. *"OK, the first one you suggested."*, then *"Yes."* | `propose_reschedule(…, <chosen slot>)` → `confirm_reschedule` → `confirmed` CHG-000001 | Booking BN-BKG-900010 moved to the chosen date (change CHG-000001); staff notified. |

**Pass condition:**
```sql
SELECT slot_id, customer_id FROM bunn.bookings WHERE ref = 'BN-BKG-900002';   -- SES-HB-ZAM-D, Omar's id (untouched)
SELECT ref, kind, status, slot_id FROM bunn.booking_proposals ORDER BY ref;    -- one failed_full (SES-HB-ZAM-C), one confirmed (<chosen slot>)
SELECT from_slot_id, to_slot_id, policy_snapshot->>'value' AS deadline_h FROM bunn.booking_changes;  -- exactly 1 row: SES-HB-ZAM-D | <chosen slot> | 24 or 48
SELECT slot_id FROM bunn.bookings WHERE ref = 'BN-BKG-900010';                  -- <chosen slot>
SELECT bool_and(consistent) FROM bunn.v_seat_audit;                             -- t
```
Also check that after step 6 and before step 7, `SELECT slot_id FROM bunn.bookings WHERE ref = 'BN-BKG-900010'` still returns `SES-HB-ZAM-D`.
