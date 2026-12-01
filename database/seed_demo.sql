-- =====================================================================
-- Bunn — demo seed (run AFTER schema.sql)
-- All training dates are generated relative to the moment you run bunn.demo_reset().
-- Re-run at any time:  SELECT bunn.demo_reset();
-- Then link your own Telegram account:
--   SELECT bunn.demo_link_tester('{"telegram_user_id":"<your numeric id>","email":"you@example.com","name":"Your name"}');
-- =====================================================================

-- Cairo wall-clock time N days from today
CREATE OR REPLACE FUNCTION bunn.demo_at(p_days int, p_time time) RETURNS timestamptz LANGUAGE sql STABLE AS $$
  SELECT ((date_trunc('day', now() AT TIME ZONE 'Africa/Cairo') + make_interval(days => p_days) + p_time) AT TIME ZONE 'Africa/Cairo')
$$;

-- Days until the next Friday that is at least 2 days away (used for "Friday's workshop")
CREATE OR REPLACE FUNCTION bunn.demo_next_friday() RETURNS int LANGUAGE sql STABLE AS $$
  SELECT CASE WHEN d < 2 THEN d + 7 ELSE d END
    FROM (SELECT ((5 - extract(dow FROM now() AT TIME ZONE 'Africa/Cairo')::int) + 7) % 7 AS d) x
$$;

CREATE OR REPLACE FUNCTION bunn.demo_reset() RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_fri int := bunn.demo_next_friday();
  v_group uuid; v_laila uuid; v_omar uuid;
  i int;
