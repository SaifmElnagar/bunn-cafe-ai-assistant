-- =====================================================================
-- Bunn — database-level transaction tests (no n8n, no OpenAI needed)
-- Run:  psql -v ON_ERROR_STOP=1 -f tests_transactions.sql
-- Each check RAISEs an exception on failure. The whole script runs in one transaction and ends
-- with ROLLBACK, so it is safe to run against a database that already holds your demo data.
-- The concurrent last-seat race is in tests_race.sh (two parallel sessions).
-- =====================================================================
\set QUIET on
-- Everything below runs in ONE transaction and is rolled back at the end:
-- your demo data and indexed Notion content are left exactly as they were (only sequences advance).
BEGIN;
-- hide real indexed pages inside this transaction so the synthetic test page is the only policy source
UPDATE bunn.kb_documents SET status = 'removed', active_version_id = NULL;
SELECT bunn.demo_reset();
SELECT bunn.demo_link_tester('{"telegram_user_id":"111","email":"tester@example.com","name":"Tester"}');

-- Helper for assertions
CREATE OR REPLACE FUNCTION pg_temp.ok(cond boolean, label text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN IF cond IS NOT TRUE THEN RAISE EXCEPTION 'FAILED: %', label; END IF; RETURN 'PASS: ' || label; END $$;

-- ---------- 1. Inbound dedupe, identity, conversation, turn ordering ----------
CREATE TEMP TABLE t AS SELECT bunn.register_inbound('{"channel":"telegram","external_user_id":"111","chat_id":"111","message_id":"1","update_id":5001,"input_type":"text","raw_text":"hi"}') AS r1;
SELECT pg_temp.ok((r1->>'duplicate')::boolean = false, 'first update registered') FROM t;
SELECT pg_temp.ok((bunn.register_inbound('{"channel":"telegram","external_user_id":"111","chat_id":"111","message_id":"1","update_id":5001}')->>'duplicate')::boolean, 'duplicate update rejected');
SELECT pg_temp.ok((SELECT customer_id FROM bunn.customer_identities WHERE external_user_id='111') = (r1->>'customer_id')::uuid, 'identity derived from Telegram user id') FROM t;
ALTER TABLE t ADD COLUMN r2 jsonb;
UPDATE t SET r2 = bunn.register_inbound('{"channel":"telegram","external_user_id":"111","chat_id":"111","message_id":"2","update_id":5002,"input_type":"text","raw_text":"second"}');
SELECT pg_temp.ok(r1->>'conversation_id' = r2->>'conversation_id', 'same server-generated conversation id') FROM t;
-- Turn 2 cannot start while turn 1 is pending: begin_turn with a short wait must be forced
SELECT pg_temp.ok((bunn.begin_turn(jsonb_build_object('turn_id', r2->'turn_id', 'conversation_id', r2->'conversation_id', 'normalized_text','second','max_wait_seconds',1))->>'forced')::boolean,
                  'newer turn waits for older pending turn (forced after timeout)') FROM t;
SELECT bunn.release_turn(jsonb_build_object('turn_id', r2->'turn_id', 'conversation_id', r2->'conversation_id', 'status','done')) FROM t;
SELECT pg_temp.ok(NOT (bunn.begin_turn(jsonb_build_object('turn_id', r1->'turn_id', 'conversation_id', r1->'conversation_id', 'normalized_text','hi','max_wait_seconds',1))->>'forced')::boolean,
                  'oldest turn acquires lease immediately') FROM t;
SELECT bunn.release_turn(jsonb_build_object('turn_id', r1->'turn_id', 'conversation_id', r1->'conversation_id', 'status','done')) FROM t;

-- ---------- 2. Order draft -> explicit confirmation -> commit -> replay ----------
CREATE TEMP TABLE q AS SELECT jsonb_build_object(
  'currency','EGP',
  'lines', jsonb_build_array(jsonb_build_object('sku','BUNN-BRA-CER','name','Brazil Cerrado','category','coffee','size_label','100 g (custom)',
           'grams',100,'quantity',1,'grind','moka_pot','unit_price_egp',135,'line_total_egp',135,'price_key','BUNN-BRA-CER-CUSTOM')),
  'fulfillment', jsonb_build_object('method','delivery','branch_code','BR-HEL','neighborhood','Nasr City','address','12 Abbas El Akkad St, Nasr City','eta','60–90 min'),
  'subtotal_egp',135,'delivery_fee_egp',45,'total_egp',180,'price_fingerprint','BUNN-BRA-CER-CUSTOM:135|ZONE-NASR:45') AS quote;

ALTER TABLE t ADD COLUMN d jsonb;
UPDATE t SET d = bunn.save_order_draft(jsonb_build_object('customer_id', r1->'customer_id', 'conversation_id', r1->'conversation_id',
              'turn_id', r1->'turn_id', 'quote', (SELECT quote FROM q), 'notify_email','tester@example.com'));
SELECT pg_temp.ok(d->>'status' = 'saved' AND (d->>'revision')::int = 1, 'draft saved rev 1') FROM t;
-- same turn confirmation is refused (quote not yet shown in an earlier turn)
SELECT pg_temp.ok(bunn.confirm_order(jsonb_build_object('customer_id', r1->'customer_id', 'draft_ref', d->'draft_ref', 'revision', 1,
                  'turn_id', r1->'turn_id', 'confirm_signal', true, 'fresh_quote', (SELECT quote FROM q)))->>'status' = 'needs_explicit_confirmation',
                  'confirmation in the same turn as the quote is refused') FROM t;
-- later turn without explicit yes is refused
SELECT pg_temp.ok(bunn.confirm_order(jsonb_build_object('customer_id', r1->'customer_id', 'draft_ref', d->'draft_ref', 'revision', 1,
                  'turn_id', r2->'turn_id', 'confirm_signal', false, 'fresh_quote', (SELECT quote FROM q)))->>'status' = 'needs_explicit_confirmation',
                  'no explicit confirmation -> refused') FROM t;
-- another customer cannot confirm it
SELECT pg_temp.ok(bunn.confirm_order(jsonb_build_object('customer_id', (SELECT customer_id FROM bunn.customer_identities WHERE external_user_id='900000002'),
                  'draft_ref', d->'draft_ref', 'revision', 1, 'turn_id', r2->'turn_id', 'confirm_signal', true, 'fresh_quote', (SELECT quote FROM q)))->>'status' = 'not_found',
                  'draft ownership enforced') FROM t;
-- wrong revision
SELECT pg_temp.ok(bunn.confirm_order(jsonb_build_object('customer_id', r1->'customer_id', 'draft_ref', d->'draft_ref', 'revision', 7,
                  'turn_id', r2->'turn_id', 'confirm_signal', true, 'fresh_quote', (SELECT quote FROM q)))->>'status' = 'stale_revision',
                  'exact revision required') FROM t;
ALTER TABLE t ADD COLUMN c jsonb;
UPDATE t SET c = bunn.confirm_order(jsonb_build_object('customer_id', r1->'customer_id', 'draft_ref', d->'draft_ref', 'revision', 1,
                  'turn_id', r2->'turn_id', 'confirm_signal', true, 'fresh_quote', (SELECT quote FROM q)));
SELECT pg_temp.ok(c->>'status' = 'confirmed', 'order committed: ' || (c->>'order_ref')) FROM t;
SELECT pg_temp.ok((SELECT on_hand FROM bunn.inventory WHERE branch_code='BR-HEL' AND sku='BUNN-BRA-CER') = 1900, 'stock decremented by 100 g in same transaction');
SELECT pg_temp.ok((SELECT unit_price_egp FROM bunn.order_items i JOIN bunn.orders o ON o.id=i.order_id WHERE o.ref = c->>'order_ref') = 135
                  AND (SELECT delivery_fee_egp FROM bunn.orders WHERE ref = c->>'order_ref') = 45, 'price and fee snapshot stored') FROM t;
SELECT pg_temp.ok(bunn.confirm_order(jsonb_build_object('customer_id', r1->'customer_id', 'draft_ref', d->'draft_ref', 'revision', 1,
                  'turn_id', r2->'turn_id', 'confirm_signal', true, 'fresh_quote', (SELECT quote FROM q)))->>'order_ref' = c->>'order_ref',
                  'replayed confirmation returns the same order reference') FROM t;
SELECT pg_temp.ok((SELECT count(*) FROM bunn.orders WHERE customer_id = (r1->>'customer_id')::uuid AND ref LIKE 'BN-ORD-0%') = 1, 'exactly one order created') FROM t;
SELECT pg_temp.ok((SELECT on_hand FROM bunn.inventory WHERE branch_code='BR-HEL' AND sku='BUNN-BRA-CER') = 1900, 'replay did not decrement stock again');
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM bunn.notification_outbox WHERE event_key = 'order_confirmed:' || (c->>'order_ref')), 'confirmation email queued in outbox') FROM t;

