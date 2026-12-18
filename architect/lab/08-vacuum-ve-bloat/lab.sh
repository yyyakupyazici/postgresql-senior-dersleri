#!/usr/bin/env bash
q() { psql -X -q -P footer=off "$@"; }
G=$(mktemp -d); trap 'rm -rf -- "${G:?}"' EXIT
echo "== 1. 1.000 satırlık kuyruk tablosu, 200.000 güncelleme: açık kalan transaction'ın etkisi"
printf '\\set i random(1, 1000)\nUPDATE kuyruk SET durum = durum + 1 WHERE id = :i;\n' > $G/u.sql
for mod in "temiz" "uzun transaction açık"; do
  q -c "DROP TABLE IF EXISTS kuyruk" 2>/dev/null
  q -c "CREATE TABLE kuyruk (id int PRIMARY KEY, durum int, veri text) WITH (autovacuum_enabled = off)" \
    -c "INSERT INTO kuyruk SELECT g, 0, repeat('x', 100) FROM generate_series(1, 1000) g" -c "VACUUM ANALYZE kuyruk"
  if [ "$mod" != temiz ]; then
    PGAPPNAME=unutulan psql -X -q -c "BEGIN ISOLATION LEVEL REPEATABLE READ" -c "SELECT 1 FROM tenant LIMIT 1" -c "SELECT pg_sleep(600)" >/dev/null 2>&1 &
    sleep 1
  fi
  # 10 tur: 20.000 güncelleme + VACUUM (autovacuum'un yaptığı iş, tekrarlanabilir hâli)
  for i in 1 2 3 4 5 6 7 8 9 10; do pgbench -n -c 8 -j 2 -t 2500 -f $G/u.sql >/dev/null 2>&1; q -c "VACUUM kuyruk"; done
  q -c "SELECT '$mod' AS senaryo, pg_size_pretty(pg_table_size('kuyruk')) AS heap, (SELECT dead_tuple_count FROM pgstattuple('kuyruk')) AS olu_satir"
  q -c "SELECT * FROM olc('SELECT count(*)', 'SELECT count(*) FROM kuyruk')"
done
echo "-- Suçluyu bulan sorgu"
q -c "SELECT application_name, state, age(backend_xmin) AS geride_kalan_xid, (now() - xact_start)::interval(0) AS yas FROM pg_stat_activity WHERE backend_xmin IS NOT NULL AND pid <> pg_backend_pid() ORDER BY age(backend_xmin) DESC LIMIT 3"
q -c "SELECT count(pg_terminate_backend(pid)) AS sonlandirilan FROM pg_stat_activity WHERE application_name = 'unutulan'"; wait
q -c "VACUUM kuyruk" -c "SELECT (SELECT dead_tuple_count FROM pgstattuple('kuyruk')) AS vacuum_sonrasi_olu, pg_size_pretty(pg_table_size('kuyruk')) AS heap"

echo "== 2. Autovacuum ne zaman tetiklenir? eşik = 50 + 0,2 x satır"
q -c "SELECT s.relname, c.reltuples::bigint AS satir, (50 + 0.2 * c.reltuples)::bigint AS varsayilan_esik, (1000 + 0.01 * c.reltuples)::bigint AS onerilen_esik FROM pg_stat_user_tables s JOIN pg_class c ON c.oid = s.relid WHERE s.relname IN ('orders','order_item','customer') ORDER BY 2 DESC"
q -c "ALTER TABLE orders SET (autovacuum_vacuum_scale_factor = 0.01, autovacuum_vacuum_threshold = 1000)"

echo "== 3. Wraparound göstergesi"
q -c "SELECT datname, age(datfrozenxid) AS xid_yasi, round(100.0 * age(datfrozenxid) / 2147483647, 2) AS yuzde, current_setting('autovacuum_freeze_max_age') AS zorunlu_vacuum FROM pg_database ORDER BY 2 DESC LIMIT 3"

echo "== 4. Toplu silme: tek parça ve 10.000'lik partiler (200.000 satır)"
q -c "CREATE TABLE sil AS SELECT g AS id, repeat('x', 100) d FROM generate_series(1, 400000) g" -c "CREATE INDEX ON sil (id)"
q <<'S'
CREATE PROCEDURE parti_sil(sinir int, boy int) LANGUAGE plpgsql AS $$
DECLARE n int; t timestamptz; enuzun interval := '0'; tur int := 0;
BEGIN
  LOOP
    t := clock_timestamp();
    DELETE FROM sil WHERE ctid = ANY (ARRAY(SELECT ctid FROM sil WHERE id <= sinir LIMIT boy FOR UPDATE SKIP LOCKED));
    GET DIAGNOSTICS n = ROW_COUNT; COMMIT;
    EXIT WHEN n = 0; tur := tur + 1; enuzun := greatest(enuzun, clock_timestamp() - t);
  END LOOP;
  RAISE NOTICE '% parti, en uzun transaction: % ms', tur, round(extract(epoch FROM enuzun) * 1000);
END $$;
SELECT * FROM yaz('tek DELETE', 'DELETE FROM sil WHERE id <= 200000');
CALL parti_sil(400000, 10000);
S
q -c "DROP TABLE kuyruk, sil" -c "DROP PROCEDURE parti_sil"
