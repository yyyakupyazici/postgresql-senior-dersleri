-- Ders 12 — Alıştırma çözümü
SET search_path = ders12;
\pset pager off

-- Önce orijinal sorgunun sonucunu sakla (karşılaştırma için)
CREATE TEMP TABLE beklenen AS
WITH recent AS (
    SELECT * FROM orders WHERE created_at > now() - interval '90 days'
)
SELECT c.id, c.name,
       (SELECT r.amount FROM recent r WHERE r.customer_id = c.id
        ORDER BY r.created_at DESC LIMIT 1)                       AS last_amount,
       (SELECT count(*) FROM recent r WHERE r.customer_id = c.id) AS cnt_90d
FROM customers c
WHERE c.segment = 'kurumsal' AND c.region = 'marmara'
  AND c.id NOT IN (SELECT customer_id FROM blocked_customers)
ORDER BY cnt_90d DESC, c.id
LIMIT 20;

-- Çözüm: CTE yok, iki SubPlan yerine tek LATERAL, NOT IN yerine NOT EXISTS
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT c.id, c.name, s.last_amount, s.cnt_90d
FROM customers c
CROSS JOIN LATERAL (
    SELECT count(*) AS cnt_90d,
           (array_agg(o.amount ORDER BY o.created_at DESC))[1] AS last_amount
    FROM orders o
    WHERE o.customer_id = c.id
      AND o.created_at > now() - interval '90 days'
) s
WHERE c.segment = 'kurumsal' AND c.region = 'marmara'
  AND NOT EXISTS (SELECT 1 FROM blocked_customers b WHERE b.customer_id = c.id)
ORDER BY s.cnt_90d DESC, c.id
LIMIT 20;

-- Sonuç aynı mı? (iki yönlü fark boş olmalı)
WITH cozum AS (
    SELECT c.id, c.name, s.last_amount, s.cnt_90d
    FROM customers c
    CROSS JOIN LATERAL (
        SELECT count(*) AS cnt_90d,
               (array_agg(o.amount ORDER BY o.created_at DESC))[1] AS last_amount
        FROM orders o
        WHERE o.customer_id = c.id AND o.created_at > now() - interval '90 days'
    ) s
    WHERE c.segment = 'kurumsal' AND c.region = 'marmara'
      AND NOT EXISTS (SELECT 1 FROM blocked_customers b WHERE b.customer_id = c.id)
    ORDER BY s.cnt_90d DESC, c.id
    LIMIT 20
)
SELECT (SELECT count(*) FROM (TABLE beklenen EXCEPT TABLE cozum) x) AS eksik,
       (SELECT count(*) FROM (TABLE cozum EXCEPT TABLE beklenen) y) AS fazla,
       (SELECT count(*) FROM cozum) AS satir;
