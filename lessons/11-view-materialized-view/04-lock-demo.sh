#!/usr/bin/env bash
# Ders 11 — 4. REFRESH kilitleri: kim kimi bekletir?
# Kullanım: PGHOST=localhost PGUSER=postgres PGDATABASE=dersler ./04-lock-demo.sh
set -u
export PGDATABASE=${PGDATABASE:-dersler}
P="psql -X -q -v ON_ERROR_STOP=0"
MV=ders11.mv_customer_totals

locks() {
  $P -c "SELECT a.application_name AS oturum, l.mode, l.granted, a.wait_event_type AS bekleme, pg_blocking_pids(a.pid) AS bekletenler
         FROM pg_locks l JOIN pg_stat_activity a USING (pid)
         WHERE l.relation = '$MV'::regclass ORDER BY a.application_name;"
}

echo "=== Senaryo 1: normal REFRESH sürerken dashboard okuması"
PGAPPNAME=refresh $P -c "BEGIN; REFRESH MATERIALIZED VIEW $MV; SELECT pg_sleep(3); COMMIT;" &
sleep 1
locks
PGAPPNAME=dashboard $P -c "SET lock_timeout = '1s'" -c "SELECT count(*) FROM $MV;"
wait

echo "=== Senaryo 2: REFRESH CONCURRENTLY sürerken dashboard okuması"
PGAPPNAME=refresh $P -c "BEGIN; REFRESH MATERIALIZED VIEW CONCURRENTLY $MV; SELECT pg_sleep(3); COMMIT;" &
sleep 1.5
locks
PGAPPNAME=dashboard $P -c "SET lock_timeout = '1s'" -c "SELECT count(*) AS okunan FROM $MV;"
echo "--- ikinci bir CONCURRENTLY refresh (ör. ikinci pod'un scheduler'ı)"
PGAPPNAME=refresh2 $P -c "SET lock_timeout = '1s'" -c "REFRESH MATERIALIZED VIEW CONCURRENTLY $MV;"
wait

echo "=== Senaryo 3: uzun rapor + normal REFRESH = kuyruk (prod kesintisi)"
PGAPPNAME=uzun_rapor $P -c "BEGIN; SELECT count(*) FROM $MV; SELECT pg_sleep(4); COMMIT;" > /dev/null &
sleep 0.5
PGAPPNAME=refresh $P -c "REFRESH MATERIALIZED VIEW $MV;" &
sleep 0.5
locks
echo "--- refresh henüz çalışmıyor, sadece bekliyor; yine de yeni okuma:"
PGAPPNAME=dashboard $P -c "SET lock_timeout = '1s'" -c "SELECT count(*) FROM $MV;"
wait
echo "=== Senaryo 3b: aynı durum, refresh lock_timeout ile"
PGAPPNAME=uzun_rapor $P -c "BEGIN; SELECT count(*) FROM $MV; SELECT pg_sleep(3); COMMIT;" > /dev/null &
sleep 0.5
PGAPPNAME=refresh $P -c "SET lock_timeout = '500ms'" -c "REFRESH MATERIALIZED VIEW $MV;"
PGAPPNAME=dashboard $P -c "SET lock_timeout = '1s'" -c "SELECT count(*) AS okunan FROM $MV;"
wait
