#!/usr/bin/env bash
# İki oturumlu demo. Bağlantı: PGHOST/PGUSER/PGPASSWORD/PGDATABASE (varsayılan: lokal ders veritabanı)
export PGHOST=${PGHOST:-localhost} PGUSER=${PGUSER:-postgres} PGDATABASE=${PGDATABASE:-dersler} PGPASSWORD=${PGPASSWORD:-postgres}
export PGOPTIONS='-c search_path=ders06,public'
q() { psql -X -c "$1"; }

echo '=== 1) Normal REINDEX: BAŞKA index kullanan SELECT bile bekler'
psql -X -q -c "BEGIN" -c "REINDEX INDEX orders_updated_idx" -c "SELECT pg_sleep(3)" -c "ROLLBACK" >/dev/null &
sleep 1
q "SELECT l.relation::regclass, l.mode FROM pg_locks l JOIN pg_class c ON c.oid = l.relation
   WHERE l.granted AND c.relnamespace = 'ders06'::regnamespace AND l.mode IN ('ShareLock','AccessExclusiveLock')"
echo '-- SELECT ... WHERE id = 500000 (orders_pkey ile), lock_timeout = 500ms'
psql -X -q -c "SET lock_timeout='500ms'" -c "SELECT total FROM orders WHERE id = 500000"
wait

echo '=== 2) Normal CREATE INDEX: SELECT geçer, INSERT bekler'
psql -X -q -c "BEGIN" -c "CREATE INDEX tmp_idx ON orders (total)" -c "SELECT pg_sleep(3)" -c "ROLLBACK" >/dev/null &
sleep 1.5
psql -X -q -c "SET lock_timeout='500ms'" -c "SELECT total FROM orders WHERE id = 500000" \
  -c "INSERT INTO orders (customer_id,status,total,created_at,updated_at) VALUES (1,'NEW',1,now(),now())"
wait

echo '=== 3) CONCURRENTLY, BAŞKA tabloyu okuyan eski bir transaction yüzünden bekler'
q "CREATE TABLE IF NOT EXISTS baska_tablo (x int)"
PGAPPNAME=gece-raporu psql -X -q -c "BEGIN ISOLATION LEVEL REPEATABLE READ" -c "SELECT count(*) FROM baska_tablo" \
  -c "SELECT pg_sleep(8)" -c "COMMIT" >/dev/null &
sleep 1
PGAPPNAME=index-kurulumu psql -X -c "SET statement_timeout='4s'" -c "CREATE INDEX CONCURRENTLY orders_total_idx ON orders (total)" &
CIC=$!
sleep 2.5
q "SELECT p.phase, p.lockers_total, p.lockers_done, w.application_name AS bekleyen, b.application_name AS bekleten,
          (now() - b.xact_start)::interval(0) AS yasi
   FROM pg_stat_progress_create_index p JOIN pg_stat_activity w ON w.pid = p.pid
   LEFT JOIN pg_stat_activity b ON b.pid = p.current_locker_pid"
echo '-- bu sırada yazma serbest mi? (lock_timeout = 500ms)'
psql -X -c "SET lock_timeout='500ms'" -c "INSERT INTO orders (customer_id,status,total,created_at,updated_at) VALUES (1,'NEW',1,now(),now())"
wait $CIC
echo '=== 4) lock_timeout da CONCURRENTLY beklemesini keser'
psql -X -c "SET lock_timeout='1s'" -c "CREATE INDEX CONCURRENTLY orders_status_tmp ON orders (status)"
wait
q "SELECT indexrelid::regclass AS index, indisready, indisvalid FROM pg_index WHERE NOT indisvalid"
