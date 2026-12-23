-- Gece raporu: en çok harcayan müşteriler. 100.000 grup -> work_mem'e sığmaz, diske taşar
SELECT customer_id, count(*) AS adet, sum(total) AS ciro
FROM ders10.orders
GROUP BY customer_id
ORDER BY ciro DESC
LIMIT 20;