-- ---------- 3. Price change between quote and confirmation ----------
ALTER TABLE t ADD COLUMN d2 jsonb, ADD COLUMN r3 jsonb;
UPDATE t SET d2 = bunn.save_order_draft(jsonb_build_object('customer_id', r1->'customer_id', 'conversation_id', r1->'conversation_id', 'turn_id', r2->'turn_id',
  'quote', jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('sku','BUNN-HB','name','House Blend','category','coffee','size_label','250 g','grams',250,'quantity',1,'grind','whole_bean','unit_price_egp',280,'line_total_egp',280,'price_key','BUNN-HB-250')),
           'fulfillment', jsonb_build_object('method','pickup','branch_code','BR-ZAM'), 'subtotal_egp',280,'delivery_fee_egp',0,'total_egp',280,'price_fingerprint','BUNN-HB-250:280|PICKUP:0')));
UPDATE t SET r3 = bunn.register_inbound('{"channel":"telegram","external_user_id":"111","chat_id":"111","message_id":"3","update_id":5003,"input_type":"text","raw_text":"yes"}');
ALTER TABLE t ADD COLUMN pc jsonb;
UPDATE t SET pc = bunn.confirm_order(jsonb_build_object('customer_id', r1->'customer_id', 'draft_ref', d2->'draft_ref', 'revision', d2->'revision', 'turn_id', r3->'turn_id', 'confirm_signal', true,
  'fresh_quote', jsonb_set(jsonb_set(d2->'quote','{price_fingerprint}','"BUNN-HB-250:310|PICKUP:0"'),'{total_egp}','310')));
