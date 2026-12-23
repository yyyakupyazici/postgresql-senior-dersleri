-- Çok sık, çok ucuz: PK ile müşteri okuma (N+1 döngüsünün içindeki sorgu rolünde)
\set cid random(1, 100000)
SELECT id, name, city FROM ders10.customers WHERE id = :cid;
