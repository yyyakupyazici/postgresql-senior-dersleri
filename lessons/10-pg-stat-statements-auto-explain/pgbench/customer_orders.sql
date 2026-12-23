-- "Müşterinin son 10 siparişi" ekranı. customer_id index'i yok!
\set cid random(1, 100000)
SELECT id, status, total, created_at
FROM ders10.orders
WHERE customer_id = :cid
ORDER BY created_at DESC
LIMIT 10;