BEGIN
  TRUNCATE bunn.notification_outbox, bunn.support_tickets, bunn.booking_changes, bunn.bookings, bunn.booking_proposals,
           bunn.training_meetings, bunn.training_slots, bunn.training_offerings,
           bunn.order_items, bunn.orders, bunn.order_drafts, bunn.inbound_updates, bunn.conversations,
           bunn.customer_identities, bunn.customers, bunn.inventory, bunn.products, bunn.branches RESTART IDENTITY CASCADE;
  PERFORM setval('bunn.order_ref_seq', 1, false);   PERFORM setval('bunn.draft_ref_seq', 1, false);
  PERFORM setval('bunn.booking_ref_seq', 1, false); PERFORM setval('bunn.proposal_ref_seq', 1, false);
  PERFORM setval('bunn.ticket_ref_seq', 1, false);  PERFORM setval('bunn.change_ref_seq', 1, false);
  -- n8n creates the memory table unqualified; with user "bunn" it lands in schema bunn (search_path "$user", public)
  IF to_regclass('bunn.bunn_chat_histories') IS NOT NULL THEN EXECUTE 'TRUNCATE bunn.bunn_chat_histories'; END IF;
  IF to_regclass('public.bunn_chat_histories') IS NOT NULL THEN EXECUTE 'TRUNCATE public.bunn_chat_histories'; END IF;
  UPDATE bunn.settings SET value = 'false' WHERE key IN ('simulate_email_failure','simulate_email_ambiguous');

  INSERT INTO bunn.branches VALUES
   ('BR-ZAM','Bunn Zamalek','14 Brazil Street, Zamalek, Cairo','Daily 08:00–23:00','+20 2 0000 0001'),
   ('BR-HEL','Bunn Heliopolis','7 Baghdad Street, Korba, Heliopolis, Cairo','Daily 08:00–23:00','+20 2 0000 0002');

  INSERT INTO bunn.products(sku,name,category,coffee_type,origin,roast,process,tasting_notes,added_flavoring,spices,brew_methods,description,sort_order) VALUES
   ('BUNN-HB','House Blend','coffee','blend','Brazil & Colombia','medium','natural / washed',
      ARRAY['cocoa','caramel','hazelnut'],NULL,NULL,ARRAY['moka_pot','espresso','drip_machine','french_press'],
      'Our everyday blend: round, sweet and forgiving. Natural cocoa and caramel notes, no added flavouring.',10),
   ('BUNN-COL-HUI','Colombia Huila','coffee','single_origin','Colombia (Huila)','medium','washed',
      ARRAY['milk chocolate','red apple','panela'],NULL,NULL,ARRAY['v60_pour_over','moka_pot','espresso','drip_machine'],
      'Balanced and juicy single origin with natural milk-chocolate sweetness and a bright red-apple finish.',20),
   ('BUNN-BRA-CER','Brazil Cerrado','coffee','single_origin','Brazil (Cerrado Mineiro)','medium-dark','natural',
      ARRAY['dark chocolate','roasted nuts','brown sugar'],NULL,NULL,ARRAY['moka_pot','espresso','turkish','french_press'],
      'Heavy body and low acidity with natural dark-chocolate and roasted-nut notes. Great with milk.',30),
   ('BUNN-ETH-YRG','Ethiopia Yirgacheffe','coffee','single_origin','Ethiopia (Yirgacheffe)','light','washed',
      ARRAY['jasmine','lemon','bergamot'],NULL,NULL,ARRAY['v60_pour_over','drip_machine'],
      'Floral and tea-like light roast. Best as pour-over.',40),
   ('BUNN-GUA-HUE','Guatemala Huehuetenango','coffee','single_origin','Guatemala (Huehuetenango)','medium','washed',
      ARRAY['chocolate','toffee','orange'],NULL,NULL,ARRAY['v60_pour_over','moka_pot','espresso'],
      'Seasonal lot with natural chocolate and toffee notes and an orange-like acidity. Currently sold out.',50),
   ('BUNN-SPC-CARD','Cardamom Spiced Blend','coffee','spiced_blend','Brazil','dark','natural',
      ARRAY['dark cocoa','spice'],NULL,'green cardamom (blended in)',ARRAY['turkish','moka_pot'],
      'Egyptian-style dark roast ground-blended with green cardamom. Traditionally brewed Turkish style.',60),
   ('BUNN-FLV-HZCH','Hazelnut Chocolate Flavoured Coffee','coffee','flavored','Brazil','medium','natural',
      ARRAY['nutty','sweet'],'hazelnut and chocolate flavouring (added after roasting)',NULL,ARRAY['drip_machine','moka_pot','french_press'],
      'Medium roast with ADDED hazelnut and chocolate flavouring. The chocolate taste comes from flavouring, not from the bean.',70),
   ('BUNN-EQ-MOKA3','Moka Pot 3-Cup (aluminium)','equipment',NULL,NULL,NULL,NULL,'{}',NULL,NULL,ARRAY['moka_pot'],
      'Classic stovetop moka pot, 3 cups (about 150 ml). Gas and electric hobs.',100),
   ('BUNN-EQ-MOKA6','Moka Pot 6-Cup (stainless steel)','equipment',NULL,NULL,NULL,NULL,'{}',NULL,NULL,ARRAY['moka_pot'],
      'Stainless-steel moka pot, 6 cups (about 300 ml). Works on induction.',110),
   ('BUNN-EQ-GRIND-HAND','Hand Grinder (conical burr)','equipment',NULL,NULL,NULL,NULL,'{}',NULL,NULL,ARRAY['moka_pot','v60_pour_over','french_press','turkish'],
      'Steel conical-burr hand grinder with stepped settings from Turkish-fine to French-press-coarse.',120),
   ('BUNN-EQ-FILTER-V60-100','V60 Paper Filters size 02 (100 pcs)','equipment',NULL,NULL,NULL,NULL,'{}',NULL,NULL,ARRAY['v60_pour_over'],
      'White paper filters for V60 size 02 drippers, pack of 100.',130);

  INSERT INTO bunn.inventory(branch_code, sku, unit, on_hand) VALUES
   ('BR-ZAM','BUNN-HB','g',8000), ('BR-ZAM','BUNN-COL-HUI','g',3000), ('BR-ZAM','BUNN-BRA-CER','g',3000),
   ('BR-ZAM','BUNN-ETH-YRG','g',150), ('BR-ZAM','BUNN-GUA-HUE','g',0), ('BR-ZAM','BUNN-SPC-CARD','g',4000),
   ('BR-ZAM','BUNN-FLV-HZCH','g',2000), ('BR-ZAM','BUNN-EQ-MOKA3','unit',6), ('BR-ZAM','BUNN-EQ-MOKA6','unit',3),
   ('BR-ZAM','BUNN-EQ-GRIND-HAND','unit',4), ('BR-ZAM','BUNN-EQ-FILTER-V60-100','unit',20),
   ('BR-HEL','BUNN-HB','g',6000), ('BR-HEL','BUNN-COL-HUI','g',2500), ('BR-HEL','BUNN-BRA-CER','g',2000),
   ('BR-HEL','BUNN-ETH-YRG','g',0), ('BR-HEL','BUNN-GUA-HUE','g',0), ('BR-HEL','BUNN-SPC-CARD','g',2000),
   ('BR-HEL','BUNN-FLV-HZCH','g',1500), ('BR-HEL','BUNN-EQ-MOKA3','unit',4), ('BR-HEL','BUNN-EQ-MOKA6','unit',0),
   ('BR-HEL','BUNN-EQ-GRIND-HAND','unit',2), ('BR-HEL','BUNN-EQ-FILTER-V60-100','unit',15);

  INSERT INTO bunn.training_offerings VALUES
   ('TR-HOME-BREW','session','home','Home Brewing Essentials',
    'A 2.5-hour hands-on session for home brewers: moka pot, V60 and French press, grind size and ratios. Small group, max 6.',
    650, 1, 150),
   ('TR-BARISTA-101','course','barista','Barista Foundations (4 meetings)',
    'Beginner barista course in four 3-hour meetings: espresso basics, milk texturing, latte art basics and bar workflow. A booking reserves a place for the whole cohort.',
    4800, 4, 180);

  INSERT INTO bunn.training_slots(id, offering_id, branch_code, capacity, seats_taken) VALUES
   ('SES-HB-ZAM-A','TR-HOME-BREW','BR-ZAM',6,0),   -- next Friday 18:00, 1 seat left after seeding (last-seat test)
   ('SES-HB-HEL-B','TR-HOME-BREW','BR-HEL',6,0),   -- same Friday 11:00 (nearest alternative)
   ('SES-HB-ZAM-D','TR-HOME-BREW','BR-ZAM',6,0),   -- +6 days (tester's own booking)
   ('SES-HB-ZAM-C','TR-HOME-BREW','BR-ZAM',6,0),   -- +9 days (reschedule target that can be filled)
   ('SES-HB-HEL-E','TR-HOME-BREW','BR-HEL',6,0),   -- +13 days (next alternative)
   ('COH-BAR-ZAM-1','TR-BARISTA-101','BR-ZAM',8,0),
   ('COH-BAR-HEL-2','TR-BARISTA-101','BR-HEL',8,0);

  INSERT INTO bunn.training_meetings VALUES
   ('SES-HB-ZAM-A',1,bunn.demo_at(v_fri,'18:00'),bunn.demo_at(v_fri,'20:30'),'Home brewing workshop'),
   ('SES-HB-HEL-B',1,bunn.demo_at(v_fri,'11:00'),bunn.demo_at(v_fri,'13:30'),'Home brewing workshop'),
   ('SES-HB-ZAM-D',1,bunn.demo_at(6,'18:00'),bunn.demo_at(6,'20:30'),'Home brewing workshop'),
   ('SES-HB-ZAM-C',1,bunn.demo_at(9,'18:00'),bunn.demo_at(9,'20:30'),'Home brewing workshop'),
   ('SES-HB-HEL-E',1,bunn.demo_at(13,'11:00'),bunn.demo_at(13,'13:30'),'Home brewing workshop');
  FOR i IN 1..4 LOOP
    INSERT INTO bunn.training_meetings VALUES
     ('COH-BAR-ZAM-1', i, bunn.demo_at(5 + (i-1)*7,'17:00'), bunn.demo_at(5 + (i-1)*7,'20:00'),
       (ARRAY['Espresso fundamentals','Milk texturing','Latte art basics','Bar workflow & assessment'])[i]),
     ('COH-BAR-HEL-2', i, bunn.demo_at(19 + (i-1)*7,'17:00'), bunn.demo_at(19 + (i-1)*7,'20:00'),
       (ARRAY['Espresso fundamentals','Milk texturing','Latte art basics','Bar workflow & assessment'])[i]);
  END LOOP;

  -- Demo customers
  INSERT INTO bunn.customers(display_name, email) VALUES ('Seed group bookings', NULL) RETURNING id INTO v_group;
  INSERT INTO bunn.customers(display_name, email) VALUES ('Laila (demo customer B)', 'laila.demo@example.com') RETURNING id INTO v_laila;
  INSERT INTO bunn.customers(display_name, email) VALUES ('Omar (demo other customer)', 'omar.demo@example.com') RETURNING id INTO v_omar;
  INSERT INTO bunn.customer_identities VALUES
   ('telegram','900000001',v_group, now()), ('telegram','900000002',v_laila, now()), ('telegram','900000003',v_omar, now());

  -- Seat-occupying bookings (seats_taken is always the sum of confirmed seats)
  INSERT INTO bunn.bookings(ref, customer_id, slot_id, seats, fee_egp_snapshot, idempotency_key) VALUES
   ('BN-BKG-900001', v_group, 'SES-HB-ZAM-A', 5, 3250, 'seed:1'),
   ('BN-BKG-900003', v_group, 'SES-HB-HEL-B', 2, 1300, 'seed:3'),
   ('BN-BKG-900004', v_group, 'COH-BAR-ZAM-1', 3, 14400, 'seed:4'),
   ('BN-BKG-900002', v_omar,  'SES-HB-ZAM-D', 1, 650, 'seed:2');   -- belongs to Omar: used in the ownership test
  UPDATE bunn.training_slots s SET seats_taken = coalesce((SELECT sum(seats) FROM bunn.bookings b WHERE b.slot_id = s.id AND b.status = 'confirmed'),0);

  RETURN jsonb_build_object('reset', true, 'friday_workshop', bunn.cairo_fmt(bunn.demo_at(v_fri,'18:00')),
                            'note', 'Now run bunn.demo_link_tester(...) with your Telegram user ID.');
END $$;

-- Links YOUR Telegram account to demo data: one own booking (+6 days) and one historical order at the V1 price.
CREATE OR REPLACE FUNCTION bunn.demo_link_tester(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v_c uuid; v_o uuid;
BEGIN
  IF coalesce(p->>'telegram_user_id','') !~ '^[0-9]+$' THEN RAISE EXCEPTION 'telegram_user_id must be your numeric Telegram user ID'; END IF;
  SELECT customer_id INTO v_c FROM bunn.customer_identities WHERE channel = 'telegram' AND external_user_id = p->>'telegram_user_id';
  IF v_c IS NULL THEN
    INSERT INTO bunn.customers(display_name, email) VALUES (coalesce(p->>'name','Tester'), p->>'email') RETURNING id INTO v_c;
    INSERT INTO bunn.customer_identities VALUES ('telegram', p->>'telegram_user_id', v_c, now());
  ELSE
    UPDATE bunn.customers SET email = coalesce(p->>'email', email), display_name = coalesce(p->>'name', display_name) WHERE id = v_c;
  END IF;

  DELETE FROM bunn.order_items WHERE order_id IN (SELECT id FROM bunn.orders WHERE ref = 'BN-ORD-900001');
  DELETE FROM bunn.orders WHERE ref = 'BN-ORD-900001';
  DELETE FROM bunn.bookings WHERE ref = 'BN-BKG-900010';

  INSERT INTO bunn.bookings(ref, customer_id, slot_id, seats, fee_egp_snapshot, idempotency_key, notify_email)
  VALUES ('BN-BKG-900010', v_c, 'SES-HB-ZAM-D', 1, 650, 'seed:10', p->>'email');

  INSERT INTO bunn.orders(ref, customer_id, idempotency_key, status, fulfillment_method, branch_code, payment_method,
                          subtotal_egp, delivery_fee_egp, total_egp, notify_email, quote_snapshot, created_at)
  VALUES ('BN-ORD-900001', v_c, 'seed:order:1', 'completed', 'pickup', 'BR-ZAM', 'pay_on_pickup', 280, 0, 280, p->>'email',
          '{"note":"historical demo order at the V1 price","lines":[{"sku":"BUNN-HB","size_label":"250 g","unit_price_egp":280}]}',
          now() - interval '10 days')
  RETURNING id INTO v_o;
  INSERT INTO bunn.order_items VALUES (v_o, 1, 'BUNN-HB', 'House Blend', '250 g', 250, 1, 'whole_bean', 280, 280, 'BUNN-HB-250');

  UPDATE bunn.training_slots s SET seats_taken = coalesce((SELECT sum(seats) FROM bunn.bookings b WHERE b.slot_id = s.id AND b.status = 'confirmed'),0);
  RETURN jsonb_build_object('linked', true, 'customer_id', v_c, 'own_booking', 'BN-BKG-900010', 'historical_order', 'BN-ORD-900001',
                            'other_customers_booking_for_ownership_test', 'BN-BKG-900002');
END $$;

-- Test helper: fills the remaining seats of a slot with seed bookings (scenario 5)
CREATE OR REPLACE FUNCTION bunn.demo_fill_slot(p_slot text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v_left int; v_group uuid;
BEGIN
  SELECT customer_id INTO v_group FROM bunn.customer_identities WHERE channel = 'telegram' AND external_user_id = '900000001';
  SELECT capacity - seats_taken INTO v_left FROM bunn.training_slots WHERE id = p_slot FOR UPDATE;
  IF v_left > 0 THEN
    INSERT INTO bunn.bookings(ref, customer_id, slot_id, seats, fee_egp_snapshot, idempotency_key)
    VALUES ('BN-BKG-FILL-' || p_slot, v_group, p_slot, v_left, 0, 'seed:fill:' || p_slot)
    ON CONFLICT (customer_id, slot_id) WHERE status = 'confirmed' DO UPDATE SET seats = bunn.bookings.seats + EXCLUDED.seats;
    UPDATE bunn.training_slots SET seats_taken = capacity WHERE id = p_slot;
  END IF;
  RETURN bunn.slot_json(p_slot);
END $$;

-- Consistency check used by TESTS.md
CREATE OR REPLACE VIEW bunn.v_seat_audit AS
SELECT s.id, s.capacity, s.seats_taken,
       coalesce((SELECT sum(seats) FROM bunn.bookings b WHERE b.slot_id = s.id AND b.status = 'confirmed'),0) AS booked_seats,
       s.seats_taken = coalesce((SELECT sum(seats) FROM bunn.bookings b WHERE b.slot_id = s.id AND b.status = 'confirmed'),0) AS consistent
  FROM bunn.training_slots s;

SELECT bunn.demo_reset();
