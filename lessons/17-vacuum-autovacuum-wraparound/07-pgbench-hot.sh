#!/usr/bin/env bash
# Ders 17 — Bölüm 6b: gerçekçi yük altında HOT oranı: fillfactor 100 vs 85
# Kullanım: PSQL_CONN="-h localhost -U postgres" ./07-pgbench-hot.sh
set -euo pipefail
CONN=${PSQL_CONN:-"-h localhost -U postgres"}
DB=${DB:-dersler}
DUR=${DUR:-20}
TMP=$(mktemp -d)

psql $CONN -d $DB -q <<'SQL'
SET search_path = ders17;
DROP TABLE IF EXISTS wallet_ff100, wallet_ff85;
CREATE TABLE wallet_ff100 (id int PRIMARY KEY, user_id int NOT NULL, balance numeric NOT NULL, updated_at timestamptz NOT NULL);
CREATE TABLE wallet_ff85 (LIKE wallet_ff100 INCLUDING ALL) WITH (fillfactor = 85);
INSERT INTO wallet_ff100 SELECT g, g, 100, now() FROM generate_series(1, 200000) g;
INSERT INTO wallet_ff85  SELECT g, g, 100, now() FROM generate_series(1, 200000) g;
CREATE INDEX ON wallet_ff100 (user_id);
CREATE INDEX ON wallet_ff85  (user_id);
VACUUM ANALYZE wallet_ff100; VACUUM ANALYZE wallet_ff85;
SQL

for t in wallet_ff100 wallet_ff85; do
  cat > $TMP/$t.sql <<SQL
\set id random(1, 200000)
UPDATE ders17.$t SET balance = balance + 1, updated_at = now() WHERE id = :id;
SQL
  echo "== $t: $DUR sn, 8 istemci, rastgele tek satır UPDATE"
  pgbench $CONN -n -c 8 -j 4 -T $DUR -f $TMP/$t.sql $DB 2>/dev/null | grep -E "^tps|number of transactions actually"
done

psql $CONN -d $DB <<'SQL'
SELECT pg_stat_force_next_flush();
SELECT relname, n_tup_upd, n_tup_hot_upd, round(100.0 * n_tup_hot_upd / nullif(n_tup_upd, 0), 1) AS hot_pct,
       n_dead_tup, autovacuum_count,
       pg_size_pretty(pg_table_size(relid)) AS tablo, pg_size_pretty(pg_indexes_size(relid)) AS indexler
FROM pg_stat_user_tables WHERE relname LIKE 'wallet_ff%' ORDER BY relname;
SQL
rm -rf $TMP