SELECT pg_temp.ok(pc->>'status' = 'price_changed' AND (pc->>'revision')::int = (d2->>'revision')::int + 1, 'price change -> new revision, fresh confirmation required') FROM t;
SELECT pg_temp.ok(bunn.confirm_order(jsonb_build_object('customer_id', r1->'customer_id', 'draft_ref', d2->'draft_ref', 'revision', pc->'revision', 'turn_id', r3->'turn_id', 'confirm_signal', true,
  'fresh_quote', pc->'quote'))->>'status' = 'needs_explicit_confirmation', 'revised quote cannot be confirmed in the turn it was shown') FROM t;

-- ---------- 4. Insufficient stock ----------
UPDATE bunn.order_drafts SET status = 'cancelled' WHERE status = 'open';
ALTER TABLE t ADD COLUMN d3 jsonb, ADD COLUMN r4 jsonb;
UPDATE t SET d3 = bunn.save_order_draft(jsonb_build_object('customer_id', r1->'customer_id', 'turn_id', r3->'turn_id',
  'quote', jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('sku','BUNN-ETH-YRG','name','Ethiopia Yirgacheffe','category','coffee','size_label','250 g','grams',250,'quantity',1,'grind','v60_pour_over','unit_price_egp',380,'line_total_egp',380)),
           'fulfillment', jsonb_build_object('method','pickup','branch_code','BR-ZAM'), 'subtotal_egp',380,'delivery_fee_egp',0,'total_egp',380,'price_fingerprint','x')));
