-- =====================================================================
-- Bunn — PostgreSQL + pgvector schema (n8n 2.44.6 project)
-- Target: PostgreSQL 15+ with the pgvector extension (tested on pgvector/pgvector:pg16)
--
-- Design rules
--  * Every transactional operation is ONE function call = ONE transaction.
--    n8n calls them as:  SELECT bunn.<fn>($1::jsonb) AS r
--    and passes a single JSON parameter, so commas in customer text never split parameters.
--  * Identity (customer_id), conversation_id and turn_id are always supplied by the
--    workflow, never by the language model.
--  * Retrieval only sees ACTIVE knowledge versions (see bunn.kb_search).
-- =====================================================================

CREATE EXTENSION IF NOT EXISTS vector;
CREATE SCHEMA IF NOT EXISTS bunn;

-- ---------------------------------------------------------------------
-- Settings
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS bunn.settings (
  key   text PRIMARY KEY,
  value text NOT NULL,
  note  text
);
INSERT INTO bunn.settings(key, value, note) VALUES
  ('store_name', 'Bunn Specialty Coffee', 'Used in emails'),
  ('staff_email', 'staff@example.com', 'Worker mailbox: every confirmed order/booking/reschedule and handoff is emailed here. CHANGE THIS.'),
  ('simulate_email_failure', 'false', 'Demo switch: true = dispatcher records a Gmail failure instead of sending'),
  ('simulate_email_ambiguous', 'false', 'Demo switch: true = dispatcher sends but does not record the outcome (crash simulation)'),
  ('embedding_model', 'text-embedding-3-small', 'Must match the model used by both n8n embedding calls'),
  ('embedding_dimensions', '1536', 'Must match vector(1536) below'),
  ('conversation_idle_hours', '24', 'A new conversation ID is generated after this idle time'),
  ('notification_stale_seconds', '300', 'A notification stuck in "sending" longer than this is treated as ambiguous')
ON CONFLICT (key) DO NOTHING;

CREATE OR REPLACE FUNCTION bunn.setting(p_key text) RETURNS text
LANGUAGE sql STABLE AS $$ SELECT value FROM bunn.settings WHERE key = p_key $$;

CREATE OR REPLACE FUNCTION bunn.cairo_fmt(ts timestamptz) RETURNS text
LANGUAGE sql STABLE AS $$
  SELECT to_char(ts AT TIME ZONE 'Africa/Cairo', 'Dy DD Mon YYYY, HH24:MI')
$$;

-- ---------------------------------------------------------------------
-- Catalog, branches, inventory (prices live in Airtable, not here)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS bunn.branches (
  code     text PRIMARY KEY,               -- BR-ZAM, BR-HEL
  name     text NOT NULL,
  address  text NOT NULL,
  hours    text NOT NULL,
  phone    text
);

CREATE TABLE IF NOT EXISTS bunn.products (
  sku            text PRIMARY KEY,         -- BUNN-HB, BUNN-EQ-MOKA3 ...
  name           text NOT NULL,
  category       text NOT NULL CHECK (category IN ('coffee','equipment')),
  coffee_type    text CHECK (coffee_type IN ('single_origin','blend','spiced_blend','flavored')),
  origin         text,
  roast          text CHECK (roast IN ('light','medium-light','medium','medium-dark','dark')),
  process        text,
  tasting_notes  text[] NOT NULL DEFAULT '{}',   -- natural tasting notes
  added_flavoring text,                          -- NULL = no added flavoring
  spices         text,                           -- NULL = no spices
  brew_methods   text[] NOT NULL DEFAULT '{}',
  description    text NOT NULL,
  active         boolean NOT NULL DEFAULT true,
  sort_order     int NOT NULL DEFAULT 100
);

CREATE TABLE IF NOT EXISTS bunn.inventory (
  branch_code text NOT NULL REFERENCES bunn.branches(code),
  sku         text NOT NULL REFERENCES bunn.products(sku),
  unit        text NOT NULL CHECK (unit IN ('g','unit')),   -- coffee in grams, equipment in units
  on_hand     numeric(12,0) NOT NULL CHECK (on_hand >= 0),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (branch_code, sku)
);

CREATE TABLE IF NOT EXISTS bunn.grind_options (
  code  text PRIMARY KEY,                  -- whole_bean, moka_pot ...
  label text NOT NULL
);
INSERT INTO bunn.grind_options VALUES
  ('whole_bean','Whole bean'), ('espresso','Espresso (fine)'), ('moka_pot','Moka pot (fine-medium)'),
  ('turkish','Turkish / Egyptian (extra fine)'), ('v60_pour_over','V60 / pour-over (medium-fine)'),
  ('french_press','French press (coarse)'), ('drip_machine','Drip machine (medium)')
ON CONFLICT (code) DO NOTHING;

-- ---------------------------------------------------------------------
-- Customers, identities, conversations, inbound updates
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS bunn.customers (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  display_name text,
  email        text,
  created_at   timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS bunn.customer_identities (
  channel          text NOT NULL,          -- telegram (V1); whatsapp, messenger, instagram later
  external_user_id text NOT NULL,          -- Telegram from.id
  customer_id      uuid NOT NULL REFERENCES bunn.customers(id),
  created_at       timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (channel, external_user_id)
);

CREATE TABLE IF NOT EXISTS bunn.conversations (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),   -- server-generated conversation ID (= chat memory session key)
  customer_id      uuid NOT NULL REFERENCES bunn.customers(id),
  channel          text NOT NULL,
  chat_id          text NOT NULL,
  started_at       timestamptz NOT NULL DEFAULT now(),
  last_activity_at timestamptz NOT NULL DEFAULT now(),
  lease_turn_id    bigint,                 -- turn currently being processed (ordering lease)
  lease_until      timestamptz
);
CREATE INDEX IF NOT EXISTS conversations_customer_idx ON bunn.conversations(customer_id, channel, chat_id, last_activity_at DESC);

CREATE TABLE IF NOT EXISTS bunn.inbound_updates (
  id               bigserial PRIMARY KEY,  -- = turn_id
  channel          text NOT NULL,
  update_id        bigint NOT NULL,
  chat_id          text,
  message_id       text,
  external_user_id text NOT NULL,
  customer_id      uuid REFERENCES bunn.customers(id),
  conversation_id  uuid REFERENCES bunn.conversations(id),
  input_type       text,
  raw_text         text,
  normalized_text  text,
  reply_text       text,
  status           text NOT NULL DEFAULT 'received' CHECK (status IN ('received','processing','done','failed','ignored')),
  lease_forced     boolean NOT NULL DEFAULT false,
  raw_payload      jsonb,
  received_at      timestamptz NOT NULL DEFAULT now(),
  processed_at     timestamptz,
  UNIQUE (channel, update_id)              -- duplicate Telegram updates are rejected here
);
CREATE UNIQUE INDEX IF NOT EXISTS inbound_updates_msg_uq ON bunn.inbound_updates(channel, chat_id, message_id) WHERE message_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS inbound_updates_conv_idx ON bunn.inbound_updates(conversation_id, id);

-- ---------------------------------------------------------------------
-- Orders
-- ---------------------------------------------------------------------
CREATE SEQUENCE IF NOT EXISTS bunn.order_ref_seq;
CREATE SEQUENCE IF NOT EXISTS bunn.draft_ref_seq;
CREATE SEQUENCE IF NOT EXISTS bunn.booking_ref_seq;
CREATE SEQUENCE IF NOT EXISTS bunn.proposal_ref_seq;
CREATE SEQUENCE IF NOT EXISTS bunn.ticket_ref_seq;
CREATE SEQUENCE IF NOT EXISTS bunn.change_ref_seq;

