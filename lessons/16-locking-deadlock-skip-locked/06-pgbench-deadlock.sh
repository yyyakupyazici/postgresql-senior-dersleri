#!/usr/bin/env bash
# Ders 16 / 06: 8 istemci, 20 "sıcak" hesap arasında rastgele transfer.
# Naive (from -> to sırası) vs sıralı kilit (ORDER BY id FOR NO KEY UPDATE).
# Kullanım: PSQL_CONN="-h localhost -U postgres" ./06-pgbench-deadlock.sh
set -euo pipefail
cd "$(dirname "$0")"
CONN=${PSQL_CONN:-"-U postgres"}
DB=${DB:-dersler}
dl() { psql $CONN -d "$DB" -Atc "SELECT deadlocks FROM pg_stat_database WHERE datname = current_database()"; }

for v in naive ordered; do
  before=$(dl)
  echo "=== transfer-$v.sql (8 istemci, 15 sn, --max-tries=1) ==="
  pgbench $CONN -n -c 8 -j 4 -T 15 --max-tries=1 --failures-detailed -f pgbench/transfer-$v.sql "$DB" 2>/dev/null \
    | grep -E "transactions actually processed|failed transactions|deadlock failures|^tps|latency average"
  sleep 1
  echo "pg_stat_database.deadlocks artışı: $(( $(dl) - before ))"
  echo
done
# Toplam bakiye korunmuş olmalı (20 * 10000 = 200000, deadlock'ta rollback olur, para kaybolmaz):
psql $CONN -d "$DB" -Atc "SELECT 'toplam bakiye (1..20): ' || sum(balance) FROM ders16.accounts WHERE id <= 20"
