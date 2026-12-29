#!/usr/bin/env bash
# Ders 14 — 3. bölüm: DETACH vs DETACH CONCURRENTLY, lock kuyruğu ve "detach pending"
# Kullanım: PSQL="psql -h localhost -U postgres -d dersler" ./03-detach-concurrently.sh
set -u
PSQL=${PSQL:-"psql -h localhost -U postgres -d dersler"}
export PGTZ=UTC
Q="$PSQL -X -q -v ON_ERROR_STOP=0"

snapshot() {
  $Q -c "SELECT pid, left(query, 60) AS query, wait_event_type AS wtype, wait_event,
                pg_blocking_pids(pid) AS blocked_by, round(extract(epoch FROM now() - query_start)::numeric, 1) AS sn
         FROM pg_stat_activity
         WHERE datname = current_database() AND pid <> pg_backend_pid() AND query LIKE '%events%'
         ORDER BY query_start;"
}

run_case() {   # $1 = DETACH komutu
  echo "=================== $1"
  # A: 6 sn süren uzun okuma (rapor sorgusu gibi): parent'ta AccessShareLock tutar
  $Q -c "BEGIN; SELECT count(*) FROM ders14.events WHERE customer_id = 42; SELECT pg_sleep(6); COMMIT;" >/dev/null &
  sleep 1
  # B: DETACH
  ( start=$(date +%s.%N); $Q -c "$1" ; echo "B (detach) bitti: $(echo "$(date +%s.%N) - $start" | bc) sn" ) &
  sleep 1
  # C: sıradan, hızlı bir uygulama sorgusu (normalde ~1 ms)
  ( start=$(date +%s.%N); $Q -c "SELECT count(*) FROM ders14.events WHERE created_at >= '2026-12-01' AND created_at < '2026-12-01 00:10'" >/dev/null;
    echo "C (uygulama sorgusu) bitti: $(echo "$(date +%s.%N) - $start" | bc) sn" ) &
  sleep 1
  snapshot
  wait
}

# Hazırlık: Ocak 2026 partition'ı bağlı olsun
$Q -c "ALTER TABLE ders14.events ATTACH PARTITION ders14.events_2026_01 FOR VALUES FROM ('2026-01-01 00:00+00') TO ('2026-02-01 00:00+00')" 2>/dev/null

run_case "ALTER TABLE ders14.events DETACH PARTITION ders14.events_2026_01"
$Q -c "ALTER TABLE ders14.events ATTACH PARTITION ders14.events_2026_01 FOR VALUES FROM ('2026-01-01 00:00+00') TO ('2026-02-01 00:00+00')"

run_case "ALTER TABLE ders14.events DETACH PARTITION ders14.events_2026_01 CONCURRENTLY"

echo "=================== CONCURRENTLY sonrası: ayrılan tabloya otomatik eklenen CHECK"
$Q -c "SELECT conname, pg_get_constraintdef(oid) FROM pg_constraint WHERE conrelid = 'ders14.events_2026_01'::regclass AND contype = 'c'"
start=$(date +%s.%N)
$Q -c "ALTER TABLE ders14.events ATTACH PARTITION ders14.events_2026_01 FOR VALUES FROM ('2026-01-01 00:00+00') TO ('2026-02-01 00:00+00')"
echo "Yeniden ATTACH: $(echo "$(date +%s.%N) - $start" | bc) sn (tarama yok, CHECK sayesinde)"

echo "=================== Yarıda kalan DETACH CONCURRENTLY -> detach pending -> FINALIZE"
$Q -c "BEGIN; SELECT count(*) FROM ders14.events WHERE customer_id = 42; SELECT pg_sleep(5); COMMIT;" >/dev/null &
sleep 1
PGOPTIONS="-c statement_timeout=2s" $Q -c "ALTER TABLE ders14.events DETACH PARTITION ders14.events_2026_01 CONCURRENTLY"
$Q -c "SELECT inhrelid::regclass AS partition, inhdetachpending FROM pg_inherits WHERE inhrelid = 'ders14.events_2026_01'::regclass"
$Q -c "SELECT count(*) AS ocak_satirlari_gorunuyor_mu FROM ders14.events WHERE created_at < '2026-02-01'"
$Q -c "INSERT INTO ders14.events VALUES (-1, '2026-01-05 00:00+00', 1, 'x', 'y')"
PGOPTIONS="-c statement_timeout=1s" $Q -c "ALTER TABLE ders14.events DETACH PARTITION ders14.events_2026_03 CONCURRENTLY"
wait
$Q -c "ALTER TABLE ders14.events DETACH PARTITION ders14.events_2026_01 FINALIZE"
$Q -c "SELECT count(*) AS bagli_partition FROM pg_inherits WHERE inhparent = 'ders14.events'::regclass"

# Sonraki bölümler için geri bağla
$Q -c "ALTER TABLE ders14.events ATTACH PARTITION ders14.events_2026_01 FOR VALUES FROM ('2026-01-01 00:00+00') TO ('2026-02-01 00:00+00')"
$Q -c "ALTER TABLE ders14.events_2026_01 DROP CONSTRAINT IF EXISTS events_2026_01_created_at_check"
