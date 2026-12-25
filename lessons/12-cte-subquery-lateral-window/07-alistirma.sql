-- Ders 12 — Alıştırma: "kurumsal müşteri paneli" sorgusu ~7 sn sürüyor ve müşteri sayısıyla doğrusal büyüyor.
-- Görev: aynı sonucu (aynı 20 satır) veren ve 50 ms altında çalışan bir sürüm yaz.
-- İpucu: planı oku. CTE kaç kez referanslanıyor? SubPlan kaç kez dönüyor? NOT IN neden riskli?
SET search_path = ders12;
\pset pager off
SET statement_timeout = '30s';

EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF)
WITH recent AS (
    SELECT * FROM orders WHERE created_at > now() - interval '90 days'
)
SELECT c.id, c.name,
       (SELECT r.amount FROM recent r WHERE r.customer_id = c.id
        ORDER BY r.created_at DESC LIMIT 1)                       AS last_amount,
       (SELECT count(*) FROM recent r WHERE r.customer_id = c.id) AS cnt_90d
FROM customers c
WHERE c.segment = 'kurumsal'
  AND c.region = 'marmara'
  AND c.id NOT IN (SELECT customer_id FROM blocked_customers)
ORDER BY cnt_90d DESC, c.id
LIMIT 20;
RESET statement_timeout;
