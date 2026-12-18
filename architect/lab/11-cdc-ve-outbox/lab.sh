#!/usr/bin/env bash
q() { psql -X -q -P footer=off "$@"; }
G=$(mktemp -d); trap 'rm -rf -- "${G:?}"' EXIT
echo "== 1. Outbox: iş verisi ve event aynı transaction'da"
q <<'S'
CREATE TABLE outbox (
  id uuid PRIMARY KEY DEFAULT lab.uuid7(), aggregate_type text NOT NULL, aggregate_id text NOT NULL,
  type text NOT NULL, payload jsonb NOT NULL, created_at timestamptz NOT NULL DEFAULT now());
CREATE PUBLICATION cdc FOR TABLE outbox WITH (publish = 'insert');
SELECT slot_name, lsn FROM pg_create_logical_replication_slot('debezium_gibi', 'test_decoding');
BEGIN; UPDATE orders SET status = 'PAID' WHERE id = 1; INSERT INTO outbox (aggregate_type, aggregate_id, type, payload) VALUES ('order', '1', 'OrderPaid', '{"orderId": 1}'); COMMIT;
BEGIN; INSERT INTO outbox (aggregate_type, aggregate_id, type, payload) VALUES ('order', '2', 'OrderPaid', '{"orderId": 2}'); ROLLBACK;
\echo '-- Slot sadece commit olanı görür'
SELECT left(data, 150) AS data FROM pg_logical_slot_get_changes('debezium_gibi', NULL, NULL) WHERE data LIKE '%outbox%';
\echo '-- INSERT + DELETE: tablo boş kalır, event WAL''dan yine okunur'
BEGIN; WITH i AS (INSERT INTO outbox (aggregate_type, aggregate_id, type, payload) VALUES ('order', '3', 'OrderPaid', '{"orderId": 3}') RETURNING id) SELECT 1 FROM i; DELETE FROM outbox WHERE aggregate_id = '3'; COMMIT;
SELECT count(*) FILTER (WHERE data LIKE '%INSERT%') AS insert_event, (SELECT count(*) FROM outbox WHERE aggregate_id = '3') AS tablodaki FROM pg_logical_slot_get_changes('debezium_gibi', NULL, NULL) WHERE data LIKE '%outbox%';
S
echo "== 2. Polling tuzağı: 'id > son_okunan' commit sırasını bilmez"
q -c "CREATE TABLE ob2 (id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, e text)"
psql -X -q -c "BEGIN" -c "INSERT INTO ob2 (e) VALUES ('yavaş transaction')" -c "SELECT pg_sleep(1.5)" -c "COMMIT" >/dev/null & sleep 0.5
q -c "INSERT INTO ob2 (e) VALUES ('hızlı transaction')"
SON=$(psql -XAtq -c "SELECT max(id) FROM ob2"); echo "relay 1. tur: $(psql -XAtq -c "SELECT string_agg(id || ':' || e, ', ') FROM ob2"), son_okunan = $SON"
wait
echo "relay 2. tur (id > $SON): '$(psql -XAtq -c "SELECT string_agg(e, ', ') FROM ob2 WHERE id > $SON")'  → yavaş transaction'ın event'i KAYIP"
echo "== 3. Okunmayan slot diski doldurur"
q -c "CREATE TABLE yuk (a int, b text)"
q -c "SELECT slot_name, active, pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn)) AS tutulan_wal, wal_status FROM pg_replication_slots"
q -c "INSERT INTO yuk SELECT g, repeat('x', 200) FROM generate_series(1, 1500000) g" -c "CHECKPOINT"
q -c "SELECT slot_name, active, pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn)) AS tutulan_wal, wal_status FROM pg_replication_slots"
echo "-- max_slot_wal_keep_size = 100MB: disk kurtulur, slot ölür → yeniden snapshot gerekir"
q -c "ALTER SYSTEM SET max_slot_wal_keep_size = '100MB'" -c "SELECT pg_reload_conf()" >/dev/null; sleep 1
q -c "SELECT pg_switch_wal()" -c "CHECKPOINT" >/dev/null; q -c "INSERT INTO yuk SELECT g, repeat('x', 200) FROM generate_series(1, 300000) g" -c "CHECKPOINT"; sleep 1
q -c "SELECT slot_name, wal_status, restart_lsn IS NULL AS restart_lsn_yok FROM pg_replication_slots"
q -c "SELECT pg_drop_replication_slot('debezium_gibi')" -c "ALTER SYSTEM RESET max_slot_wal_keep_size" -c "SELECT pg_reload_conf()" >/dev/null
echo "== 4. REPLICA IDENTITY: UPDATE event'inde eski değer var mı, WAL ne kadar?"
q <<'S'
CREATE TABLE ri (id int PRIMARY KEY, durum text, aciklama text);
INSERT INTO ri SELECT g, 'A', repeat('x', 500) FROM generate_series(1, 20000) g;
SELECT slot_name FROM pg_create_logical_replication_slot('ri', 'test_decoding');
SELECT * FROM yaz('ısınma',  'UPDATE ri SET durum = ''A''') \g /dev/null
VACUUM ri;
SELECT * FROM yaz('DEFAULT', 'UPDATE ri SET durum = ''B''');
VACUUM ri;
ALTER TABLE ri REPLICA IDENTITY FULL;
SELECT * FROM yaz('FULL',    'UPDATE ri SET durum = ''C''');
CREATE TEMP TABLE d AS SELECT data FROM pg_logical_slot_get_changes('ri', NULL, NULL) WHERE data LIKE '%UPDATE: id[integer]:1 %' OR data LIKE '%old-key: id[integer]:1 %';
SELECT CASE WHEN data LIKE '%old-key%' THEN 'FULL' ELSE 'DEFAULT' END AS identity, left(regexp_replace(data, 'x{5,}', 'xxx…', 'g'), 170) AS event FROM d OFFSET 1;
SELECT pg_drop_replication_slot('ri') \g /dev/null
DROP TABLE ri, yuk, ob2, outbox; DROP PUBLICATION cdc;
S