UPDATE t SET r4 = bunn.register_inbound('{"channel":"telegram","external_user_id":"111","chat_id":"111","message_id":"4","update_id":5004,"input_type":"text","raw_text":"yes"}');
SELECT pg_temp.ok(d3->>'all_in_stock' = 'false', 'stock preview flags shortage at quote time') FROM t;
SELECT pg_temp.ok(bunn.confirm_order(jsonb_build_object('customer_id', r1->'customer_id', 'draft_ref', d3->'draft_ref', 'revision', d3->'revision', 'turn_id', r4->'turn_id', 'confirm_signal', true,
  'fresh_quote', d3->'quote'))->>'status' = 'insufficient_stock', 'insufficient stock refused with alternatives') FROM t;
SELECT pg_temp.ok((SELECT on_hand FROM bunn.inventory WHERE branch_code='BR-ZAM' AND sku='BUNN-ETH-YRG') = 150, 'no stock change on refusal');

-- ---------- 4b. Plain "yes" without receipt vs receipt requested at confirmation ----------
UPDATE bunn.order_drafts SET status = 'cancelled' WHERE status = 'open';
ALTER TABLE t ADD COLUMN d4 jsonb, ADD COLUMN c4 jsonb, ADD COLUMN d5 jsonb, ADD COLUMN c5 jsonb;
UPDATE t SET d4 = bunn.save_order_draft(jsonb_build_object('customer_id', r1->'customer_id', 'turn_id', 30,
  'quote', jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('sku','BUNN-HB','name','House Blend','category','coffee','size_label','250 g','grams',250,'quantity',1,'grind','whole_bean','unit_price_egp',280,'line_total_egp',280)),
           'fulfillment', jsonb_build_object('method','pickup','branch_code','BR-ZAM'), 'subtotal_egp',280,'delivery_fee_egp',0,'total_egp',280,'price_fingerprint','hb')));
UPDATE t SET c4 = bunn.confirm_order(jsonb_build_object('customer_id', r1->'customer_id', 'draft_ref', d4->'draft_ref', 'revision', 0, 'turn_id', 31, 'confirm_signal', true, 'fresh_quote', d4->'quote'));
SELECT pg_temp.ok(c4->>'status' = 'confirmed' AND (c4->>'customer_email_requested')::boolean = false
                  AND NOT EXISTS (SELECT 1 FROM bunn.notification_outbox WHERE group_key = c4->>'order_ref' AND audience = 'customer'),
                  'plain yes: order placed, no customer receipt queued') FROM t;
UPDATE t SET d5 = bunn.save_order_draft(jsonb_build_object('customer_id', r1->'customer_id', 'turn_id', 32,
  'quote', jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('sku','BUNN-HB','name','House Blend','category','coffee','size_label','250 g','grams',250,'quantity',1,'grind','whole_bean','unit_price_egp',280,'line_total_egp',280)),
           'fulfillment', jsonb_build_object('method','pickup','branch_code','BR-ZAM'), 'subtotal_egp',280,'delivery_fee_egp',0,'total_egp',280,'price_fingerprint','hb')));
SELECT pg_temp.ok(bunn.confirm_order(jsonb_build_object('customer_id', r1->'customer_id', 'draft_ref', d5->'draft_ref', 'revision', 0, 'turn_id', 33, 'confirm_signal', true,
                  'fresh_quote', d5->'quote', 'notify_email', 'not-an-email'))->>'status' = 'invalid', 'invalid receipt address refused, nothing committed') FROM t;
UPDATE t SET c5 = bunn.confirm_order(jsonb_build_object('customer_id', r1->'customer_id', 'draft_ref', d5->'draft_ref', 'revision', 0, 'turn_id', 33, 'confirm_signal', true,
                  'fresh_quote', d5->'quote', 'notify_email', 'receipt@example.org'));
SELECT pg_temp.ok(c5->>'status' = 'confirmed' AND (c5->>'customer_email_requested')::boolean
                  AND (SELECT count(*) FROM bunn.notification_outbox WHERE group_key = c5->>'order_ref' AND audience = 'customer' AND recipient = 'receipt@example.org') = 1,
                  'receipt requested at confirmation: exactly one customer receipt queued') FROM t;

-- ---------- 5. Last seat (sequential; concurrent version in tests_race.sh) ----------
CREATE TEMP TABLE b AS SELECT
  (SELECT customer_id FROM bunn.customer_identities WHERE external_user_id='111') AS a,
  (SELECT customer_id FROM bunn.customer_identities WHERE external_user_id='900000002') AS laila;
