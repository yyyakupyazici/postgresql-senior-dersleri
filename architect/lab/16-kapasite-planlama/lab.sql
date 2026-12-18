\pset footer off
\echo '== Kapasite hesabı: kendi rakamlarını dosyanın başındaki değişkenlere yaz'
\set siparis_gun 500000
\set kalem_siparis 2.5
\set tepe_carpani 8
\set saklama_ay 24
\set yillik_buyume 1.6
\set islem_ms 12
\set pod 12
\echo '-- 1. Satır maliyeti (bu platformda ÖLÇÜLEN, index dahil)'
CREATE TEMP TABLE olcu AS
SELECT relname AS tablo, pg_total_relation_size(oid) / reltuples AS bayt FROM pg_class WHERE relname IN ('orders', 'order_item') AND relnamespace = 'app'::regnamespace;
SELECT tablo, round(bayt::numeric) AS bayt_satir FROM olcu;
\echo '-- 2. Yük ve depolama'
WITH s AS (SELECT (SELECT bayt FROM olcu WHERE tablo = 'orders') + :kalem_siparis * (SELECT bayt FROM olcu WHERE tablo = 'order_item') AS b)
SELECT round(:siparis_gun / 86400.0, 1) AS ort_siparis_sn, round(:siparis_gun / 86400.0 * :tepe_carpani) AS tepe_siparis_sn,
       pg_size_pretty((b * :siparis_gun)::numeric) AS gunluk, pg_size_pretty((b * :siparis_gun * 30)::numeric) AS aylik_partition,
       pg_size_pretty((b * :siparis_gun * 30 * :saklama_ay)::numeric) AS saklama_toplami,
       pg_size_pretty((b * :siparis_gun * 30 * :saklama_ay * :yillik_buyume)::numeric) AS bir_yil_sonra FROM s;
\echo '-- 3. Little yasası: eşzamanlı bağlantı = istek/sn x transaction süresi'
SELECT round(:siparis_gun / 86400.0 * :tepe_carpani * :islem_ms / 1000.0, 2) AS siparis_icin_gereken,
       round(20 * :siparis_gun / 86400.0 * :tepe_carpani * 2 / 1000.0, 2) AS "okuma (20x, 2 ms)",
       :pod * 10 AS "varsayılan Hikari (10 x pod)";
\echo '-- 4. WAL: sipariş başına ölç, güne çarp'
CREATE INDEX IF NOT EXISTS orders_customer ON orders (customer_id, created_at DESC);
CREATE INDEX IF NOT EXISTS orders_liste ON orders (tenant_id, created_at DESC, id DESC);
PREPARE s AS INSERT INTO orders (customer_id, created_at, updated_at, tenant_id, status, total, note) SELECT c, now(), now(), 1 + c % 200, 'NEW', -1, repeat('x', 40) FROM (SELECT 1 + floor(random() * 99999)::bigint c FROM generate_series(1, 20000)) x;
CHECKPOINT;
SELECT * FROM yaz('checkpoint sonrası ilk 20.000', 'EXECUTE s');
SELECT * FROM yaz('sonraki 20.000', 'EXECUTE s');
DELETE FROM orders WHERE total = -1;
