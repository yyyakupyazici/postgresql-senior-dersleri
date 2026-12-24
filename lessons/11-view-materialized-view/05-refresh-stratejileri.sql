-- Ders 11 — 5. Refresh stratejileri: tam refresh yerine ne yapılır?
SET search_path = ders11;
SET max_parallel_workers_per_gather = 0;

-- A) Tazelik kaydı: PostgreSQL matview'ın ne zaman tazelendiğini tutmaz, sen tut.
CREATE TABLE IF NOT EXISTS matview_refresh_log (
    matview      regclass    NOT NULL,
    started_at   timestamptz NOT NULL,
    finished_at  timestamptz NOT NULL,
    duration_ms  numeric     NOT NULL
);

CREATE OR REPLACE PROCEDURE refresh_matview(p_matview regclass, p_concurrently boolean DEFAULT true)
LANGUAGE plpgsql AS $$
DECLARE
    t0 timestamptz := clock_timestamp();
BEGIN
    -- Aynı matview'ı iki job aynı anda tazelemesin: transaction'a bağlı advisory lock
    IF NOT pg_try_advisory_xact_lock(p_matview::oid::bigint) THEN
        RAISE NOTICE '% zaten tazeleniyor, atlandı', p_matview;
        RETURN;
    END IF;
    EXECUTE format('REFRESH MATERIALIZED VIEW %s %s',
                   CASE WHEN p_concurrently THEN 'CONCURRENTLY' ELSE '' END, p_matview);
    INSERT INTO matview_refresh_log
    VALUES (p_matview, t0, clock_timestamp(),
            round(extract(epoch FROM clock_timestamp() - t0) * 1000, 1));
END $$;

CALL refresh_matview('mv_daily_sales');
\echo '--- A: tazelik sorgusu (alarm: yaş > 2 × refresh periyodu)'
SELECT matview, max(finished_at) AS son_refresh, now() - max(finished_at) AS yas,
       (array_agg(duration_ms ORDER BY finished_at DESC))[1] AS son_sure_ms
FROM matview_refresh_log GROUP BY matview;

-- B) Artımlı özet tablosu: kapanmış günler değişmez kuralıyla sadece son 2 günü yeniden hesapla
DROP TABLE IF EXISTS daily_sales_summary;
CREATE TABLE daily_sales_summary (
    day         date    NOT NULL,
    region      text    NOT NULL,
    order_count bigint  NOT NULL,
    revenue     numeric NOT NULL,
    PRIMARY KEY (day, region)
);
INSERT INTO daily_sales_summary SELECT * FROM v_daily_sales;

INSERT INTO orders
SELECT 2100000 + g, 1 + (g * 53) % 100000, 'PAID', 250, timestamptz '2026-12-24 15:00+03' + g * interval '1 second'
FROM generate_series(1, 500) g;

\timing on
\echo '--- B1: tam REFRESH (karşılaştırma için)'
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_daily_sales;
\echo '--- B2: artımlı: son 2 günü yeniden hesapla (upsert)'
BEGIN;
INSERT INTO daily_sales_summary AS s (day, region, order_count, revenue)
SELECT (o.created_at AT TIME ZONE 'Europe/Istanbul')::date, c.region, count(*), sum(o.amount)
FROM orders o JOIN customers c ON c.id = o.customer_id
WHERE o.status = 'PAID'
  AND o.created_at >= timestamptz '2026-12-23 00:00+03'      -- index'li ham kolon: sargable (Ders 09)
GROUP BY 1, 2
ON CONFLICT (day, region) DO UPDATE
   SET order_count = EXCLUDED.order_count, revenue = EXCLUDED.revenue
   WHERE (s.order_count, s.revenue) IS DISTINCT FROM (EXCLUDED.order_count, EXCLUDED.revenue);
COMMIT;
\timing off

\echo '--- B3: doğrulama: artımlı tablo == matview'
SELECT count(*) AS farkli_satir FROM (
  (SELECT * FROM daily_sales_summary EXCEPT SELECT * FROM mv_daily_sales)
  UNION ALL
  (SELECT * FROM mv_daily_sales EXCEPT SELECT * FROM daily_sales_summary)
) d;

