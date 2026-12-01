# V1 → V2 demo

Both changes edit the **same existing records**. Do not create new pages or rows, and do not re-import.

## Change 1: rescheduling deadline 24 h → 48 h (Notion)

1. Open the existing **Bunn Store Policies** page in your Notion library.
2. In section **4.2 Rescheduling deadline (Clause SP-4.2)**, change both "24" in the paragraph to "48".
3. Change the line `Policy value: reschedule_deadline_hours = 24` to `Policy value: reschedule_deadline_hours = 48`.

   `3-Store-Policies.V2.md` in this folder is the complete page after the edit, if you want to compare.

**Run the update** (either):
- Wait for the published **Bunn-Notion-Sync** (every 10 minutes it re-indexes pages whose `last_edited_time` is newer than the indexed version), or
- open Bunn-Notion-Sync → **Execute workflow**. The full run re-checks all four pages; the three unchanged ones are skipped by fingerprint.

**What happens:** Bunn-Notion-Index-Page stages version 2 (chunks + `reschedule_deadline_hours = 48`). It then switches `kb_documents.active_version_id` in one transaction. Version 1 becomes `superseded`. The policy text the assistant cites and the value `bunn.propose_reschedule()` / `bunn.confirm_reschedule()` enforce come from the same version.

**Check:**
```sql
SELECT v.version_no, v.status, pv.value
FROM bunn.kb_versions v JOIN bunn.kb_documents d USING (page_id)
LEFT JOIN bunn.kb_policy_values pv ON pv.version_id = v.id
WHERE d.title ILIKE '%Store Policies%' ORDER BY v.version_no;
-- expected: 1 | superseded | 24   and   2 | active | 48
SELECT bunn.active_policy('reschedule_deadline_hours');   -- value 48, clause SP-4.2, version_no 2
```

## Change 2: House Blend 250 g EGP 280 → 310 (Airtable)

1. In the **ProductPrices** table, open the existing record **BUNN-HB-250**.
2. Change **PriceEGP** from `280` to `310`. Leave every other field as it is.

**Run the update:** nothing to run. Prices are read live from Airtable (Bunn-Pricing-Lookup) every time the catalog is shown or a quote is made or confirmed. The House Blend custom-weight price changes too, because it is derived from the 250 g price: 100 g goes from EGP 125 to EGP 140.

If a customer holds an **open draft** priced at 280, confirming it now returns `price_changed`. The assistant shows the revised total and asks for a fresh confirmation.

## Historical orders keep the agreed price

Confirmed orders store a snapshot: `orders.subtotal_egp`, `orders.delivery_fee_egp`, `orders.total_egp`, `order_items.unit_price_egp` and the full `orders.quote_snapshot` with the Airtable price keys used. Nothing reads Airtable for an existing order.

```sql
SELECT o.ref, i.product_name, i.size_label, i.unit_price_egp, o.total_egp
FROM bunn.orders o JOIN bunn.order_items i ON i.order_id = o.id
WHERE o.ref = 'BN-ORD-900001';
-- still: House Blend | 250 g | 280.00 | 280.00
```

In Telegram, "Show me my past orders" calls `get_my_orders_and_bookings`, which returns `agreed_unit_price_egp = 280` for BN-ORD-900001.

## Back to V1

Edit the same Notion page and Airtable record back (48 → 24, 310 → 280) and run the sync again. Notion creates version 3 with the 24 h text; the fingerprint is compared with the active version only.
