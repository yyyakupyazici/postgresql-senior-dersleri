#!/usr/bin/env bash
q() { psql -X -q -P footer=off "$@"; }
G=$(mktemp -d); trap 'rm -rf -- "${G:?}"' EXIT
q -c "SELECT pg_stat_statements_reset()" >/dev/null
q -c "CREATE INDEX IF NOT EXISTS orders_customer ON orders (customer_id, created_at DESC)" -c "CREATE TABLE gosterge (id int PRIMARY KEY, n bigint)" -c "INSERT INTO gosterge VALUES (1, 0)"
echo 'UPDATE gosterge SET n = n + 1 WHERE id = 1;' > $G/sicak.sql
printf '\\set c random(1, 100000)\nSELECT * FROM orders WHERE customer_id = :c;\n' > $G/hizli.sql
printf '\\set c random(1, 80)\nSELECT count(*) FROM customer WHERE lower(city) = '"'"'sehir'"'"' || :c;\n' > $G/yavas.sql
PGAPPNAME=api pgbench -n -c 12 -j 2 -T 12 -f $G/hizli.sql@90 -f $G/sicak.sql@30 -f $G/yavas.sql@5 >/dev/null 2>&1 &
PGAPPNAME=unutulan psql -X -q -c "BEGIN" -c "SELECT pg_sleep(5)" -c "UPDATE gosterge SET n = n WHERE id = 1" -c "SELECT pg_sleep(3)" -c "COMMIT" >/dev/null &
echo "== 1. Wait event örnekleme: 40 örnek, 100 ms arayla"
q -c "CREATE TEMP TABLE o (t text, e text)" -c "DO \$\$ BEGIN FOR i IN 1..40 LOOP INSERT INTO o SELECT coalesce(wait_event_type, 'CPU'), coalesce(wait_event, '-') FROM pg_stat_activity WHERE state = 'active' AND application_name = 'api'; PERFORM pg_sleep(0.1), pg_stat_clear_snapshot(); END LOOP; END \$\$" \
  -c "SELECT t AS tur, e AS olay, count(*) AS ornek, round(100.0 * count(*) / sum(count(*)) OVER ()) AS yuzde FROM o GROUP BY 1, 2 ORDER BY 3 DESC LIMIT 6"
sleep 2
echo "== 2. Olay anında sağlık raporu"
psql -X -q -f "$KOK/ortak/saglik-raporu.sql" | cut -c1-210
wait
q -c "DROP TABLE gosterge"