ALTER TABLE b ADD COLUMN pa jsonb, ADD COLUMN pl jsonb, ADD COLUMN ca jsonb, ADD COLUMN cl jsonb;
UPDATE b SET pa = bunn.save_booking_proposal(jsonb_build_object('customer_id', a, 'turn_id', 10, 'slot_id','SES-HB-ZAM-A','notify_email','tester@example.com')),
             pl = bunn.save_booking_proposal(jsonb_build_object('customer_id', laila, 'turn_id', 10, 'slot_id','SES-HB-ZAM-A'));
SELECT pg_temp.ok(pa->>'status' = 'saved' AND pl->>'status' = 'saved', 'both customers see the last seat and get proposals') FROM b;
SELECT pg_temp.ok(bunn.save_booking_proposal(jsonb_build_object('customer_id', a, 'turn_id', 10, 'slot_id','SES-HB-HEL-B'))->>'status' = 'choose_one_date_first'
                  AND (SELECT slot_id FROM bunn.booking_proposals WHERE ref = pa->>'proposal_ref') = 'SES-HB-ZAM-A',
                  'one proposal per turn: a second date in the same turn is refused and the first is kept') FROM b;
UPDATE b SET ca = bunn.confirm_booking(jsonb_build_object('customer_id', a, 'proposal_ref', pa->'proposal_ref', 'revision', 1, 'turn_id', 11, 'confirm_signal', true));
UPDATE b SET cl = bunn.confirm_booking(jsonb_build_object('customer_id', laila, 'proposal_ref', pl->'proposal_ref', 'revision', 1, 'turn_id', 11, 'confirm_signal', true));
SELECT pg_temp.ok(ca->>'status' = 'confirmed', 'first confirmation wins the last seat: ' || (ca->>'booking_ref')) FROM b;
SELECT pg_temp.ok(cl->>'status' = 'slot_full' AND jsonb_array_length(cl->'alternatives') > 0
                  AND cl->'alternatives'->0->>'slot_id' = 'SES-HB-HEL-B', 'second customer gets slot_full + nearest alternative SES-HB-HEL-B') FROM b;
SELECT pg_temp.ok(bunn.confirm_booking(jsonb_build_object('customer_id', a, 'proposal_ref', pa->'proposal_ref', 'revision', 1, 'turn_id', 12, 'confirm_signal', true))->>'booking_ref' = ca->>'booking_ref',
                  'replayed winning confirmation returns the same booking ref') FROM b;
SELECT pg_temp.ok((SELECT seats_taken FROM bunn.training_slots WHERE id='SES-HB-ZAM-A') = 6, 'capacity never exceeded');
SELECT pg_temp.ok(bool_and(consistent), 'seats_taken equals sum of confirmed seats everywhere') FROM bunn.v_seat_audit;

-- ---------- 6. Knowledge: staging, activation, fingerprint skip, overlap guard, active filter ----------
CREATE TEMP TABLE k AS SELECT bunn.kb_begin_version('{"page_id":"pg-policies","title":"Store Policies","source_url":"https://notion.so/x","source_edited_at":"2026-11-01T10:00:00Z","content_text":"v1 text 24"}') AS v1;
SELECT bunn.kb_stage_chunks(jsonb_build_object('version_id', v1->'version_id', 'chunks', jsonb_build_array(jsonb_build_object('chunk_no',1,'section','4.2 Rescheduling','clause_id','SP-4.2','content','24 hours',
       'embedding', (SELECT '[' || string_agg('0.1', ',') || ']' FROM generate_series(1,1536)))),
       'policies', '[{"key":"reschedule_deadline_hours","value":"24","clause_id":"SP-4.2","section":"4.2 Rescheduling"}]'::jsonb)) FROM k;