CREATE TABLE IF NOT EXISTS bunn.order_drafts (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ref                text NOT NULL UNIQUE,            -- DR-000001
  customer_id        uuid NOT NULL REFERENCES bunn.customers(id),
  conversation_id    uuid REFERENCES bunn.conversations(id),
  status             text NOT NULL DEFAULT 'open' CHECK (status IN ('open','confirmed','cancelled')),
  revision           int NOT NULL DEFAULT 1,
  quote              jsonb NOT NULL,                  -- lines, fulfillment, fees, totals (computed from Airtable)
  notify_email       text,
  quoted_turn_id     bigint NOT NULL,                 -- turn in which this revision was shown to the customer
  confirmed_revision int,
  order_id           uuid,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS order_drafts_one_open ON bunn.order_drafts(customer_id) WHERE status = 'open';

CREATE TABLE IF NOT EXISTS bunn.orders (
  id                    uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ref                   text NOT NULL UNIQUE,         -- BN-ORD-000001
  customer_id           uuid NOT NULL REFERENCES bunn.customers(id),
  draft_id              uuid REFERENCES bunn.order_drafts(id),
  draft_revision        int,
  idempotency_key       text NOT NULL UNIQUE,         -- order:<draft id>:<revision>
  status                text NOT NULL DEFAULT 'confirmed' CHECK (status IN ('confirmed','ready','out_for_delivery','completed','cancelled')),
  fulfillment_method    text NOT NULL CHECK (fulfillment_method IN ('pickup','delivery')),
  branch_code           text NOT NULL REFERENCES bunn.branches(code),
  delivery_neighborhood text,
  delivery_address      text,
  payment_method        text NOT NULL CHECK (payment_method IN ('pay_on_pickup','pay_on_delivery')),
  subtotal_egp          numeric(12,2) NOT NULL,       -- snapshot of agreed prices
  delivery_fee_egp      numeric(12,2) NOT NULL,       -- snapshot of agreed delivery fee
  total_egp             numeric(12,2) NOT NULL,
  notify_email          text,
  quote_snapshot        jsonb NOT NULL,
  review_ticket_id      uuid,
  created_at            timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS bunn.order_items (
  order_id        uuid NOT NULL REFERENCES bunn.orders(id),
  line_no         int NOT NULL,
  sku             text NOT NULL REFERENCES bunn.products(sku),
  product_name    text NOT NULL,
  size_label      text NOT NULL,           -- 250 g / 500 g / 1 kg / 100 g (custom) / unit
  grams           int,                     -- per unit, coffee only
  quantity        int NOT NULL CHECK (quantity > 0),
  grind           text,
  unit_price_egp  numeric(12,2) NOT NULL,  -- snapshot
  line_total_egp  numeric(12,2) NOT NULL,  -- snapshot
  price_key       text,                    -- Airtable PriceKey used
  PRIMARY KEY (order_id, line_no)
);

-- ---------------------------------------------------------------------
-- Training: offerings, slots (session = 1 meeting, cohort = 4 meetings), bookings
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS bunn.training_offerings (
  id               text PRIMARY KEY,       -- TR-HOME-BREW, TR-BARISTA-101
  kind             text NOT NULL CHECK (kind IN ('session','course')),
  audience         text NOT NULL CHECK (audience IN ('home','barista')),
  title            text NOT NULL,
  description      text NOT NULL,
  fee_egp          numeric(12,2) NOT NULL,
  meetings         int NOT NULL,
  duration_minutes int NOT NULL
);

CREATE TABLE IF NOT EXISTS bunn.training_slots (
  id           text PRIMARY KEY,           -- SES-HB-ZAM-A, COH-BAR-ZAM-1
  offering_id  text NOT NULL REFERENCES bunn.training_offerings(id),
  branch_code  text NOT NULL REFERENCES bunn.branches(code),
  capacity     int NOT NULL CHECK (capacity > 0),
  seats_taken  int NOT NULL DEFAULT 0,
  status       text NOT NULL DEFAULT 'open' CHECK (status IN ('open','closed','cancelled')),
  CHECK (seats_taken >= 0 AND seats_taken <= capacity)   -- last line of defence against overbooking
);

CREATE TABLE IF NOT EXISTS bunn.training_meetings (
  slot_id    text NOT NULL REFERENCES bunn.training_slots(id),
  meeting_no int NOT NULL,
  starts_at  timestamptz NOT NULL,
  ends_at    timestamptz NOT NULL,
  topic      text,
  PRIMARY KEY (slot_id, meeting_no)
);

CREATE OR REPLACE VIEW bunn.v_slots AS
SELECT s.id AS slot_id, s.offering_id, o.title, o.kind, o.audience, o.fee_egp, s.branch_code, b.name AS branch_name,
       s.capacity, s.seats_taken, s.capacity - s.seats_taken AS seats_left, s.status,
       (SELECT min(m.starts_at) FROM bunn.training_meetings m WHERE m.slot_id = s.id) AS first_starts_at,
       (SELECT jsonb_agg(jsonb_build_object('meeting', m.meeting_no, 'starts', bunn.cairo_fmt(m.starts_at),
                         'ends', to_char(m.ends_at AT TIME ZONE 'Africa/Cairo','HH24:MI'), 'topic', m.topic) ORDER BY m.meeting_no)
          FROM bunn.training_meetings m WHERE m.slot_id = s.id) AS meetings
FROM bunn.training_slots s
JOIN bunn.training_offerings o ON o.id = s.offering_id
JOIN bunn.branches b ON b.code = s.branch_code;

CREATE TABLE IF NOT EXISTS bunn.booking_proposals (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ref             text NOT NULL UNIQUE,    -- BP-000001
  customer_id     uuid NOT NULL REFERENCES bunn.customers(id),
  conversation_id uuid REFERENCES bunn.conversations(id),
  kind            text NOT NULL CHECK (kind IN ('new','reschedule')),
  status          text NOT NULL DEFAULT 'open' CHECK (status IN ('open','confirmed','failed_full','cancelled')),
  revision        int NOT NULL DEFAULT 1,
  slot_id         text NOT NULL REFERENCES bunn.training_slots(id),   -- new slot (or target slot)
  seats           int NOT NULL DEFAULT 1 CHECK (seats BETWEEN 1 AND 2),
  booking_id      uuid,                    -- reschedule only: booking being moved
  notify_email    text,
  policy_snapshot jsonb,                   -- reschedule only: policy version applied
  quoted_turn_id  bigint NOT NULL,
  result_ref      text,                    -- booking ref or change ref once confirmed
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS booking_proposals_one_open ON bunn.booking_proposals(customer_id, kind) WHERE status = 'open';

CREATE TABLE IF NOT EXISTS bunn.bookings (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ref              text NOT NULL UNIQUE,   -- BN-BKG-000001
  customer_id      uuid NOT NULL REFERENCES bunn.customers(id),
  slot_id          text NOT NULL REFERENCES bunn.training_slots(id),
  seats            int NOT NULL CHECK (seats BETWEEN 1 AND 6),
  status           text NOT NULL DEFAULT 'confirmed' CHECK (status IN ('confirmed','cancelled')),
  fee_egp_snapshot numeric(12,2) NOT NULL,
  idempotency_key  text NOT NULL UNIQUE,   -- booking:<proposal id>:<revision>
  notify_email     text,
  review_ticket_id uuid,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS bookings_one_per_slot ON bunn.bookings(customer_id, slot_id) WHERE status = 'confirmed';

CREATE TABLE IF NOT EXISTS bunn.booking_changes (
  id                bigserial PRIMARY KEY,
  ref               text NOT NULL UNIQUE,  -- CHG-000001
  booking_id        uuid NOT NULL REFERENCES bunn.bookings(id),
  from_slot_id      text NOT NULL,
  to_slot_id        text NOT NULL,
  idempotency_key   text NOT NULL UNIQUE,  -- reschedule:<proposal id>:<revision>
  policy_snapshot   jsonb NOT NULL,
  created_at        timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- Support tickets (human handoff)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS bunn.support_tickets (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ref             text NOT NULL UNIQUE,    -- BN-TCK-000001
  customer_id     uuid NOT NULL REFERENCES bunn.customers(id),
  conversation_id uuid REFERENCES bunn.conversations(id),
  order_id        uuid REFERENCES bunn.orders(id),
  booking_id      uuid REFERENCES bunn.bookings(id),
  reason          text NOT NULL,
  summary         text NOT NULL,
  status          text NOT NULL DEFAULT 'human_review' CHECK (status IN ('human_review','resolved')),
  staff_note      text,
  created_at      timestamptz NOT NULL DEFAULT now(),
  resolved_at     timestamptz
);

-- ---------------------------------------------------------------------
-- Notification outbox (Gmail)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS bunn.notification_outbox (
  id                  bigserial PRIMARY KEY,
  event_key           text NOT NULL UNIQUE,  -- order_confirmed:BN-ORD-000001 ...
  kind                text NOT NULL,
  recipient           text NOT NULL,
  subject             text NOT NULL,
  body                text NOT NULL,
  search_token        text NOT NULL,          -- printed in the email; used to detect an ambiguous send in Gmail "Sent"
  status              text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','sending','sent','failed','dead')),
  attempts            int NOT NULL DEFAULT 0,
  claim_token         uuid,
  claimed_at          timestamptz,
  next_attempt_at     timestamptz NOT NULL DEFAULT now(),
  last_error          text,
  provider_message_id text,
  sent_at             timestamptz,
  created_at          timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS outbox_due_idx ON bunn.notification_outbox(status, next_attempt_at);
-- group_key ties the staff email and the (optional) customer email of one transaction together (= order/booking/ticket ref)
ALTER TABLE bunn.notification_outbox ADD COLUMN IF NOT EXISTS group_key text;
ALTER TABLE bunn.notification_outbox ADD COLUMN IF NOT EXISTS audience text NOT NULL DEFAULT 'customer';
CREATE INDEX IF NOT EXISTS outbox_group_idx ON bunn.notification_outbox(group_key);

DROP FUNCTION IF EXISTS bunn.enqueue_email(text, text, text, text, text);
CREATE OR REPLACE FUNCTION bunn.enqueue_email(p_event_key text, p_kind text, p_recipient text, p_subject text, p_body text,
                                              p_group text DEFAULT NULL, p_audience text DEFAULT 'customer')
RETURNS text LANGUAGE plpgsql AS $$
DECLARE v_token text := 'BUNNEVT' || upper(substr(md5(p_event_key), 1, 12));
BEGIN
  IF p_recipient IS NULL OR p_recipient = '' THEN RETURN NULL; END IF;
  INSERT INTO bunn.notification_outbox(event_key, kind, recipient, subject, body, search_token, group_key, audience)
  VALUES (p_event_key, p_kind, p_recipient, p_subject,
          p_body || E'\n\n— ' || bunn.setting('store_name') || E'\nMessage reference: ' || v_token, v_token, p_group, p_audience)
  ON CONFLICT (event_key) DO NOTHING;
  RETURN p_event_key;
END $$;

-- Staff mailbox (bunn.settings.staff_email); returns NULL when not configured
CREATE OR REPLACE FUNCTION bunn.staff_email() RETURNS text LANGUAGE sql STABLE AS $$
  SELECT nullif(trim(value), '') FROM bunn.settings WHERE key = 'staff_email' AND value NOT ILIKE '%@example.com'
$$;

-- ---------------------------------------------------------------------
-- Knowledge base (Notion -> pgvector)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS bunn.kb_documents (
  page_id                 text PRIMARY KEY,   -- Notion page ID
  title                   text NOT NULL,
  source_url              text,
  status                  text NOT NULL DEFAULT 'active' CHECK (status IN ('active','removed')),
  active_version_id       bigint,             -- the ONLY version retrieval may read
  active_source_edited_at timestamptz,
  last_seen_at            timestamptz NOT NULL DEFAULT now(),
  removed_at              timestamptz
);

CREATE TABLE IF NOT EXISTS bunn.kb_versions (
  id               bigserial PRIMARY KEY,
  page_id          text NOT NULL REFERENCES bunn.kb_documents(page_id),
  version_no       int NOT NULL,
  fingerprint      text NOT NULL,             -- sha256 of normalized page content
  source_edited_at timestamptz NOT NULL,      -- Notion last_edited_time
  status           text NOT NULL DEFAULT 'staging' CHECK (status IN ('staging','active','superseded','failed')),
  embedding_model  text NOT NULL,
  chunk_count      int NOT NULL DEFAULT 0,
  error            text,
  created_at       timestamptz NOT NULL DEFAULT now(),
  activated_at     timestamptz,
  UNIQUE (page_id, version_no)
);

CREATE TABLE IF NOT EXISTS bunn.kb_chunks (
  id          bigserial PRIMARY KEY,
  version_id  bigint NOT NULL REFERENCES bunn.kb_versions(id),
  page_id     text NOT NULL,
  page_title  text NOT NULL,
  source_url  text,
  chunk_no    int NOT NULL,
  section     text NOT NULL,                  -- heading path, e.g. "4. Training bookings > 4.2 Rescheduling"
  clause_id   text,                           -- e.g. SP-4.2
  content     text NOT NULL,
  embedding   vector(1536) NOT NULL,
  UNIQUE (version_id, chunk_no)
);
CREATE INDEX IF NOT EXISTS kb_chunks_embedding_idx ON bunn.kb_chunks USING hnsw (embedding vector_cosine_ops);
CREATE INDEX IF NOT EXISTS kb_chunks_version_idx ON bunn.kb_chunks(version_id);

-- Machine-readable policy values published by the SAME approved page version as the text
CREATE TABLE IF NOT EXISTS bunn.kb_policy_values (
  version_id bigint NOT NULL REFERENCES bunn.kb_versions(id),
  key        text NOT NULL,                   -- reschedule_deadline_hours
  value      text NOT NULL,                   -- 24 / 48
  clause_id  text,
  section    text,
  PRIMARY KEY (version_id, key)
);

-- =====================================================================
-- FUNCTIONS — channel gateway
-- =====================================================================

-- Dedupe + identity + server-generated conversation ID. One transaction.
CREATE OR REPLACE FUNCTION bunn.register_inbound(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_channel  text   := coalesce(nullif(p->>'channel',''), 'telegram');
  v_ext      text   := nullif(p->>'external_user_id','');
  v_update   bigint := (p->>'update_id')::bigint;
  v_chat     text   := p->>'chat_id';
  v_turn     bigint;
  v_customer uuid;
  v_conv     uuid;
  v_new_conv boolean := false;
BEGIN
  IF v_ext IS NULL OR v_update IS NULL THEN
    RAISE EXCEPTION 'external_user_id and update_id are required';
  END IF;

  INSERT INTO bunn.inbound_updates(channel, update_id, chat_id, message_id, external_user_id, input_type, raw_text, raw_payload)
  VALUES (v_channel, v_update, v_chat, nullif(p->>'message_id',''), v_ext, p->>'input_type', p->>'raw_text', p->'raw_payload')
  ON CONFLICT DO NOTHING
  RETURNING id INTO v_turn;

  IF v_turn IS NULL THEN
    RETURN jsonb_build_object('duplicate', true, 'update_id', v_update);
  END IF;

  SELECT customer_id INTO v_customer FROM bunn.customer_identities
   WHERE channel = v_channel AND external_user_id = v_ext;
  IF v_customer IS NULL THEN
    INSERT INTO bunn.customers(display_name) VALUES (nullif(p->>'display_name','')) RETURNING id INTO v_customer;
    INSERT INTO bunn.customer_identities(channel, external_user_id, customer_id)
    VALUES (v_channel, v_ext, v_customer) ON CONFLICT (channel, external_user_id) DO NOTHING;
    SELECT customer_id INTO v_customer FROM bunn.customer_identities
     WHERE channel = v_channel AND external_user_id = v_ext;
  END IF;

  SELECT id INTO v_conv FROM bunn.conversations
   WHERE customer_id = v_customer AND channel = v_channel AND chat_id = v_chat
     AND last_activity_at > now() - make_interval(hours => coalesce(bunn.setting('conversation_idle_hours')::int, 24))
   ORDER BY last_activity_at DESC LIMIT 1
   FOR UPDATE;
  IF v_conv IS NULL THEN
    INSERT INTO bunn.conversations(customer_id, channel, chat_id) VALUES (v_customer, v_channel, v_chat) RETURNING id INTO v_conv;
    v_new_conv := true;
  ELSE
    UPDATE bunn.conversations SET last_activity_at = now() WHERE id = v_conv;
  END IF;

  UPDATE bunn.inbound_updates SET customer_id = v_customer, conversation_id = v_conv WHERE id = v_turn;

  RETURN jsonb_build_object('duplicate', false, 'turn_id', v_turn, 'customer_id', v_customer,
                            'conversation_id', v_conv, 'new_conversation', v_new_conv);
END $$;

-- Saves the normalized text, then waits for this conversation's ordering lease:
-- a turn may run only when no OLDER turn of the same conversation is still pending.
CREATE OR REPLACE FUNCTION bunn.begin_turn(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_turn     bigint := (p->>'turn_id')::bigint;
  v_conv     uuid   := nullif(p->>'conversation_id','')::uuid;
  v_wait     numeric := coalesce((p->>'max_wait_seconds')::numeric, 25);
  v_deadline timestamptz := clock_timestamp() + make_interval(secs => v_wait);
  v_ok       boolean;
  v_forced   boolean := false;
  v_started  timestamptz := clock_timestamp();
BEGIN
  UPDATE bunn.inbound_updates
     SET normalized_text = p->>'normalized_text',
         input_type = coalesce(nullif(p->>'input_type',''), input_type)
   WHERE id = v_turn AND conversation_id = v_conv;
  IF NOT FOUND THEN RAISE EXCEPTION 'turn % not found for conversation %', v_turn, v_conv; END IF;

  LOOP
    v_ok := NULL;
    UPDATE bunn.conversations c
       SET lease_turn_id = v_turn, lease_until = clock_timestamp() + interval '180 seconds'
     WHERE c.id = v_conv
       AND (c.lease_until IS NULL OR c.lease_until < clock_timestamp() OR c.lease_turn_id = v_turn)
       AND NOT EXISTS (
             SELECT 1 FROM bunn.inbound_updates u
              WHERE u.conversation_id = v_conv AND u.id < v_turn
                AND u.status IN ('received','processing')
                AND u.received_at > clock_timestamp() - interval '3 minutes')
    RETURNING true INTO v_ok;
    EXIT WHEN v_ok;
    IF clock_timestamp() > v_deadline THEN
      UPDATE bunn.conversations SET lease_turn_id = v_turn, lease_until = clock_timestamp() + interval '180 seconds' WHERE id = v_conv;
      v_forced := true;
      EXIT;
    END IF;
    PERFORM pg_sleep(0.5);
  END LOOP;

  UPDATE bunn.inbound_updates SET status = 'processing', lease_forced = v_forced WHERE id = v_turn;
  RETURN jsonb_build_object('acquired', true, 'forced', v_forced,
                            'waited_ms', round(extract(epoch FROM clock_timestamp() - v_started) * 1000));
END $$;

CREATE OR REPLACE FUNCTION bunn.release_turn(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v_turn bigint := (p->>'turn_id')::bigint;
BEGIN
  UPDATE bunn.inbound_updates
     SET status = CASE WHEN p->>'status' IN ('done','failed','ignored') THEN p->>'status' ELSE 'done' END,
         reply_text = p->>'reply_text', processed_at = now()
   WHERE id = v_turn;
  UPDATE bunn.conversations SET lease_turn_id = NULL, lease_until = NULL, last_activity_at = now()
   WHERE id = nullif(p->>'conversation_id','')::uuid AND lease_turn_id = v_turn;
  RETURN jsonb_build_object('released', true);
END $$;

-- Context injected into the coordinator prompt (bound to the current customer only)
CREATE OR REPLACE FUNCTION bunn.core_context(p jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE v_customer uuid := (p->>'customer_id')::uuid;
BEGIN
  RETURN jsonb_build_object(
    'now_cairo', bunn.cairo_fmt(now()),
    'customer', (SELECT jsonb_build_object('display_name', display_name, 'email_on_file', email) FROM bunn.customers WHERE id = v_customer),
    'open_order_draft', (SELECT jsonb_build_object('draft_ref', ref, 'revision', revision, 'notify_email', notify_email,
                                'total_egp', quote->'total_egp', 'lines', quote->'lines', 'fulfillment', quote->'fulfillment')
                           FROM bunn.order_drafts WHERE customer_id = v_customer AND status = 'open'),
    'open_booking_proposals', (SELECT coalesce(jsonb_agg(jsonb_build_object('proposal_ref', bp.ref, 'revision', bp.revision,
                                'kind', bp.kind, 'slot_id', bp.slot_id, 'title', s.title, 'first_meeting', bunn.cairo_fmt(s.first_starts_at))), '[]')
                           FROM bunn.booking_proposals bp JOIN bunn.v_slots s ON s.slot_id = bp.slot_id
                          WHERE bp.customer_id = v_customer AND bp.status = 'open'),
    'cases_under_human_review', (SELECT coalesce(jsonb_agg(jsonb_build_object('ticket_ref', t.ref, 'reason', t.reason,
                                'order_ref', o.ref, 'booking_ref', b.ref)), '[]')
                           FROM bunn.support_tickets t LEFT JOIN bunn.orders o ON o.id = t.order_id LEFT JOIN bunn.bookings b ON b.id = t.booking_id
                          WHERE t.customer_id = v_customer AND t.status = 'human_review')
  );
END $$;

-- =====================================================================
-- FUNCTIONS — catalog
-- =====================================================================
CREATE OR REPLACE FUNCTION bunn.catalog_search(p jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE
  v_query  text := lower(coalesce(p->>'query',''));
  v_cat    text := nullif(p->>'category','');
  v_type   text := nullif(p->>'coffee_type','');
  v_roast  text := nullif(p->'similar_to'->>'roast','');
  v_origin text := lower(coalesce(p->'similar_to'->>'origin',''));
  v_notes  text[] := coalesce(ARRAY(SELECT lower(jsonb_array_elements_text(coalesce(p->'similar_to'->'tasting_notes','[]'::jsonb)))), '{}');
  v_skus   text[] := coalesce(ARRAY(SELECT jsonb_array_elements_text(coalesce(p->'skus','[]'::jsonb))), '{}');
  v_limit  int := least(coalesce((p->>'limit')::int, 8), 20);
  v_tokens text[];
  v_result jsonb;
BEGIN
  v_tokens := ARRAY(SELECT t FROM regexp_split_to_table(v_query, '[^a-z0-9]+') t WHERE length(t) > 2);
  WITH stock AS (
    SELECT sku, sum(on_hand) AS total, jsonb_object_agg(branch_code, on_hand) AS by_branch
      FROM bunn.inventory GROUP BY sku
  ), scored AS (
    SELECT pr.*, coalesce(st.total,0) AS stock_total, coalesce(st.by_branch,'{}'::jsonb) AS stock_by_branch,
           (CASE WHEN pr.category = 'coffee' THEN coalesce(st.total,0) >= 100 ELSE coalesce(st.total,0) >= 1 END) AND pr.active AS available,
           ( (SELECT count(*) FROM unnest(v_tokens) t
               WHERE lower(pr.name || ' ' || coalesce(pr.origin,'') || ' ' || array_to_string(pr.tasting_notes,' ') || ' ' ||
                           coalesce(pr.added_flavoring,'') || ' ' || coalesce(pr.spices,'') || ' ' || pr.description || ' ' ||
                           array_to_string(pr.brew_methods,' ') || ' ' || coalesce(pr.coffee_type,'') || ' ' || pr.category) LIKE '%' || t || '%') * 2
           + (SELECT count(*) FROM unnest(pr.tasting_notes) n WHERE EXISTS (SELECT 1 FROM unnest(v_notes) q WHERE lower(n) LIKE '%' || q || '%' OR q LIKE '%' || lower(n) || '%')) * 3
           + CASE WHEN v_roast IS NOT NULL AND pr.roast = v_roast THEN 2 ELSE 0 END
           + CASE WHEN v_origin <> '' AND lower(coalesce(pr.origin,'')) LIKE '%' || v_origin || '%' THEN 3 ELSE 0 END
           ) AS score
      FROM bunn.products pr LEFT JOIN stock st ON st.sku = pr.sku
     WHERE pr.active
       AND (v_cat IS NULL OR pr.category = v_cat)
       AND (v_type IS NULL OR pr.coffee_type = v_type)
       AND (cardinality(v_skus) = 0 OR pr.sku = ANY(v_skus))
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'sku', sku, 'name', name, 'category', category, 'coffee_type', coffee_type, 'origin', origin, 'roast', roast,
           'process', process, 'natural_tasting_notes', tasting_notes, 'added_flavoring', added_flavoring, 'spices', spices,
           'brew_methods', brew_methods, 'description', description, 'available', available,
           'stock_unit', CASE WHEN category = 'coffee' THEN 'g' ELSE 'unit' END,
           'stock_total', stock_total, 'stock_by_branch', stock_by_branch, 'match_score', score)
           ORDER BY score DESC, available DESC, sort_order), '[]'::jsonb)
    INTO v_result
    FROM (SELECT * FROM scored ORDER BY score DESC, available DESC, sort_order LIMIT v_limit) x;
  RETURN jsonb_build_object('products', v_result, 'note', 'Prices are not included here; they come from Airtable.');
END $$;

-- =====================================================================
-- FUNCTIONS — orders
-- =====================================================================
CREATE OR REPLACE FUNCTION bunn.valid_email(e text) RETURNS boolean LANGUAGE sql IMMUTABLE AS $$
  SELECT e IS NOT NULL AND e ~* '^[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}$'
$$;

-- Stock check for a quote at its fulfilling branch (no locks; preview only)
CREATE OR REPLACE FUNCTION bunn.stock_check(p_quote jsonb) RETURNS jsonb LANGUAGE sql STABLE AS $$
  WITH need AS (
    SELECT l->>'sku' AS sku,
           sum(CASE WHEN l->>'category' = 'coffee' THEN (l->>'grams')::numeric * (l->>'quantity')::int ELSE (l->>'quantity')::int END) AS needed
      FROM jsonb_array_elements(p_quote->'lines') l GROUP BY 1
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object('sku', n.sku, 'needed', n.needed, 'on_hand', coalesce(i.on_hand,0),
                                               'ok', coalesce(i.on_hand,0) >= n.needed)), '[]')
    FROM need n LEFT JOIN bunn.inventory i ON i.sku = n.sku AND i.branch_code = p_quote->'fulfillment'->>'branch_code'
$$;

CREATE OR REPLACE FUNCTION bunn.save_order_draft(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_customer uuid := (p->>'customer_id')::uuid;
  v_turn     bigint := (p->>'turn_id')::bigint;
  v_quote    jsonb := p->'quote';
  v_email    text := nullif(trim(coalesce(p->>'notify_email','')),'');
  v_exp_rev  int := nullif(p->>'expected_revision','')::int;
  v_bad      text;
  d          bunn.order_drafts%ROWTYPE;
  v_stock    jsonb;
BEGIN
  IF v_customer IS NULL OR v_turn IS NULL THEN RAISE EXCEPTION 'customer_id and turn_id are required'; END IF;
  IF v_quote IS NULL OR jsonb_array_length(coalesce(v_quote->'lines','[]')) = 0 THEN
    RETURN jsonb_build_object('status','invalid','message','The draft needs at least one product line.');
  END IF;
  SELECT string_agg(l->>'sku', ', ') INTO v_bad FROM jsonb_array_elements(v_quote->'lines') l
   WHERE NOT EXISTS (SELECT 1 FROM bunn.products pr WHERE pr.sku = l->>'sku' AND pr.active);
  IF v_bad IS NOT NULL THEN
    RETURN jsonb_build_object('status','invalid','message','Unknown or inactive SKU: ' || v_bad);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM bunn.branches WHERE code = v_quote->'fulfillment'->>'branch_code') THEN
    RETURN jsonb_build_object('status','invalid','message','The fulfilling branch is missing or unknown.');
  END IF;
  IF v_email IS NOT NULL AND NOT bunn.valid_email(v_email) THEN
    RETURN jsonb_build_object('status','invalid','message','The email address looks invalid: ' || v_email);
  END IF;

  SELECT * INTO d FROM bunn.order_drafts WHERE customer_id = v_customer AND status = 'open' FOR UPDATE;
  IF FOUND THEN
    IF v_exp_rev IS NOT NULL AND v_exp_rev <> d.revision THEN
      RETURN jsonb_build_object('status','stale_revision','draft_ref', d.ref, 'current_revision', d.revision, 'quote', d.quote,
                                'message','The draft changed in the meantime. Show the current draft to the customer.');
    END IF;
    UPDATE bunn.order_drafts SET quote = v_quote, notify_email = coalesce(v_email, notify_email), revision = revision + 1,
           quoted_turn_id = v_turn, conversation_id = nullif(p->>'conversation_id','')::uuid, updated_at = now()
     WHERE id = d.id RETURNING * INTO d;
  ELSE
    INSERT INTO bunn.order_drafts(ref, customer_id, conversation_id, quote, notify_email, quoted_turn_id)
    VALUES ('DR-' || lpad(nextval('bunn.draft_ref_seq')::text, 6, '0'), v_customer, nullif(p->>'conversation_id','')::uuid, v_quote, v_email, v_turn)
    RETURNING * INTO d;
  END IF;

  v_stock := bunn.stock_check(d.quote);
  RETURN jsonb_build_object('status','saved','draft_ref', d.ref, 'revision', d.revision, 'quote', d.quote,
                            'notify_email', d.notify_email, 'stock', v_stock,
                            'all_in_stock', NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_stock) s WHERE NOT (s->>'ok')::boolean),
                            'next_step', 'Show this exact draft (items, grind, fulfillment, address, fees, total, payment, email) and ask the customer to confirm it explicitly.');
END $$;

-- Returns the customer's draft for re-pricing before confirmation (ownership enforced)
CREATE OR REPLACE FUNCTION bunn.get_owned_draft(p jsonb) RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT coalesce(
    (SELECT jsonb_build_object('found', true, 'draft_ref', ref, 'revision', revision, 'status', status, 'quote', quote, 'notify_email', notify_email)
       FROM bunn.order_drafts WHERE ref = upper(trim(p->>'draft_ref')) AND customer_id = (p->>'customer_id')::uuid),
    jsonb_build_object('found', false))
$$;

CREATE OR REPLACE FUNCTION bunn.alternatives_for(p_skus text[], p_branch text) RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT coalesce(jsonb_agg(x ORDER BY x->>'overlap' DESC), '[]') FROM (
    SELECT jsonb_build_object('sku', pr.sku, 'name', pr.name, 'roast', pr.roast, 'natural_tasting_notes', pr.tasting_notes,
                              'on_hand_at_branch', i.on_hand,
                              'overlap', (SELECT count(*) FROM bunn.products src, unnest(src.tasting_notes) n
                                           WHERE src.sku = ANY(p_skus) AND n = ANY(pr.tasting_notes))) AS x
      FROM bunn.products pr JOIN bunn.inventory i ON i.sku = pr.sku AND i.branch_code = p_branch
     WHERE pr.active AND NOT (pr.sku = ANY(p_skus))
       AND pr.category = (SELECT category FROM bunn.products WHERE sku = p_skus[1])
       AND i.on_hand >= CASE WHEN pr.category = 'coffee' THEN 250 ELSE 1 END
     LIMIT 3) s
$$;

-- Confirmation: ownership, exact revision, explicit confirmation, live price check, atomic stock decrement, idempotency.
CREATE OR REPLACE FUNCTION bunn.confirm_order(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_customer uuid := (p->>'customer_id')::uuid;
  v_turn     bigint := (p->>'turn_id')::bigint;
  v_rev      int := nullif(p->>'revision','')::int;
  v_confirm  boolean := coalesce((p->>'confirm_signal')::boolean, false);
  v_fresh    jsonb := p->'fresh_quote';
  d          bunn.order_drafts%ROWTYPE;
  o          bunn.orders%ROWTYPE;
  v_branch   text;
  v_short    jsonb;
  v_key      text;
  v_event    text;
  v_body     text;
  r          record;
  n          int := 0;
BEGIN
  SELECT * INTO d FROM bunn.order_drafts
   WHERE ref = upper(trim(p->>'draft_ref')) AND customer_id = v_customer FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('status','not_found','message','No draft with that reference belongs to this customer.');
  END IF;

  IF d.status = 'confirmed' THEN   -- replayed confirmation: return the existing order, do nothing else
    SELECT * INTO o FROM bunn.orders WHERE id = d.order_id;
    RETURN jsonb_build_object('status','already_confirmed','order_ref', o.ref, 'total_egp', o.total_egp,
                              'message','This draft was already confirmed earlier. No new order was created.',
                              'customer_email_requested', o.notify_email IS NOT NULL, 'notify_group', o.ref,
                              'email_event_key', (SELECT event_key FROM bunn.notification_outbox WHERE event_key = 'order_confirmed:' || o.ref));
  END IF;
  IF d.status <> 'open' THEN
    RETURN jsonb_build_object('status','draft_closed','message','This draft is no longer open.');
  END IF;
  -- revision omitted by the caller: use the current one (it was shown to the customer when it was saved; the later-turn check below still applies)
  IF v_rev IS NULL OR v_rev = 0 THEN v_rev := d.revision; END IF;
  IF v_rev IS NULL OR v_rev <> d.revision THEN
    RETURN jsonb_build_object('status','stale_revision','draft_ref', d.ref, 'current_revision', d.revision, 'quote', d.quote,
                              'message','The customer must confirm the CURRENT revision. Show it again.');
  END IF;
  IF NOT v_confirm OR v_turn <= d.quoted_turn_id THEN
    RETURN jsonb_build_object('status','needs_explicit_confirmation','draft_ref', d.ref, 'revision', d.revision,
                              'message','The customer has not explicitly confirmed this draft revision in a later message. Show the draft and ask for a clear yes.');
  END IF;
  IF d.quote->'fulfillment'->>'method' = 'delivery' AND coalesce(trim(d.quote->'fulfillment'->>'address'),'') = '' THEN
    RETURN jsonb_build_object('status','missing_details','message','A full delivery address is required before confirmation.');
  END IF;
  -- Receipt requested at the moment of confirming ("yes, and email me at …"): an email address does not change
  -- items or prices, so it is attached without a new revision. Only an explicitly given, valid address is accepted.
  IF nullif(trim(coalesce(p->>'notify_email','')), '') IS NOT NULL THEN
    IF NOT bunn.valid_email(trim(p->>'notify_email')) THEN
      RETURN jsonb_build_object('status','invalid','message','The receipt email address looks invalid: ' || trim(p->>'notify_email'));
    END IF;
    UPDATE bunn.order_drafts SET notify_email = trim(p->>'notify_email'), updated_at = now() WHERE id = d.id RETURNING * INTO d;
  END IF;

  -- Live price / fee check against Airtable values computed by the workflow just now
  IF v_fresh IS NULL OR (v_fresh->>'total_egp') IS NULL THEN
    RETURN jsonb_build_object('status','invalid','message','Fresh quote missing; cannot verify current prices.');
  END IF;
  IF (v_fresh->>'price_fingerprint') IS DISTINCT FROM (d.quote->>'price_fingerprint') THEN
    UPDATE bunn.order_drafts SET quote = v_fresh, revision = revision + 1, quoted_turn_id = v_turn, updated_at = now()
     WHERE id = d.id RETURNING * INTO d;
    RETURN jsonb_build_object('status','price_changed','draft_ref', d.ref, 'revision', d.revision,
                              'old_total_egp', p->'old_total_egp', 'quote', d.quote,
                              'message','A price or delivery fee changed since the quote. Show the revised quote and ask for a fresh confirmation.');
  END IF;

  v_branch := d.quote->'fulfillment'->>'branch_code';

  -- Lock inventory rows in a fixed order, then check stock
  PERFORM 1 FROM bunn.inventory WHERE branch_code = v_branch
     AND sku IN (SELECT l->>'sku' FROM jsonb_array_elements(d.quote->'lines') l) ORDER BY sku FOR UPDATE;
  SELECT jsonb_agg(s) INTO v_short FROM jsonb_array_elements(bunn.stock_check(d.quote)) s WHERE NOT (s->>'ok')::boolean;
  IF v_short IS NOT NULL THEN
    RETURN jsonb_build_object('status','insufficient_stock','draft_ref', d.ref, 'short', v_short,
             'alternatives', bunn.alternatives_for(ARRAY(SELECT x->>'sku' FROM jsonb_array_elements(v_short) x), v_branch),
             'message','Not enough stock at the fulfilling branch. Offer an available alternative; nothing was charged or reserved.');
  END IF;

  v_key := 'order:' || d.id || ':' || d.revision;
  INSERT INTO bunn.orders(ref, customer_id, draft_id, draft_revision, idempotency_key, fulfillment_method, branch_code,
                          delivery_neighborhood, delivery_address, payment_method, subtotal_egp, delivery_fee_egp, total_egp,
                          notify_email, quote_snapshot)
  VALUES ('BN-ORD-' || lpad(nextval('bunn.order_ref_seq')::text, 6, '0'), v_customer, d.id, d.revision, v_key,
          d.quote->'fulfillment'->>'method', v_branch, d.quote->'fulfillment'->>'neighborhood', d.quote->'fulfillment'->>'address',
          CASE WHEN d.quote->'fulfillment'->>'method' = 'delivery' THEN 'pay_on_delivery' ELSE 'pay_on_pickup' END,
          (d.quote->>'subtotal_egp')::numeric, (d.quote->>'delivery_fee_egp')::numeric, (d.quote->>'total_egp')::numeric,
          d.notify_email, d.quote)
  ON CONFLICT (idempotency_key) DO NOTHING
  RETURNING * INTO o;
  IF o.id IS NULL THEN
    SELECT * INTO o FROM bunn.orders WHERE idempotency_key = v_key;
    RETURN jsonb_build_object('status','already_confirmed','order_ref', o.ref, 'total_egp', o.total_egp);
  END IF;

  FOR r IN SELECT l FROM jsonb_array_elements(d.quote->'lines') l LOOP
    n := n + 1;
    INSERT INTO bunn.order_items(order_id, line_no, sku, product_name, size_label, grams, quantity, grind, unit_price_egp, line_total_egp, price_key)
    VALUES (o.id, n, r.l->>'sku', r.l->>'name', r.l->>'size_label', nullif(r.l->>'grams','')::int, (r.l->>'quantity')::int,
            nullif(r.l->>'grind',''), (r.l->>'unit_price_egp')::numeric, (r.l->>'line_total_egp')::numeric, r.l->>'price_key');
    UPDATE bunn.inventory
       SET on_hand = on_hand - CASE WHEN r.l->>'category' = 'coffee' THEN (r.l->>'grams')::numeric * (r.l->>'quantity')::int
                                    ELSE (r.l->>'quantity')::int END,
           updated_at = now()
     WHERE branch_code = v_branch AND sku = r.l->>'sku';
  END LOOP;

  UPDATE bunn.order_drafts SET status = 'confirmed', confirmed_revision = d.revision, order_id = o.id, updated_at = now() WHERE id = d.id;

  SELECT string_agg(format('- %s %s x%s%s: EGP %s', l->>'name', l->>'size_label', l->>'quantity',
                           CASE WHEN coalesce(l->>'grind','') <> '' THEN ', ' || replace(l->>'grind','_',' ') ELSE '' END,
                           l->>'line_total_egp'), E'\n')
    INTO v_body FROM jsonb_array_elements(d.quote->'lines') l;

  -- 1) Staff: always notified so the branch can prepare the order (same transaction as the order)
  PERFORM bunn.enqueue_email('staff_order:' || o.ref, 'staff_order', bunn.staff_email(),
    '[Bunn order] ' || o.ref || ' — prepare for ' || CASE WHEN o.fulfillment_method = 'delivery' THEN 'delivery' ELSE 'pickup' END ||
      ' (' || (SELECT name FROM bunn.branches WHERE code = o.branch_code) || ')',
    'New confirmed order to prepare.' || E'\n\nOrder: ' || o.ref ||
    E'\nCustomer: ' || coalesce((SELECT display_name FROM bunn.customers WHERE id = v_customer), '(no name)') ||
    ' (Telegram ' || coalesce((SELECT external_user_id FROM bunn.customer_identities WHERE customer_id = v_customer LIMIT 1), '?') || ')' ||
    E'\nBranch: ' || (SELECT name FROM bunn.branches WHERE code = o.branch_code) || E'\n\nItems:\n' || v_body ||
    E'\n\nDelivery fee: EGP ' || o.delivery_fee_egp || E'\nTotal to collect: EGP ' || o.total_egp ||
    E'\n' || CASE WHEN o.fulfillment_method = 'delivery'
                  THEN 'Deliver to: ' || o.delivery_address || ' (' || o.delivery_neighborhood || '). Collect payment on delivery.'
                  ELSE 'Customer picks up at the branch. Collect payment on pickup.' END,
    o.ref, 'staff');

  -- 2) Customer: only if they asked for an email confirmation and gave an address
  IF d.notify_email IS NOT NULL THEN
    UPDATE bunn.customers SET email = d.notify_email WHERE id = v_customer;
    v_event := bunn.enqueue_email('order_confirmed:' || o.ref, 'order_confirmation', d.notify_email,
      'Your Bunn order ' || o.ref || ' is confirmed',
      'Thank you for your order.' || E'\n\nOrder: ' || o.ref || E'\n' || v_body ||
      E'\nDelivery fee: EGP ' || o.delivery_fee_egp || E'\nTotal: EGP ' || o.total_egp ||
      E'\n\n' || CASE WHEN o.fulfillment_method = 'delivery'
                      THEN 'Delivery to: ' || o.delivery_address || ' (' || o.delivery_neighborhood || '). Pay on delivery.'
                      ELSE 'Pickup at: ' || (SELECT name || ', ' || address FROM bunn.branches WHERE code = o.branch_code) || '. Pay on pickup.' END,
      o.ref, 'customer');
  END IF;

  RETURN jsonb_build_object('status','confirmed','order_ref', o.ref, 'total_egp', o.total_egp, 'subtotal_egp', o.subtotal_egp,
                            'delivery_fee_egp', o.delivery_fee_egp, 'payment_method', o.payment_method,
                            'fulfillment_method', o.fulfillment_method, 'branch_code', o.branch_code,
                            'customer_email_requested', d.notify_email IS NOT NULL,
                            'email_event_key', v_event, 'notify_group', o.ref,
                            'message','Order committed. Stock decremented in the same transaction. Staff notified to prepare it.');
END $$;

-- =====================================================================
-- FUNCTIONS — knowledge policy values
-- =====================================================================
CREATE OR REPLACE FUNCTION bunn.active_policy(p_key text) RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object('key', pv.key, 'value', pv.value, 'clause_id', pv.clause_id, 'section', pv.section,
                            'guide', d.title, 'version_no', v.version_no, 'version_id', v.id,
                            'source_edited_at', v.source_edited_at)
    FROM bunn.kb_policy_values pv
    JOIN bunn.kb_versions v ON v.id = pv.version_id
    JOIN bunn.kb_documents d ON d.active_version_id = v.id AND d.status = 'active'   -- active version only
   WHERE pv.key = p_key
   ORDER BY v.activated_at DESC
   LIMIT 1
$$;

-- =====================================================================
-- FUNCTIONS — training
-- =====================================================================
CREATE OR REPLACE FUNCTION bunn.slot_json(p_slot text) RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object('slot_id', slot_id, 'offering_id', offering_id, 'title', title, 'kind', kind, 'audience', audience,
                            'branch_code', branch_code, 'branch_name', branch_name, 'fee_egp', fee_egp,
                            'capacity', capacity, 'seats_left', seats_left, 'first_meeting', bunn.cairo_fmt(first_starts_at),
                            'hours_until_start', round(extract(epoch FROM first_starts_at - now()) / 3600, 1),
                            'meetings', meetings)
    FROM bunn.v_slots WHERE slot_id = p_slot
$$;

CREATE OR REPLACE FUNCTION bunn.nearest_alternatives(p_slot text, p_seats int, p_exclude text DEFAULT NULL) RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT coalesce(jsonb_agg(bunn.slot_json(a.slot_id) ORDER BY a.dist), '[]') FROM (
    SELECT s.slot_id, abs(extract(epoch FROM s.first_starts_at - ref.first_starts_at)) AS dist
      FROM bunn.v_slots s, bunn.v_slots ref
     WHERE ref.slot_id = p_slot AND s.offering_id = ref.offering_id AND s.slot_id <> p_slot
       AND (p_exclude IS NULL OR s.slot_id <> p_exclude)
       AND s.status = 'open' AND s.seats_left >= p_seats AND s.first_starts_at > now()
     ORDER BY dist LIMIT 3) a
$$;

CREATE OR REPLACE FUNCTION bunn.training_options(p jsonb) RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object(
    'offerings', (SELECT jsonb_agg(jsonb_build_object('offering_id', id, 'title', title, 'kind', kind, 'audience', audience,
                         'fee_egp', fee_egp, 'meetings', meetings, 'duration_minutes', duration_minutes, 'description', description))
                    FROM bunn.training_offerings
                   WHERE nullif(p->>'audience','') IS NULL OR audience = p->>'audience'),
    'slots', (SELECT coalesce(jsonb_agg(bunn.slot_json(slot_id) ORDER BY first_starts_at), '[]')
                FROM bunn.v_slots
               WHERE status = 'open' AND first_starts_at > now()
                 AND (nullif(p->>'audience','') IS NULL OR audience = p->>'audience')
                 AND (nullif(p->>'branch_code','') IS NULL OR branch_code = p->>'branch_code')
                 AND (nullif(p->>'offering_id','') IS NULL OR offering_id = p->>'offering_id')));
$$;

CREATE OR REPLACE FUNCTION bunn.save_booking_proposal(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_customer uuid := (p->>'customer_id')::uuid;
  v_turn     bigint := (p->>'turn_id')::bigint;
  v_slot     text := upper(trim(coalesce(p->>'slot_id','')));
  v_seats    int := coalesce(nullif(p->>'seats','')::int, 1);
  v_email    text := nullif(trim(coalesce(p->>'notify_email','')),'');
  s          record;
  bp         bunn.booking_proposals%ROWTYPE;
BEGIN
  IF v_customer IS NULL OR v_turn IS NULL THEN RAISE EXCEPTION 'customer_id and turn_id are required'; END IF;
  IF v_seats NOT BETWEEN 1 AND 2 THEN
    RETURN jsonb_build_object('status','invalid','message','Bookings are for 1 or 2 seats. Larger groups go to staff.');
  END IF;
  SELECT * INTO s FROM bunn.v_slots WHERE slot_id = v_slot;
  IF NOT FOUND OR s.status <> 'open' OR s.first_starts_at <= now() THEN
    RETURN jsonb_build_object('status','invalid','message','That training date is not open for booking.');
  END IF;
  IF v_email IS NOT NULL AND NOT bunn.valid_email(v_email) THEN
    RETURN jsonb_build_object('status','invalid','message','The email address looks invalid: ' || v_email);
  END IF;
  IF EXISTS (SELECT 1 FROM bunn.bookings WHERE customer_id = v_customer AND slot_id = v_slot AND status = 'confirmed') THEN
    RETURN jsonb_build_object('status','already_booked','message','The customer already has a booking for this date.');
  END IF;
  IF s.seats_left < v_seats THEN
    RETURN jsonb_build_object('status','slot_full','slot', bunn.slot_json(v_slot),
                              'alternatives', bunn.nearest_alternatives(v_slot, v_seats));
  END IF;

  SELECT * INTO bp FROM bunn.booking_proposals WHERE customer_id = v_customer AND kind = 'new' AND status = 'open' FOR UPDATE;
  -- One proposal per customer turn: an agent must not save a proposal for every option it lists
  IF FOUND AND bp.quoted_turn_id = v_turn AND bp.slot_id <> v_slot THEN
    RETURN jsonb_build_object('status','choose_one_date_first', 'proposal_ref', bp.ref, 'revision', bp.revision,
      'message','A proposal for a different date was already saved in this turn. Do not save one proposal per option: list the dates with list_training_options and save a proposal only for the single date the customer chooses.');
  END IF;
  IF FOUND THEN
    UPDATE bunn.booking_proposals SET slot_id = v_slot, seats = v_seats, notify_email = coalesce(v_email, notify_email),
           revision = revision + 1, quoted_turn_id = v_turn, conversation_id = nullif(p->>'conversation_id','')::uuid, updated_at = now()
     WHERE id = bp.id RETURNING * INTO bp;
  ELSE
    INSERT INTO bunn.booking_proposals(ref, customer_id, conversation_id, kind, slot_id, seats, notify_email, quoted_turn_id)
    VALUES ('BP-' || lpad(nextval('bunn.proposal_ref_seq')::text, 6, '0'), v_customer, nullif(p->>'conversation_id','')::uuid, 'new',
            v_slot, v_seats, v_email, v_turn)
    RETURNING * INTO bp;
  END IF;

  RETURN jsonb_build_object('status','saved','proposal_ref', bp.ref, 'revision', bp.revision, 'seats', bp.seats,
                            'notify_email', bp.notify_email, 'total_fee_egp', s.fee_egp * bp.seats,
                            'payment', 'Pay at the branch on the first meeting day.',
                            'slot', bunn.slot_json(v_slot),
                            'next_step', CASE WHEN s.kind = 'course'
                                              THEN 'Show ALL meeting dates of the cohort, branch, fee and seats, then ask for explicit confirmation.'
                                              ELSE 'Show date, time, branch, fee and seats, then ask for explicit confirmation.' END);
END $$;

CREATE OR REPLACE FUNCTION bunn.confirm_booking(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_customer uuid := (p->>'customer_id')::uuid;
  v_turn     bigint := (p->>'turn_id')::bigint;
  v_rev      int := nullif(p->>'revision','')::int;
  v_confirm  boolean := coalesce((p->>'confirm_signal')::boolean, false);
  bp         bunn.booking_proposals%ROWTYPE;
  sl         bunn.training_slots%ROWTYPE;
  b          bunn.bookings%ROWTYPE;
  v_fee      numeric;
  v_event    text;
  v_slotj    jsonb;
BEGIN
  SELECT * INTO bp FROM bunn.booking_proposals
   WHERE ref = upper(trim(p->>'proposal_ref')) AND customer_id = v_customer AND kind = 'new' FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('status','not_found','message','No booking proposal with that reference belongs to this customer.');
  END IF;
  IF bp.status = 'confirmed' THEN
    SELECT * INTO b FROM bunn.bookings WHERE ref = bp.result_ref;
    RETURN jsonb_build_object('status','already_confirmed','booking_ref', b.ref, 'slot', bunn.slot_json(b.slot_id),
                              'message','This booking was already confirmed. No new seat was reserved.',
                              'notify_group', b.ref, 'customer_email_requested', b.notify_email IS NOT NULL,
                              'email_event_key', (SELECT event_key FROM bunn.notification_outbox WHERE event_key = 'booking_confirmed:' || b.ref));
  END IF;
  IF bp.status <> 'open' THEN
    RETURN jsonb_build_object('status','proposal_closed','message','This proposal is closed (status ' || bp.status || '). Prepare a new one.');
  END IF;
  IF v_rev IS NULL OR v_rev = 0 THEN v_rev := bp.revision; END IF;
  IF v_rev IS NULL OR v_rev <> bp.revision THEN
    RETURN jsonb_build_object('status','stale_revision','proposal_ref', bp.ref, 'current_revision', bp.revision);
  END IF;
  IF NOT v_confirm OR v_turn <= bp.quoted_turn_id THEN
    RETURN jsonb_build_object('status','needs_explicit_confirmation','proposal_ref', bp.ref, 'revision', bp.revision,
                              'message','The customer has not explicitly confirmed this proposal in a later message.');
  END IF;

  -- Atomic capacity check: the slot row lock serialises competing confirmations
  SELECT * INTO sl FROM bunn.training_slots WHERE id = bp.slot_id FOR UPDATE;
  IF sl.status <> 'open' OR sl.capacity - sl.seats_taken < bp.seats THEN
    UPDATE bunn.booking_proposals SET status = 'failed_full', updated_at = now() WHERE id = bp.id;
    RETURN jsonb_build_object('status','slot_full','slot', bunn.slot_json(bp.slot_id),
                              'alternatives', bunn.nearest_alternatives(bp.slot_id, bp.seats),
                              'message','Someone else took the last seat first. Nothing was reserved. Offer the nearest alternative.');
  END IF;

  SELECT fee_egp INTO v_fee FROM bunn.training_offerings WHERE id = sl.offering_id;
  INSERT INTO bunn.bookings(ref, customer_id, slot_id, seats, fee_egp_snapshot, idempotency_key, notify_email)
  VALUES ('BN-BKG-' || lpad(nextval('bunn.booking_ref_seq')::text, 6, '0'), v_customer, bp.slot_id, bp.seats, v_fee * bp.seats,
          'booking:' || bp.id || ':' || bp.revision, bp.notify_email)
  RETURNING * INTO b;
  UPDATE bunn.training_slots SET seats_taken = seats_taken + bp.seats WHERE id = sl.id;
  UPDATE bunn.booking_proposals SET status = 'confirmed', result_ref = b.ref, updated_at = now() WHERE id = bp.id;

  v_slotj := bunn.slot_json(b.slot_id);
  -- 1) Staff: always notified (seat list / preparation)
  PERFORM bunn.enqueue_email('staff_booking:' || b.ref, 'staff_booking', bunn.staff_email(),
    '[Bunn training] ' || b.ref || ' — ' || (v_slotj->>'title') || ', ' || (v_slotj->>'first_meeting'),
    'New confirmed training booking.' || E'\n\nBooking: ' || b.ref ||
    E'\nCustomer: ' || coalesce((SELECT display_name FROM bunn.customers WHERE id = v_customer), '(no name)') ||
    ' (Telegram ' || coalesce((SELECT external_user_id FROM bunn.customer_identities WHERE customer_id = v_customer LIMIT 1), '?') || ')' ||
    E'\nTraining: ' || (v_slotj->>'title') || ' — ' || (v_slotj->>'branch_name') ||
    E'\nSeats: ' || b.seats || ' (seats left now: ' || (v_slotj->>'seats_left') || ')' ||
    E'\nFee to collect at the branch: EGP ' || b.fee_egp_snapshot || E'\nMeetings:\n' ||
    (SELECT string_agg('- ' || (m->>'starts') || '–' || (m->>'ends'), E'\n') FROM jsonb_array_elements(v_slotj->'meetings') m),
    b.ref, 'staff');
  -- 2) Customer: only on request
  IF bp.notify_email IS NOT NULL THEN
    UPDATE bunn.customers SET email = bp.notify_email WHERE id = v_customer;
    v_event := bunn.enqueue_email('booking_confirmed:' || b.ref, 'booking_confirmation', bp.notify_email,
      'Your Bunn training booking ' || b.ref || ' is confirmed',
      'Your place is reserved.' || E'\n\nBooking: ' || b.ref || E'\n' || (v_slotj->>'title') || ' — ' || (v_slotj->>'branch_name') ||
      E'\nSeats: ' || b.seats || E'\nFee: EGP ' || b.fee_egp_snapshot || ' (pay at the branch)' || E'\nMeetings:\n' ||
      (SELECT string_agg('- ' || (m->>'starts') || '–' || (m->>'ends'), E'\n') FROM jsonb_array_elements(v_slotj->'meetings') m),
      b.ref, 'customer');
  END IF;

  RETURN jsonb_build_object('status','confirmed','booking_ref', b.ref, 'seats', b.seats, 'fee_egp', b.fee_egp_snapshot,
                            'slot', v_slotj, 'email_event_key', v_event, 'notify_group', b.ref,
                            'customer_email_requested', bp.notify_email IS NOT NULL,
                            'message','Seat reserved. Capacity was checked and updated in the same transaction.');
END $$;

CREATE OR REPLACE FUNCTION bunn.list_my_bookings(p jsonb) RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object('bookings', coalesce(jsonb_agg(jsonb_build_object(
           'booking_ref', b.ref, 'status', b.status, 'seats', b.seats, 'fee_egp', b.fee_egp_snapshot,
           'under_human_review', b.review_ticket_id IS NOT NULL, 'slot', bunn.slot_json(b.slot_id)) ORDER BY b.created_at DESC), '[]'))
    FROM bunn.bookings b WHERE b.customer_id = (p->>'customer_id')::uuid
$$;

CREATE OR REPLACE FUNCTION bunn.propose_reschedule(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_customer uuid := (p->>'customer_id')::uuid;
  v_turn     bigint := (p->>'turn_id')::bigint;
  v_target   text := nullif(upper(trim(coalesce(p->>'target_slot_id',''))),'');
  v_email    text := nullif(trim(coalesce(p->>'notify_email','')),'');
  b          bunn.bookings%ROWTYPE;
  cur        record;
  tgt        record;
  v_policy   jsonb;
  v_deadline numeric;
  v_hours    numeric;
  bp         bunn.booking_proposals%ROWTYPE;
BEGIN
  -- Ownership: the lookup is filtered by the bound customer. Someone else's reference looks exactly like a missing one.
  SELECT * INTO b FROM bunn.bookings
   WHERE ref = upper(trim(coalesce(p->>'booking_ref',''))) AND customer_id = v_customer AND status = 'confirmed';
  IF NOT FOUND THEN
    RETURN jsonb_build_object('status','not_found','message','No confirmed booking with that reference belongs to this customer.');
  END IF;
  IF b.review_ticket_id IS NOT NULL THEN
    RETURN jsonb_build_object('status','under_human_review','booking_ref', b.ref,
                              'message','This booking is under staff review. Automation must not change it.');
  END IF;

  v_policy := bunn.active_policy('reschedule_deadline_hours');
  IF v_policy IS NULL THEN
    RETURN jsonb_build_object('status','policy_unavailable','message','The rescheduling policy is not indexed. Hand off to staff.');
  END IF;
  v_deadline := (v_policy->>'value')::numeric;
  SELECT * INTO cur FROM bunn.v_slots WHERE slot_id = b.slot_id;
  v_hours := extract(epoch FROM cur.first_starts_at - now()) / 3600;
  IF v_hours < v_deadline THEN
    RETURN jsonb_build_object('status','outside_policy','booking_ref', b.ref, 'hours_until_start', round(v_hours,1),
                              'deadline_hours', v_deadline, 'policy', v_policy,
                              'message','Rescheduling is not allowed this close to the start. Cite the policy clause; offer a staff review if the customer has an exceptional reason.');
  END IF;

  IF v_target IS NULL THEN
    RETURN jsonb_build_object('status','choose_target','booking_ref', b.ref, 'current', bunn.slot_json(b.slot_id),
                              'policy', v_policy, 'hours_until_start', round(v_hours,1),
                              'alternatives', bunn.nearest_alternatives(b.slot_id, b.seats));
  END IF;

  SELECT * INTO tgt FROM bunn.v_slots WHERE slot_id = v_target;
  IF NOT FOUND OR tgt.offering_id <> cur.offering_id OR tgt.slot_id = cur.slot_id OR tgt.status <> 'open' OR tgt.first_starts_at <= now() THEN
    RETURN jsonb_build_object('status','invalid_target','message','The target must be a future open date of the same training.',
                              'alternatives', bunn.nearest_alternatives(b.slot_id, b.seats));
  END IF;
  IF tgt.seats_left < b.seats THEN
    RETURN jsonb_build_object('status','target_full','alternatives', bunn.nearest_alternatives(b.slot_id, b.seats, v_target));
  END IF;

  SELECT * INTO bp FROM bunn.booking_proposals WHERE customer_id = v_customer AND kind = 'reschedule' AND status = 'open' FOR UPDATE;
  IF FOUND THEN
    UPDATE bunn.booking_proposals SET slot_id = v_target, booking_id = b.id, seats = b.seats, policy_snapshot = v_policy,
           notify_email = coalesce(v_email, notify_email, b.notify_email), revision = revision + 1, quoted_turn_id = v_turn, updated_at = now()
     WHERE id = bp.id RETURNING * INTO bp;
  ELSE
    INSERT INTO bunn.booking_proposals(ref, customer_id, conversation_id, kind, slot_id, seats, booking_id, notify_email, policy_snapshot, quoted_turn_id)
    VALUES ('BP-' || lpad(nextval('bunn.proposal_ref_seq')::text, 6, '0'), v_customer, nullif(p->>'conversation_id','')::uuid, 'reschedule',
            v_target, b.seats, b.id, coalesce(v_email, b.notify_email), v_policy, v_turn)
    RETURNING * INTO bp;
  END IF;

  RETURN jsonb_build_object('status','saved','proposal_ref', bp.ref, 'revision', bp.revision, 'booking_ref', b.ref,
                            'from', bunn.slot_json(b.slot_id), 'to', bunn.slot_json(v_target), 'policy', v_policy,
                            'notify_email', bp.notify_email,
                            'next_step','Show the current and the new date(s) and ask for explicit confirmation of this move.');
END $$;

CREATE OR REPLACE FUNCTION bunn.confirm_reschedule(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_customer uuid := (p->>'customer_id')::uuid;
  v_turn     bigint := (p->>'turn_id')::bigint;
  v_rev      int := nullif(p->>'revision','')::int;
  v_confirm  boolean := coalesce((p->>'confirm_signal')::boolean, false);
  bp         bunn.booking_proposals%ROWTYPE;
  b          bunn.bookings%ROWTYPE;
  v_from     text;
  v_policy   jsonb;
  v_hours    numeric;
  v_free     int;
  v_change   text;
  v_event    text;
  v_toj      jsonb;
BEGIN
  SELECT * INTO bp FROM bunn.booking_proposals
   WHERE ref = upper(trim(p->>'proposal_ref')) AND customer_id = v_customer AND kind = 'reschedule' FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('status','not_found','message','No reschedule proposal with that reference belongs to this customer.');
  END IF;
  IF bp.status = 'confirmed' THEN
    RETURN jsonb_build_object('status','already_confirmed','change_ref', bp.result_ref,
                              'booking', (SELECT jsonb_build_object('booking_ref', ref, 'slot', bunn.slot_json(slot_id)) FROM bunn.bookings WHERE id = bp.booking_id));
  END IF;
  IF bp.status <> 'open' THEN
    RETURN jsonb_build_object('status','proposal_closed','message','This proposal is closed (status ' || bp.status || ').');
  END IF;
  IF v_rev IS NULL OR v_rev = 0 THEN v_rev := bp.revision; END IF;
  IF v_rev IS NULL OR v_rev <> bp.revision THEN
    RETURN jsonb_build_object('status','stale_revision','proposal_ref', bp.ref, 'current_revision', bp.revision);
  END IF;
  IF NOT v_confirm OR v_turn <= bp.quoted_turn_id THEN
    RETURN jsonb_build_object('status','needs_explicit_confirmation','proposal_ref', bp.ref, 'revision', bp.revision);
  END IF;

  SELECT * INTO b FROM bunn.bookings WHERE id = bp.booking_id AND customer_id = v_customer FOR UPDATE;
  IF NOT FOUND OR b.status <> 'confirmed' THEN
    RETURN jsonb_build_object('status','not_found','message','The booking is no longer active.');
  END IF;
  IF b.review_ticket_id IS NOT NULL THEN
    RETURN jsonb_build_object('status','under_human_review','booking_ref', b.ref);
  END IF;

  -- Re-apply the CURRENT active policy at confirmation time (same rule the knowledge answer cites)
  v_policy := bunn.active_policy('reschedule_deadline_hours');
  SELECT extract(epoch FROM first_starts_at - now()) / 3600 INTO v_hours FROM bunn.v_slots WHERE slot_id = b.slot_id;
  IF v_policy IS NULL OR v_hours < (v_policy->>'value')::numeric THEN
    UPDATE bunn.booking_proposals SET status = 'cancelled', updated_at = now() WHERE id = bp.id;
    RETURN jsonb_build_object('status','outside_policy','policy', v_policy, 'hours_until_start', round(v_hours,1),
                              'message','The active policy no longer allows this move. The original booking is unchanged.');
  END IF;

  v_from := b.slot_id;
  -- Lock both slot rows in a fixed order to avoid deadlocks
  PERFORM 1 FROM bunn.training_slots WHERE id IN (v_from, bp.slot_id) ORDER BY id FOR UPDATE;
  SELECT capacity - seats_taken INTO v_free FROM bunn.training_slots WHERE id = bp.slot_id AND status = 'open';
  IF v_free IS NULL OR v_free < b.seats THEN
    UPDATE bunn.booking_proposals SET status = 'failed_full', updated_at = now() WHERE id = bp.id;
    RETURN jsonb_build_object('status','target_full','booking_ref', b.ref,
                              'original_booking_preserved', bunn.slot_json(v_from),
                              'alternatives', bunn.nearest_alternatives(v_from, b.seats, bp.slot_id),
                              'message','The new date filled up before confirmation. The original booking is unchanged.');
  END IF;

  UPDATE bunn.training_slots SET seats_taken = seats_taken - b.seats WHERE id = v_from;
  UPDATE bunn.training_slots SET seats_taken = seats_taken + b.seats WHERE id = bp.slot_id;
  UPDATE bunn.bookings SET slot_id = bp.slot_id, updated_at = now() WHERE id = b.id;
  v_change := 'CHG-' || lpad(nextval('bunn.change_ref_seq')::text, 6, '0');
  INSERT INTO bunn.booking_changes(ref, booking_id, from_slot_id, to_slot_id, idempotency_key, policy_snapshot)
  VALUES (v_change, b.id, v_from, bp.slot_id, 'reschedule:' || bp.id || ':' || bp.revision, v_policy);
  UPDATE bunn.booking_proposals SET status = 'confirmed', result_ref = v_change, updated_at = now() WHERE id = bp.id;

  v_toj := bunn.slot_json(bp.slot_id);
  -- 1) Staff: always notified (both seat lists change)
  PERFORM bunn.enqueue_email('staff_reschedule:' || v_change, 'staff_reschedule', bunn.staff_email(),
    '[Bunn training] ' || b.ref || ' moved — ' || v_change,
    'A training booking was rescheduled.' || E'\n\nBooking: ' || b.ref || E'\nChange: ' || v_change ||
    E'\nCustomer: ' || coalesce((SELECT display_name FROM bunn.customers WHERE id = v_customer), '(no name)') ||
    E'\nFrom: ' || (bunn.slot_json(v_from)->>'first_meeting') || ' — ' || (bunn.slot_json(v_from)->>'branch_name') ||
    E'\nTo:   ' || (v_toj->>'first_meeting') || ' — ' || (v_toj->>'branch_name') || E'\nSeats: ' || b.seats ||
    E'\nPolicy applied: ' || (v_policy->>'guide') || ', clause ' || coalesce(v_policy->>'clause_id','') || ' (version ' || (v_policy->>'version_no') || ')',
    v_change, 'staff');
  -- 2) Customer: only on request
  IF bp.notify_email IS NOT NULL THEN
    v_event := bunn.enqueue_email('booking_rescheduled:' || b.ref || ':' || v_change, 'reschedule_confirmation', bp.notify_email,
      'Your Bunn booking ' || b.ref || ' has been moved',
      'Your booking was rescheduled.' || E'\n\nBooking: ' || b.ref || E'\nChange: ' || v_change ||
      E'\nNew date: ' || (v_toj->>'first_meeting') || ' — ' || (v_toj->>'branch_name') ||
      E'\nPolicy applied: ' || (v_policy->>'guide') || ', clause ' || coalesce(v_policy->>'clause_id','') || ' (version ' || (v_policy->>'version_no') || ')',
      v_change, 'customer');
  END IF;

  RETURN jsonb_build_object('status','confirmed','booking_ref', b.ref, 'change_ref', v_change,
                            'from', bunn.slot_json(v_from), 'to', v_toj, 'policy', v_policy, 'email_event_key', v_event,
                            'notify_group', v_change, 'customer_email_requested', bp.notify_email IS NOT NULL);
END $$;

-- =====================================================================
-- FUNCTIONS — after-sales and human handoff
-- =====================================================================
CREATE OR REPLACE FUNCTION bunn.list_my_records(p jsonb) RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object(
    'orders', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                 'order_ref', o.ref, 'placed', bunn.cairo_fmt(o.created_at), 'status', o.status,
                 'fulfillment', o.fulfillment_method, 'branch_code', o.branch_code, 'neighborhood', o.delivery_neighborhood,
                 'agreed_subtotal_egp', o.subtotal_egp, 'agreed_delivery_fee_egp', o.delivery_fee_egp, 'agreed_total_egp', o.total_egp,
                 'under_human_review', o.review_ticket_id IS NOT NULL,
                 'items', (SELECT jsonb_agg(jsonb_build_object('sku', i.sku, 'name', i.product_name, 'size', i.size_label,
                                   'quantity', i.quantity, 'grind', i.grind, 'agreed_unit_price_egp', i.unit_price_egp,
                                   'line_total_egp', i.line_total_egp) ORDER BY i.line_no)
                             FROM bunn.order_items i WHERE i.order_id = o.id)) ORDER BY o.created_at DESC), '[]')
                 FROM bunn.orders o WHERE o.customer_id = (p->>'customer_id')::uuid),
    'bookings', bunn.list_my_bookings(p)->'bookings',
    'open_tickets', (SELECT coalesce(jsonb_agg(jsonb_build_object('ticket_ref', ref, 'reason', reason, 'status', status)), '[]')
                       FROM bunn.support_tickets WHERE customer_id = (p->>'customer_id')::uuid AND status = 'human_review'))
$$;

CREATE OR REPLACE FUNCTION bunn.create_ticket(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_customer uuid := (p->>'customer_id')::uuid;
  v_order    bunn.orders%ROWTYPE;
  v_booking  bunn.bookings%ROWTYPE;
  t          bunn.support_tickets%ROWTYPE;
  v_event    text;
  v_staff    text := bunn.setting('staff_email');
  v_name     text;
BEGIN
  IF coalesce(trim(p->>'summary'),'') = '' THEN
    RETURN jsonb_build_object('status','invalid','message','A short conversation summary is required.');
  END IF;
  IF nullif(trim(coalesce(p->>'order_ref','')),'') IS NOT NULL THEN
    SELECT * INTO v_order FROM bunn.orders WHERE ref = upper(trim(p->>'order_ref')) AND customer_id = v_customer;
    IF NOT FOUND THEN RETURN jsonb_build_object('status','reference_not_found','message','That order reference does not belong to this customer.'); END IF;
  END IF;
  IF nullif(trim(coalesce(p->>'booking_ref','')),'') IS NOT NULL THEN
    SELECT * INTO v_booking FROM bunn.bookings WHERE ref = upper(trim(p->>'booking_ref')) AND customer_id = v_customer;
    IF NOT FOUND THEN RETURN jsonb_build_object('status','reference_not_found','message','That booking reference does not belong to this customer.'); END IF;
  END IF;

  INSERT INTO bunn.support_tickets(ref, customer_id, conversation_id, order_id, booking_id, reason, summary)
  VALUES ('BN-TCK-' || lpad(nextval('bunn.ticket_ref_seq')::text, 6, '0'), v_customer, nullif(p->>'conversation_id','')::uuid,
          v_order.id, v_booking.id, coalesce(nullif(p->>'reason',''),'other'), left(p->>'summary', 2000))
  RETURNING * INTO t;
  IF v_order.id IS NOT NULL THEN UPDATE bunn.orders SET review_ticket_id = t.id WHERE id = v_order.id; END IF;
  IF v_booking.id IS NOT NULL THEN UPDATE bunn.bookings SET review_ticket_id = t.id WHERE id = v_booking.id; END IF;

  SELECT coalesce(display_name,'(no name)') INTO v_name FROM bunn.customers WHERE id = v_customer;
  v_event := bunn.enqueue_email('staff_handoff:' || t.ref, 'staff_handoff', v_staff,
    '[Bunn handoff] ' || t.ref || ' — ' || t.reason,
    'A customer case needs human review.' || E'\n\nTicket: ' || t.ref || E'\nCustomer: ' || v_name ||
    E'\nOrder: ' || coalesce(v_order.ref,'-') || E'\nBooking: ' || coalesce(v_booking.ref,'-') ||
    E'\nReason: ' || t.reason || E'\n\nSummary:\n' || t.summary ||
    E'\n\nReturn to automation when done: run the "Bunn-Staff-Console" workflow with ticket_ref = ' || t.ref ||
    E'\n(or SQL: SELECT bunn.return_to_automation(''{"ticket_ref":"' || t.ref || '","staff_note":"..."}''::jsonb);)',
    t.ref, 'staff');

  RETURN jsonb_build_object('status','created','ticket_ref', t.ref, 'order_ref', v_order.ref, 'booking_ref', v_booking.ref,
                            'case_status','human_review', 'email_event_key', v_event, 'notify_group', t.ref,
                            'message','Staff notified. The linked order/booking is locked against automated changes until staff return it.');
END $$;

CREATE OR REPLACE FUNCTION bunn.return_to_automation(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE t bunn.support_tickets%ROWTYPE; v_chat text; v_channel text;
BEGIN
  UPDATE bunn.support_tickets SET status = 'resolved', staff_note = p->>'staff_note', resolved_at = now()
   WHERE ref = upper(trim(p->>'ticket_ref')) AND status = 'human_review' RETURNING * INTO t;
  IF t.id IS NULL THEN RETURN jsonb_build_object('status','not_found_or_already_resolved'); END IF;
  UPDATE bunn.orders SET review_ticket_id = NULL WHERE review_ticket_id = t.id;
  UPDATE bunn.bookings SET review_ticket_id = NULL WHERE review_ticket_id = t.id;
  SELECT c.chat_id, c.channel INTO v_chat, v_channel FROM bunn.conversations c
   WHERE c.customer_id = t.customer_id ORDER BY c.last_activity_at DESC LIMIT 1;
  RETURN jsonb_build_object('status','returned_to_automation','ticket_ref', t.ref, 'channel', v_channel, 'chat_id', v_chat,
                            'staff_note', t.staff_note);
END $$;

-- =====================================================================
-- FUNCTIONS — notification outbox
-- =====================================================================
-- Claims due notifications. A row stuck in 'sending' past the stale window is returned with
-- was_ambiguous = true: the dispatcher must check Gmail "Sent" for search_token before resending.
CREATE OR REPLACE FUNCTION bunn.claim_notifications(p jsonb) RETURNS SETOF jsonb LANGUAGE plpgsql AS $$
DECLARE v_stale int := coalesce(bunn.setting('notification_stale_seconds')::int, 300);
BEGIN
  RETURN QUERY
  WITH due AS (
    SELECT id, status AS prev_status FROM bunn.notification_outbox
     WHERE (nullif(p->>'event_key','') IS NULL OR event_key = p->>'event_key' OR group_key = p->>'event_key')
       AND ( (status IN ('pending','failed') AND next_attempt_at <= now())
          OR (status = 'sending' AND claimed_at < now() - make_interval(secs => v_stale)) )
     ORDER BY id
     LIMIT coalesce((p->>'limit')::int, 20)
     FOR UPDATE SKIP LOCKED
  ), upd AS (
    UPDATE bunn.notification_outbox o
       SET status = 'sending', claim_token = gen_random_uuid(), claimed_at = now(), attempts = o.attempts + 1
      FROM due WHERE o.id = due.id
    RETURNING o.*, due.prev_status
  )
  SELECT jsonb_build_object('id', id, 'event_key', event_key, 'kind', kind, 'recipient', recipient, 'subject', subject,
                            'body', body, 'search_token', search_token, 'claim_token', claim_token, 'attempts', attempts,
                            'was_ambiguous', prev_status = 'sending',
                            'simulate_failure', coalesce(bunn.setting('simulate_email_failure'),'false') = 'true',
                            'simulate_ambiguous', coalesce(bunn.setting('simulate_email_ambiguous'),'false') = 'true')
    FROM upd;
END $$;

CREATE OR REPLACE FUNCTION bunn.mark_notification(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE o bunn.notification_outbox%ROWTYPE;
BEGIN
  UPDATE bunn.notification_outbox SET
     status = CASE WHEN p->>'outcome' = 'sent' THEN 'sent'
                   WHEN attempts >= 6 THEN 'dead' ELSE 'failed' END,
     sent_at = CASE WHEN p->>'outcome' = 'sent' THEN now() ELSE sent_at END,
     provider_message_id = coalesce(p->>'provider_message_id', provider_message_id),
     last_error = CASE WHEN p->>'outcome' = 'sent' THEN NULL ELSE left(p->>'error', 1000) END,
     next_attempt_at = CASE WHEN p->>'outcome' = 'sent' THEN next_attempt_at ELSE now() + make_interval(mins => least(attempts * 2, 30)) END
   WHERE id = (p->>'id')::bigint AND claim_token = (p->>'claim_token')::uuid AND status = 'sending'
  RETURNING * INTO o;
  IF o.id IS NULL THEN RETURN jsonb_build_object('updated', false, 'reason', 'claim lost or already finalised'); END IF;
  RETURN jsonb_build_object('updated', true, 'event_key', o.event_key, 'status', o.status);
END $$;

-- Status of one event, or of a group (staff + optional customer email of one transaction).
-- Top-level email_sent/status describe the CUSTOMER email; staff_notified describes the staff email.
CREATE OR REPLACE FUNCTION bunn.notification_status(p jsonb) RETURNS jsonb LANGUAGE sql STABLE AS $$
  WITH rows AS (
    SELECT * FROM bunn.notification_outbox
     WHERE event_key = p->>'event_key' OR group_key = p->>'event_key'),
  one AS (
    SELECT jsonb_build_object('event_key', event_key, 'status', status, 'attempts', attempts, 'recipient', recipient,
                              'email_sent', status = 'sent', 'last_error', last_error, 'next_attempt', bunn.cairo_fmt(next_attempt_at)) AS j, audience
      FROM rows)
  SELECT coalesce((SELECT j FROM one WHERE audience = 'customer' LIMIT 1),
                  jsonb_build_object('status', 'not_requested', 'email_sent', false, 'note', 'Customer did not ask for an email confirmation.'))
         || jsonb_build_object('group', p->>'event_key',
                               'staff_notified', coalesce((SELECT (j->>'email_sent')::boolean FROM one WHERE audience = 'staff' LIMIT 1), false),
                               'staff_email_status', (SELECT j->>'status' FROM one WHERE audience = 'staff' LIMIT 1))
$$;

-- =====================================================================
-- FUNCTIONS — knowledge indexing (safe replacement)
-- =====================================================================
CREATE OR REPLACE FUNCTION bunn.kb_doc_states() RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT coalesce(jsonb_object_agg(page_id, jsonb_build_object('status', status, 'active_source_edited_at', active_source_edited_at,
                  'active_version_id', active_version_id)), '{}') FROM bunn.kb_documents
$$;

-- Step 1: register a new version in STAGING (not searchable). Skips unchanged or older content.
CREATE OR REPLACE FUNCTION bunn.kb_begin_version(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_page   text := p->>'page_id';
  v_edited timestamptz := (p->>'source_edited_at')::timestamptz;
  v_fp     text := encode(sha256(convert_to(coalesce(p->>'content_text',''), 'UTF8')), 'hex');
  d        bunn.kb_documents%ROWTYPE;
  v_active bunn.kb_versions%ROWTYPE;
  v_id     bigint;
  v_no     int;
BEGIN
  INSERT INTO bunn.kb_documents(page_id, title, source_url) VALUES (v_page, p->>'title', p->>'source_url')
  ON CONFLICT (page_id) DO UPDATE SET title = EXCLUDED.title, source_url = EXCLUDED.source_url, last_seen_at = now(),
                                      status = 'active', removed_at = NULL;
  SELECT * INTO d FROM bunn.kb_documents WHERE page_id = v_page FOR UPDATE;
  SELECT * INTO v_active FROM bunn.kb_versions WHERE id = d.active_version_id;

  IF v_active.id IS NOT NULL AND v_active.fingerprint = v_fp THEN
    RETURN jsonb_build_object('skip', true, 'reason', 'unchanged_fingerprint', 'active_version_no', v_active.version_no);
  END IF;
  IF d.active_source_edited_at IS NOT NULL AND v_edited < d.active_source_edited_at THEN
    RETURN jsonb_build_object('skip', true, 'reason', 'older_than_active', 'active_version_no', v_active.version_no);
  END IF;
  IF EXISTS (SELECT 1 FROM bunn.kb_versions WHERE page_id = v_page AND fingerprint = v_fp AND status = 'staging'
                AND created_at > now() - interval '10 minutes') THEN
    RETURN jsonb_build_object('skip', true, 'reason', 'same_content_already_staging');
  END IF;

  SELECT coalesce(max(version_no), 0) + 1 INTO v_no FROM bunn.kb_versions WHERE page_id = v_page;
  INSERT INTO bunn.kb_versions(page_id, version_no, fingerprint, source_edited_at, embedding_model)
  VALUES (v_page, v_no, v_fp, v_edited, coalesce(p->>'embedding_model', bunn.setting('embedding_model')))
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('skip', false, 'version_id', v_id, 'version_no', v_no, 'fingerprint', v_fp);
END $$;

-- Step 2: stage all chunks (+ machine-readable policy values) of the staging version
CREATE OR REPLACE FUNCTION bunn.kb_stage_chunks(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_ver bigint := (p->>'version_id')::bigint;
  v     bunn.kb_versions%ROWTYPE;
  n     int;
BEGIN
  SELECT * INTO v FROM bunn.kb_versions WHERE id = v_ver FOR UPDATE;
  IF v.id IS NULL THEN RAISE EXCEPTION 'version % not found', v_ver; END IF;
  IF v.status <> 'staging' THEN RAISE EXCEPTION 'version % is not staging (status %)', v_ver, v.status; END IF;
  DELETE FROM bunn.kb_chunks WHERE version_id = v_ver;           -- idempotent restage
  DELETE FROM bunn.kb_policy_values WHERE version_id = v_ver;
  INSERT INTO bunn.kb_chunks(version_id, page_id, page_title, source_url, chunk_no, section, clause_id, content, embedding)
  SELECT v_ver, v.page_id, d.title, d.source_url, (c->>'chunk_no')::int, c->>'section', nullif(c->>'clause_id',''), c->>'content',
         (c->>'embedding')::vector
    FROM jsonb_array_elements(p->'chunks') c, bunn.kb_documents d WHERE d.page_id = v.page_id;
  GET DIAGNOSTICS n = ROW_COUNT;
  INSERT INTO bunn.kb_policy_values(version_id, key, value, clause_id, section)
  SELECT v_ver, x->>'key', x->>'value', nullif(x->>'clause_id',''), x->>'section'
    FROM jsonb_array_elements(coalesce(p->'policies','[]'::jsonb)) x
  ON CONFLICT (version_id, key) DO UPDATE SET value = EXCLUDED.value, clause_id = EXCLUDED.clause_id;
  UPDATE bunn.kb_versions SET chunk_count = n WHERE id = v_ver;
  RETURN jsonb_build_object('staged', n, 'version_id', v_ver);
END $$;

-- Step 3: atomic switch. A version can only become active if it is newer than the active one.
CREATE OR REPLACE FUNCTION bunn.kb_activate_version(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_ver bigint := (p->>'version_id')::bigint;
  v     bunn.kb_versions%ROWTYPE;
  d     bunn.kb_documents%ROWTYPE;
BEGIN
  SELECT * INTO v FROM bunn.kb_versions WHERE id = v_ver;
  SELECT * INTO d FROM bunn.kb_documents WHERE page_id = v.page_id FOR UPDATE;   -- serialises overlapping jobs per page
  SELECT * INTO v FROM bunn.kb_versions WHERE id = v_ver FOR UPDATE;
  IF v.status <> 'staging' THEN RETURN jsonb_build_object('activated', false, 'reason', 'not_staging:' || v.status); END IF;
  IF v.chunk_count = 0 THEN
    UPDATE bunn.kb_versions SET status = 'failed', error = 'no chunks staged' WHERE id = v_ver;
    RETURN jsonb_build_object('activated', false, 'reason', 'no_chunks');
  END IF;
  IF d.active_source_edited_at IS NOT NULL AND v.source_edited_at < d.active_source_edited_at THEN
    UPDATE bunn.kb_versions SET status = 'superseded' WHERE id = v_ver;
    RETURN jsonb_build_object('activated', false, 'reason', 'newer_version_already_active');
  END IF;
  UPDATE bunn.kb_versions SET status = 'superseded' WHERE page_id = v.page_id AND status = 'active';
  UPDATE bunn.kb_versions SET status = 'active', activated_at = now() WHERE id = v_ver;
  UPDATE bunn.kb_documents SET active_version_id = v_ver, active_source_edited_at = v.source_edited_at, status = 'active'
   WHERE page_id = v.page_id;
  RETURN jsonb_build_object('activated', true, 'page_id', v.page_id, 'version_no', v.version_no, 'chunks', v.chunk_count,
                            'policies', (SELECT coalesce(jsonb_object_agg(key, value), '{}') FROM bunn.kb_policy_values WHERE version_id = v_ver));
END $$;

CREATE OR REPLACE FUNCTION bunn.kb_fail_version(p jsonb) RETURNS jsonb LANGUAGE sql AS $$
  UPDATE bunn.kb_versions SET status = 'failed', error = left(p->>'error', 1000)
   WHERE id = nullif(p->>'version_id','')::bigint AND status = 'staging'
  RETURNING jsonb_build_object('failed_version_id', id, 'previous_version_still_active', true)
$$;

-- Reconciliation: pages missing from Notion (archived / deleted / moved out) are excluded from search
CREATE OR REPLACE FUNCTION bunn.kb_reconcile(p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v_removed jsonb;
BEGIN
  IF jsonb_array_length(coalesce(p->'seen_page_ids','[]')) = 0 THEN
    RETURN jsonb_build_object('removed', '[]'::jsonb, 'note', 'empty Notion listing — reconciliation skipped for safety');
  END IF;
  WITH gone AS (
    UPDATE bunn.kb_documents SET status = 'removed', active_version_id = NULL, removed_at = now()
     WHERE status = 'active' AND NOT (page_id IN (SELECT jsonb_array_elements_text(p->'seen_page_ids')))
    RETURNING page_id, title)
  SELECT coalesce(jsonb_agg(jsonb_build_object('page_id', page_id, 'title', title)), '[]') INTO v_removed FROM gone;
  UPDATE bunn.kb_documents SET last_seen_at = now() WHERE page_id IN (SELECT jsonb_array_elements_text(p->'seen_page_ids'));
  RETURN jsonb_build_object('removed', v_removed);
END $$;

-- Retrieval. >>> THE ACTIVE-VERSION FILTER IS APPLIED HERE <<<
-- Only chunks whose version_id equals kb_documents.active_version_id of a page with status 'active' can be returned.
CREATE OR REPLACE FUNCTION bunn.kb_search(p jsonb) RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object('results', coalesce(jsonb_agg(r ORDER BY r->>'distance'), '[]'))
    FROM (
      SELECT jsonb_build_object('guide', c.page_title, 'section', c.section, 'clause_id', c.clause_id, 'text', c.content,
                                'source_url', c.source_url, 'version_no', v.version_no, 'version_id', v.id,
                                'distance', round((c.embedding <=> (p->>'embedding')::vector)::numeric, 4)) AS r
        FROM bunn.kb_chunks c
        JOIN bunn.kb_documents d ON d.active_version_id = c.version_id AND d.status = 'active'   -- active-version filter
        JOIN bunn.kb_versions v ON v.id = c.version_id AND v.embedding_model = coalesce(p->>'embedding_model', bunn.setting('embedding_model'))
       ORDER BY c.embedding <=> (p->>'embedding')::vector
       LIMIT least(coalesce((p->>'top_k')::int, 5), 10)) x
$$;
