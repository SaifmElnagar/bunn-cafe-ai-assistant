-- =====================================================================
-- Bunn — REAL concurrency test for the last seat (two database sessions)
-- Uses the dblink extension (bundled with standard PostgreSQL images).
-- WARNING: commits data and finishes with bunn.demo_reset(). Run it before your Telegram tests,
-- then re-run bunn.demo_link_tester(...).
--
-- Run:  psql -v ON_ERROR_STOP=1 -v conn="dbname=bunn user=bunn password=YOUR_PASSWORD host=localhost" -f tests_race.sql
-- (inside the Postgres container a socket connection works: -v conn="dbname=bunn user=bunn")
-- =====================================================================
\set QUIET on
CREATE EXTENSION IF NOT EXISTS dblink;
SELECT bunn.demo_reset();
SELECT bunn.demo_link_tester('{"telegram_user_id":"111","email":"tester@example.com","name":"Tester"}');

CREATE TEMP TABLE race AS SELECT
  bunn.save_booking_proposal(jsonb_build_object('customer_id', (SELECT customer_id FROM bunn.customer_identities WHERE external_user_id='111'),
                             'turn_id', 1, 'slot_id', 'SES-HB-ZAM-A')) AS pa,
  bunn.save_booking_proposal(jsonb_build_object('customer_id', (SELECT customer_id FROM bunn.customer_identities WHERE external_user_id='900000002'),
                             'turn_id', 1, 'slot_id', 'SES-HB-ZAM-A')) AS pl;
-- proposals must be committed so the other sessions can see them (psql autocommit does that)

SELECT dblink_connect('c1', :'conn');
SELECT dblink_connect('c2', :'conn');

-- Session 1 starts a transaction and confirms the tester's proposal, holding the slot row lock
SELECT dblink_exec('c1', 'BEGIN');
SELECT dblink_send_query('c1', format($q$SELECT bunn.confirm_booking(%L::jsonb)::text$q$,
       jsonb_build_object('customer_id', (SELECT customer_id FROM bunn.customer_identities WHERE external_user_id='111'),
                          'proposal_ref', pa->>'proposal_ref', 'revision', 1, 'turn_id', 2, 'confirm_signal', true))) FROM race;
SELECT pg_sleep(0.5);
CREATE TEMP TABLE r1 AS SELECT * FROM dblink_get_result('c1') AS t(res text);
SELECT dblink_get_result('c1');   -- drain

-- Session 2 confirms Laila's proposal concurrently: it BLOCKS on the slot lock until session 1 commits
SELECT dblink_send_query('c2', format($q$SELECT bunn.confirm_booking(%L::jsonb)::text$q$,
       jsonb_build_object('customer_id', (SELECT customer_id FROM bunn.customer_identities WHERE external_user_id='900000002'),
                          'proposal_ref', pl->>'proposal_ref', 'revision', 1, 'turn_id', 2, 'confirm_signal', true))) FROM race;
SELECT pg_sleep(1);
SELECT CASE WHEN dblink_is_busy('c2') = 1 THEN 'PASS: session 2 is waiting for the slot lock'
            ELSE 'FAILED: session 2 did not block' END AS lock_check;
SELECT dblink_exec('c1', 'COMMIT');
CREATE TEMP TABLE r2 AS SELECT * FROM dblink_get_result('c2') AS t(res text);
SELECT dblink_disconnect('c1'); SELECT dblink_disconnect('c2');

SELECT CASE WHEN (SELECT res::jsonb->>'status' FROM r1) = 'confirmed' THEN 'PASS: first transaction got the last seat'
            ELSE 'FAILED: ' || (SELECT res FROM r1) END;
SELECT CASE WHEN (SELECT res::jsonb->>'status' FROM r2) = 'slot_full'
             AND (SELECT res::jsonb->'alternatives'->0->>'slot_id' FROM r2) IS NOT NULL
            THEN 'PASS: second customer refused, nearest alternative ' || (SELECT res::jsonb->'alternatives'->0->>'slot_id' FROM r2)
            ELSE 'FAILED: ' || (SELECT res FROM r2) END;
SELECT CASE WHEN seats_taken = capacity AND (SELECT count(*) FROM bunn.bookings WHERE slot_id = 'SES-HB-ZAM-A' AND ref LIKE 'BN-BKG-0%') = 1
            THEN 'PASS: exactly one new reservation, capacity respected' ELSE 'FAILED: overbooked' END
  FROM bunn.training_slots WHERE id = 'SES-HB-ZAM-A';

SELECT bunn.demo_reset();