SELECT pg_temp.ok(bunn.active_policy('reschedule_deadline_hours') IS NULL, 'staged version is NOT searchable before activation');
SELECT bunn.kb_activate_version(jsonb_build_object('version_id', v1->'version_id')) FROM k;
SELECT pg_temp.ok(bunn.active_policy('reschedule_deadline_hours')->>'value' = '24', 'V1 policy active (24 h)');
SELECT pg_temp.ok((bunn.kb_begin_version('{"page_id":"pg-policies","title":"Store Policies","source_edited_at":"2026-11-02T10:00:00Z","content_text":"v1 text 24"}')->>'skip')::boolean, 'unchanged fingerprint skipped');
-- newer job (edited 12:00) and an older overlapping job (edited 11:00) both stage; newer activates first
ALTER TABLE k ADD COLUMN vnew jsonb, ADD COLUMN vold jsonb;
UPDATE k SET vnew = bunn.kb_begin_version('{"page_id":"pg-policies","title":"Store Policies","source_edited_at":"2026-11-03T12:00:00Z","content_text":"v2 text 48"}'),
             vold = bunn.kb_begin_version('{"page_id":"pg-policies","title":"Store Policies","source_edited_at":"2026-11-03T11:00:00Z","content_text":"v1.5 text 36"}');
SELECT bunn.kb_stage_chunks(jsonb_build_object('version_id', vnew->'version_id', 'chunks', jsonb_build_array(jsonb_build_object('chunk_no',1,'section','4.2','clause_id','SP-4.2','content','48 hours',
       'embedding', (SELECT '[' || string_agg('0.2', ',') || ']' FROM generate_series(1,1536)))),
       'policies', '[{"key":"reschedule_deadline_hours","value":"48","clause_id":"SP-4.2"}]'::jsonb)) FROM k;
-- failure mid-way on a third job leaves the active version intact
SELECT bunn.kb_fail_version(jsonb_build_object('version_id', vold->'version_id', 'error', 'simulated embedding failure')) FROM k;
SELECT pg_temp.ok(bunn.active_policy('reschedule_deadline_hours')->>'value' = '24', 'failed job leaves previous version searchable');
SELECT bunn.kb_activate_version(jsonb_build_object('version_id', vnew->'version_id')) FROM k;
SELECT pg_temp.ok(bunn.active_policy('reschedule_deadline_hours')->>'value' = '48', 'V2 policy active (48 h), same version as text');
ALTER TABLE k ADD COLUMN vlate jsonb;
UPDATE k SET vlate = bunn.kb_begin_version('{"page_id":"pg-policies","title":"Store Policies","source_edited_at":"2026-11-03T11:30:00Z","content_text":"stale"}');
SELECT pg_temp.ok((vlate->>'skip')::boolean AND vlate->>'reason' = 'older_than_active', 'older overlapping job cannot overwrite newer version') FROM k;
SELECT pg_temp.ok((SELECT count(*) FROM jsonb_array_elements(bunn.kb_search(jsonb_build_object('embedding', (SELECT '[' || string_agg('0.1', ',') || ']' FROM generate_series(1,1536)), 'top_k', 10))->'results') x
                   WHERE x->>'text' = '24 hours') = 0, 'kb_search returns only the active version');
SELECT bunn.kb_reconcile('{"seen_page_ids":["some-other-page"]}');
SELECT pg_temp.ok(jsonb_array_length(bunn.kb_search(jsonb_build_object('embedding', (SELECT '[' || string_agg('0.1', ',') || ']' FROM generate_series(1,1536))))->'results') = 0, 'removed page excluded from search');
SELECT pg_temp.ok(bunn.active_policy('reschedule_deadline_hours') IS NULL, 'removed page policy no longer applies');

-- ---------- 7. Ownership + reschedule with target filling up ----------
ALTER TABLE b ADD COLUMN rs jsonb, ADD COLUMN rc jsonb;
UPDATE bunn.kb_documents SET status = 'active', active_version_id = (SELECT id FROM bunn.kb_versions WHERE version_no = 2 AND page_id='pg-policies') WHERE page_id = 'pg-policies';
SELECT pg_temp.ok(bunn.propose_reschedule(jsonb_build_object('customer_id', a, 'turn_id', 20, 'booking_ref','BN-BKG-900002','target_slot_id','SES-HB-ZAM-C'))->>'status' = 'not_found',
                  'cannot touch another customer''s booking (BN-BKG-900002)') FROM b;
