-- Alıştırma: dashboard widget'ı, son 7 günün durum dağılımı
SELECT status, count(*) FROM ders10.orders
WHERE created_at > now() - interval '7 days'
GROUP BY status;
