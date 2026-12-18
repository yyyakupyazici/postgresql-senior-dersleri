#!/usr/bin/env bash
q() { psql -X -q -P footer=off "$@"; }
G=$(mktemp -d); trap 'rm -rf -- "${G:?}"' EXIT
# Kampanya günü: aynı iş yükü, adım adım düzeltme. Her adımda ölç.
olc() { rm -f $G/zaman*; pgbench -n -c "${C:-32}" -j 2 -T 8 -l --log-prefix=$G/zaman "$@" > $G/o.txt 2>&1 || grep -m2 -iE "error" $G/o.txt
  T=$(awk '/^tps/{printf "%.0f", $3}' $G/o.txt)
  sort -n -k3 $G/zaman* | awk -v ad="$AD" -v t="$T" '{a[NR]=$3} END{printf "%-46s tps=%6s  p50=%8.1f ms  p95=%8.1f ms  p99=%8.1f ms\n", ad, t, a[int(NR*.5)]/1000, a[int(NR*.95)]/1000, a[int(NR*.99)]/1000}'; }
q <<'S'
DO $$ DECLARE r record; BEGIN FOR r IN SELECT indexrelid::regclass i FROM pg_index x WHERE indrelid = 'orders'::regclass AND NOT indisprimary LOOP EXECUTE 'DROP INDEX ' || r.i; END LOOP; END $$;
CREATE TABLE kampanya_sayac (id int PRIMARY KEY, satis bigint NOT NULL); INSERT INTO kampanya_sayac VALUES (1, 0);
CREATE TABLE kampanya_satis (id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, adet int NOT NULL, ts timestamptz NOT NULL DEFAULT now());
CREATE INDEX orders_updated ON orders (updated_at);
VACUUM ANALYZE orders;
S
cat > $G/liste.sql <<'S'
\set t random(2, 200)
\set s random(0, 40) * 20
SELECT id, total, status FROM orders WHERE tenant_id = :t ORDER BY created_at DESC, id DESC LIMIT 20 OFFSET :s;
S
cat > $G/keyset.sql <<'S'
\set t random(2, 200)
\set g random(1, 300)
SELECT id, total, status FROM orders WHERE tenant_id = :t AND (created_at, id) < (timestamptz '2026-12-10' - :g * interval '1 day', 9000000000) ORDER BY created_at DESC, id DESC LIMIT 20;
S
cat > $G/siparis.sql <<'S'
\set c random(1, 100000)
BEGIN;
INSERT INTO orders (customer_id, created_at, updated_at, tenant_id, status, total) VALUES (:c, now(), now(), 1 + :c % 200, 'NEW', 100);
UPDATE kampanya_sayac SET satis = satis + 1 WHERE id = 1;
\sleep 5 ms
SELECT stock FROM product WHERE id = 1 + :c % 20000;
COMMIT;
S
sed 's/^UPDATE kampanya_sayac.*/INSERT INTO kampanya_satis (adet) VALUES (1);/' $G/siparis.sql > $G/siparis2.sql
cat > $G/siparis3.sql <<'S'
\set c random(1, 100000)
\sleep 5 ms
BEGIN;
INSERT INTO orders (customer_id, created_at, updated_at, tenant_id, status, total) VALUES (:c, now(), now(), 1 + :c % 200, 'NEW', 100);
INSERT INTO kampanya_satis (adet) VALUES (1);
SELECT stock FROM product WHERE id = 1 + :c % 20000;
COMMIT;
S
q -c "SELECT pg_stat_statements_reset()" >/dev/null
AD="0. Başlangıç (32 istemci, 2 okuma : 1 yazma)" olc -f $G/liste.sql@2 -f $G/siparis.sql@1
echo "-- Teşhis: pg_stat_statements"
q -c "SELECT left(query, 60) AS sorgu, calls, round(total_exec_time) AS toplam_ms, round(mean_exec_time::numeric, 1) AS ort_ms FROM pg_stat_statements WHERE query ~ '^(SELECT id|UPDATE kampanya|INSERT INTO orders)' ORDER BY total_exec_time DESC"
q -c "CREATE INDEX CONCURRENTLY orders_liste ON orders (tenant_id, created_at DESC, id DESC)"
q -c "SELECT pg_stat_statements_reset()" >/dev/null
AD="1. + doğru index" olc -f $G/liste.sql@2 -f $G/siparis.sql@1
echo "-- Darboğaz yer değiştirdi"
q -c "SELECT left(query, 60) AS sorgu, calls, round(total_exec_time) AS toplam_ms, round(mean_exec_time::numeric, 1) AS ort_ms FROM pg_stat_statements WHERE query ~ '^(SELECT id|UPDATE kampanya|INSERT INTO orders)' ORDER BY total_exec_time DESC"
AD="2. + sıcak sayaç yerine ekleme" olc -f $G/liste.sql@2 -f $G/siparis2.sql@1
AD="3. + dış çağrı transaction dışında" olc -f $G/liste.sql@2 -f $G/siparis3.sql@1
AD="4. + keyset pagination" olc -f $G/keyset.sql@2 -f $G/siparis3.sql@1
q -c "DROP INDEX CONCURRENTLY orders_updated"
AD="5. + gereksiz updated_at index'i silindi" olc -f $G/keyset.sql@2 -f $G/siparis3.sql@1
q -c "SELECT count(*) AS satis_kaydi FROM kampanya_satis"
q -c "DROP TABLE kampanya_sayac, kampanya_satis"
