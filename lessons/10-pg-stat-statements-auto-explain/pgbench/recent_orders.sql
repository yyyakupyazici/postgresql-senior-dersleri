-- Son 1 saatin siparişleri (index'li, iyi sorgu)
SELECT id, customer_id, total
FROM ders10.orders
WHERE created_at > now() - interval '1 hour'
ORDER BY created_at DESC
LIMIT 50;