SELECT pg_temp.ok((SELECT slot_id FROM bunn.bookings WHERE ref='BN-BKG-900002') = 'SES-HB-ZAM-D', 'other customer booking untouched');
UPDATE b SET rs = bunn.propose_reschedule(jsonb_build_object('customer_id', a, 'turn_id', 20, 'booking_ref','BN-BKG-900010','target_slot_id','SES-HB-ZAM-C'));
SELECT pg_temp.ok(rs->>'status' = 'saved', 'own booking reschedule proposal saved (policy ' || (rs->'policy'->>'value') || ' h)') FROM b;
SELECT bunn.demo_fill_slot('SES-HB-ZAM-C');
UPDATE b SET rc = bunn.confirm_reschedule(jsonb_build_object('customer_id', a, 'proposal_ref', rs->'proposal_ref', 'revision', rs->'revision', 'turn_id', 21, 'confirm_signal', true));
SELECT pg_temp.ok(rc->>'status' = 'target_full', 'target filled before confirmation -> target_full') FROM b;
SELECT pg_temp.ok((SELECT slot_id FROM bunn.bookings WHERE ref='BN-BKG-900010') = 'SES-HB-ZAM-D', 'original booking preserved');
SELECT pg_temp.ok(rc->'alternatives'->0->>'slot_id' IS NOT NULL AND rc->'alternatives'->0->>'slot_id' <> 'SES-HB-ZAM-C', 'alternative offered: ' || (rc->'alternatives'->0->>'slot_id')) FROM b;
UPDATE b SET rs = bunn.propose_reschedule(jsonb_build_object('customer_id', a, 'turn_id', 22, 'booking_ref','BN-BKG-900010','target_slot_id','SES-HB-HEL-E'));
UPDATE b SET rc = bunn.confirm_reschedule(jsonb_build_object('customer_id', a, 'proposal_ref', rs->'proposal_ref', 'revision', rs->'revision', 'turn_id', 23, 'confirm_signal', true));
SELECT pg_temp.ok(rc->>'status' = 'confirmed' AND (SELECT slot_id FROM bunn.bookings WHERE ref='BN-BKG-900010') = 'SES-HB-HEL-E', 'reschedule committed atomically: ' || (rc->>'change_ref')) FROM b;
SELECT pg_temp.ok(bool_and(consistent), 'seat counts consistent after moves') FROM bunn.v_seat_audit;
-- policy window: a booking 36 h away under the 48 h policy is refused
UPDATE bunn.training_meetings SET starts_at = now() + interval '36 hours', ends_at = now() + interval '38 hours' WHERE slot_id = 'SES-HB-HEL-E';
SELECT pg_temp.ok(bunn.propose_reschedule(jsonb_build_object('customer_id', a, 'turn_id', 24, 'booking_ref','BN-BKG-900010'))->>'status' = 'outside_policy', '36 h before start is outside the 48 h policy') FROM b;

-- ---------- 8. Handoff ----------
ALTER TABLE b ADD COLUMN tk jsonb;
UPDATE b SET tk = bunn.create_ticket(jsonb_build_object('customer_id', a, 'summary','Customer wants an exception','reason','policy_exception','booking_ref','BN-BKG-900010'));
SELECT pg_temp.ok(tk->>'status' = 'created', 'ticket created: ' || (tk->>'ticket_ref')) FROM b;
SELECT pg_temp.ok(bunn.propose_reschedule(jsonb_build_object('customer_id', a, 'turn_id', 25, 'booking_ref','BN-BKG-900010'))->>'status' = 'under_human_review', 'case locked while under human review') FROM b;
SELECT pg_temp.ok(bunn.create_ticket(jsonb_build_object('customer_id', a, 'summary','x','booking_ref','BN-BKG-900002'))->>'status' = 'reference_not_found', 'ticket cannot reference another customer''s booking') FROM b;
SELECT pg_temp.ok(bunn.return_to_automation(jsonb_build_object('ticket_ref', tk->'ticket_ref', 'staff_note','ok'))->>'status' = 'returned_to_automation', 'staff returns case to automation') FROM b;

