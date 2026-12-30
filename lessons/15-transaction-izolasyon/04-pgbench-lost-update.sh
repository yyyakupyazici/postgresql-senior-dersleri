#!/usr/bin/env bash
# Ders 15 — 8 eşzamanlı istemci, her biri 500 kez "stok sayacı +1". Beklenen son değer: 4000.
# Kullanım: PSQL_CONN="-h localhost -U postgres" ./04-pgbench-lost-update.sh
set -euo pipefail
CONN=${PSQL_CONN:-"-h localhost -U postgres"}
DB=${DB:-dersler}
DIR=$(mktemp -d)

cat > "$DIR/rc_rmw.sql" <<'SQL'
BEGIN;
SELECT value FROM ders15.counters WHERE name = 'stok-urun-42' \gset
UPDATE ders15.counters SET value = :value + 1 WHERE name = 'stok-urun-42';
COMMIT;
SQL
cat > "$DIR/for_update.sql" <<'SQL'
BEGIN;
SELECT value FROM ders15.counters WHERE name = 'stok-urun-42' FOR UPDATE \gset
UPDATE ders15.counters SET value = :value + 1 WHERE name = 'stok-urun-42';
COMMIT;
SQL
cat > "$DIR/atomic.sql" <<'SQL'
UPDATE ders15.counters SET value = value + 1 WHERE name = 'stok-urun-42';
SQL
cat > "$DIR/rr_rmw.sql" <<'SQL'
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT value FROM ders15.counters WHERE name = 'stok-urun-42' \gset
UPDATE ders15.counters SET value = :value + 1 WHERE name = 'stok-urun-42';
COMMIT;
SQL
cp "$DIR/rr_rmw.sql" "$DIR/ser_rmw.sql"; sed -i 's/REPEATABLE READ/SERIALIZABLE/' "$DIR/ser_rmw.sql"

run() {  # $1 = senaryo, $2.. = ek pgbench argümanları
  psql $CONN -d "$DB" -qc "UPDATE ders15.counters SET value = 0"
  echo "=== $1 ==="
  pgbench $CONN -n -c 8 -j 4 -t 500 "${@:2}" -f "$DIR/$1.sql" "$DB" 2>&1 \
    | grep -E "processed|failed|retried|retries|tps = " | sed 's/^/  /'
  psql $CONN -d "$DB" -Atc "SELECT '  son değer: ' || value || ' (beklenen 4000)' FROM ders15.counters"
}
run rc_rmw
run for_update
run atomic
run rr_rmw   --max-tries=1
run rr_rmw   --max-tries=1000
run ser_rmw  --max-tries=1000
rm -rf "$DIR"
