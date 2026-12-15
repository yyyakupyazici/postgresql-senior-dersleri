SET search_path = ders04;
SELECT 'check-then-insert' AS yontem, count(*) AS musteri, sum(n) AS aktif_satir, count(*) FILTER (WHERE n > 1) AS kurali_bozulan
FROM (SELECT customer_id, count(*) n FROM sub_check WHERE status = 'ACTIVE' GROUP BY 1) x
UNION ALL
SELECT 'partial unique', count(*), sum(n), count(*) FILTER (WHERE n > 1)
FROM (SELECT customer_id, count(*) n FROM sub_uniq WHERE status = 'ACTIVE' GROUP BY 1) x;