-- C) Kirli anahtar kuyruğu: geç gelen güncellemeler de varsa (iade, düzeltme)
--    orders'a dokunan her statement, etkilediği customer_id'leri kuyruğa yazar.
DROP TABLE IF EXISTS customer_totals_dirty;
CREATE UNLOGGED TABLE customer_totals_dirty (customer_id bigint PRIMARY KEY);


CREATE OR REPLACE FUNCTION mark_customer_dirty() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO ders11.customer_totals_dirty
    SELECT DISTINCT customer_id FROM new_rows
    ON CONFLICT DO NOTHING;
    RETURN NULL;
END $$;

\echo '--- C1: trigger olmadan 10.000 satırlık insert'
\timing on
INSERT INTO orders
SELECT 2200000 + g, 1 + (g * 59) % 100000, 'PAID', 75, timestamptz '2026-12-24 16:00+03' + g * interval '100 ms'
FROM generate_series(1, 10000) g;
\timing off

-- Başlangıç: özet tablonun tam hesapla doldurulması (bir kere)
DROP TABLE IF EXISTS customer_totals;
CREATE TABLE customer_totals AS SELECT * FROM v_customer_totals;
ALTER TABLE customer_totals ADD PRIMARY KEY (customer_id);

-- Statement-level trigger + transition table: satır başına değil, statement başına bir çağrı
CREATE TRIGGER orders_mark_dirty_ins AFTER INSERT ON orders
    REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION mark_customer_dirty();
CREATE TRIGGER orders_mark_dirty_upd AFTER UPDATE ON orders
    REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION mark_customer_dirty();
-- (DELETE için OLD TABLE ile üçüncü bir trigger gerekir; customer_id değişebiliyorsa UPDATE'te OLD da yazılmalı)

\echo '--- C2: trigger ile 10.000 satırlık insert'
\timing on
INSERT INTO orders
SELECT 2210000 + g, 1 + (g * 61) % 100000, 'PAID', 75, timestamptz '2026-12-24 17:00+03' + g * interval '100 ms'
FROM generate_series(1, 10000) g;
\timing off
UPDATE orders SET amount = amount - 10 WHERE id BETWEEN 1 AND 300;   -- geç gelen düzeltme
SELECT count(*) AS kirli_musteri FROM customer_totals_dirty;

\echo '--- C3: sadece kirli müşterileri yeniden hesapla'
\timing on
BEGIN;
WITH claimed AS (
    DELETE FROM customer_totals_dirty RETURNING customer_id
), fresh AS (
    SELECT o.customer_id, count(*) AS order_count, sum(o.amount) AS total_amount, max(o.created_at) AS last_order_at
    FROM orders o
    WHERE o.customer_id IN (SELECT customer_id FROM claimed) AND o.status <> 'CANCELLED'
    GROUP BY o.customer_id
)
INSERT INTO customer_totals AS t SELECT * FROM fresh
ON CONFLICT (customer_id) DO UPDATE
   SET order_count = EXCLUDED.order_count, total_amount = EXCLUDED.total_amount,
       last_order_at = EXCLUDED.last_order_at;
COMMIT;
\timing off
-- (Müşterinin tüm siparişleri iptal olduysa satır silinmeli: gerçek job'da ayrıca DELETE ... WHERE NOT EXISTS)

\echo '--- C4: karşılaştırma: aynı işi tam REFRESH ile'
\timing on
REFRESH MATERIALIZED VIEW mv_customer_totals;
\timing off
\echo '--- C5: doğrulama: artımlı tablo == tam hesap'
SELECT count(*) AS farkli_satir FROM (
  (SELECT * FROM customer_totals EXCEPT SELECT * FROM mv_customer_totals)
  UNION ALL
  (SELECT * FROM mv_customer_totals EXCEPT SELECT * FROM customer_totals)
) d;

DROP TRIGGER orders_mark_dirty_ins ON orders;
DROP TRIGGER orders_mark_dirty_upd ON orders;
