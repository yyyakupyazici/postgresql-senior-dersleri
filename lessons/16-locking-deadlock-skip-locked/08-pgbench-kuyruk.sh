#!/usr/bin/env bash
# Ders 16 / 08: 8 worker aynı kuyruktan iş çekiyor. FOR UPDATE vs FOR UPDATE SKIP LOCKED.
# Kullanım: PSQL_CONN="-h localhost -U postgres" ./08-pgbench-kuyruk.sh   (07-skip-locked.sql'den sonra)
set -euo pipefail
cd "$(dirname "$0")"
CONN=${PSQL_CONN:-"-U postgres"}
DB=${DB:-dersler}
q() { psql $CONN -d "$DB" -Atqc "$1"; }

q "CREATE TABLE IF NOT EXISTS ders16.claim_log (job_id bigint, worker int, at timestamptz DEFAULT now())"
for v in for-update skip-locked; do
  q "TRUNCATE ders16.claim_log"
  q "UPDATE ders16.jobs SET status = 'pending', locked_by = NULL, done_at = NULL WHERE id > 180000"
  q "VACUUM ANALYZE ders16.jobs"
  echo "=== claim-$v.sql (8 worker, 10 sn, her iş 10 ms) ==="
  pgbench $CONN -n -c 8 -j 4 -T 10 -f pgbench/claim-$v.sql "$DB" 2>/dev/null \
    | grep -E "transactions actually processed|^tps|latency average"
  q "SELECT 'islenen is: ' || count(*) || ', tekrar islenen: ' || (count(*) - count(DISTINCT job_id))
            || ', worker basina min/max: ' || min(n) || '/' || max(n)
     FROM ders16.claim_log, LATERAL (SELECT count(*) n FROM ders16.claim_log c2 WHERE c2.worker = claim_log.worker) x"
  echo
done