-- ---------- 9. Outbox: failure, retry, ambiguous outcome ----------
UPDATE bunn.settings SET value = 'true' WHERE key = 'simulate_email_failure';
CREATE TEMP TABLE n AS SELECT * FROM bunn.claim_notifications('{"limit":1}') AS j;
SELECT pg_temp.ok((j->>'simulate_failure')::boolean, 'claim reports simulated Gmail outage') FROM n;
SELECT bunn.mark_notification(jsonb_build_object('id', j->'id', 'claim_token', j->'claim_token', 'outcome','failed','error','Simulated Gmail outage')) FROM n;
SELECT pg_temp.ok((SELECT status FROM bunn.notification_outbox WHERE id = (j->>'id')::bigint) = 'failed', 'failure recorded, transaction untouched') FROM n;
UPDATE bunn.settings SET value = 'false' WHERE key = 'simulate_email_failure';
UPDATE bunn.notification_outbox SET next_attempt_at = now() WHERE id = (SELECT (j->>'id')::bigint FROM n);
CREATE TEMP TABLE n2 AS SELECT * FROM bunn.claim_notifications(jsonb_build_object('event_key', (SELECT j->>'event_key' FROM n))) AS j;
SELECT pg_temp.ok((SELECT count(*) FROM n2) = 1 AND NOT (SELECT (j->>'was_ambiguous')::boolean FROM n2), 'retry claims the failed email');
-- simulate a crash after sending: row stays "sending" beyond the stale window
UPDATE bunn.notification_outbox SET claimed_at = now() - interval '10 minutes' WHERE id = (SELECT (j->>'id')::bigint FROM n2);
CREATE TEMP TABLE n3 AS SELECT * FROM bunn.claim_notifications(jsonb_build_object('event_key', (SELECT j->>'event_key' FROM n))) AS j;
SELECT pg_temp.ok((SELECT (j->>'was_ambiguous')::boolean FROM n3), 'stale "sending" row is reclaimed as AMBIGUOUS (check Gmail Sent first)');
SELECT pg_temp.ok((bunn.mark_notification(jsonb_build_object('id', (SELECT j->'id' FROM n2), 'claim_token', (SELECT j->'claim_token' FROM n2), 'outcome','sent'))->>'updated')::boolean = false, 'old claim token cannot finalise');
SELECT bunn.mark_notification(jsonb_build_object('id', j->'id', 'claim_token', j->'claim_token', 'outcome','sent','provider_message_id','found-in-sent')) FROM n3;
SELECT pg_temp.ok((SELECT status FROM bunn.notification_outbox WHERE event_key = (SELECT j->>'event_key' FROM n)) = 'sent', 'email marked sent exactly once');
-- Staff are notified for every confirmed order; the customer email exists only because notify_email was given
SELECT pg_temp.ok(CASE WHEN bunn.staff_email() IS NULL THEN true
                       ELSE EXISTS (SELECT 1 FROM bunn.notification_outbox WHERE event_key = 'staff_order:' || (c->>'order_ref') AND audience = 'staff') END,
                  'staff "prepare order" email queued (when staff_email is configured)') FROM t;
SELECT pg_temp.ok(bunn.notification_status(jsonb_build_object('event_key', c->>'order_ref'))->>'group' = c->>'order_ref'
                  AND (bunn.notification_status(jsonb_build_object('event_key', c->>'order_ref'))->>'status') <> 'not_requested',
                  'group status reports the customer email separately from staff') FROM t;

-- ---------- 10. Catalog search for photo substitutes ----------
SELECT pg_temp.ok((SELECT string_agg(x->>'sku', ',') FROM (SELECT x FROM jsonb_array_elements(bunn.catalog_search('{"category":"coffee","similar_to":{"origin":"Guatemala","roast":"medium","tasting_notes":["chocolate","toffee","orange"]},"limit":4}')->'products') x
                   WHERE (x->>'available')::boolean LIMIT 2) y) = 'BUNN-COL-HUI,BUNN-BRA-CER', 'photo substitutes for Guatemala: Colombia Huila, then Brazil Cerrado');

\echo 'ALL DATABASE TESTS PASSED'
ROLLBACK;
