-- Ders 10 — queryid ve normalizasyon tuzakları
SELECT pg_stat_statements_reset();

-- 1) IN listesi: her farklı UZUNLUK ayrı bir sorgu sayılır (PG 17 ve öncesi)
SELECT format('SELECT count(*) FROM ders10.orders WHERE id IN (%s)',
              string_agg((n * 1000 + k)::text, ','))
FROM generate_series(1, 20) n, generate_series(1, n) k
GROUP BY n
\gexec

-- 2) Aynı iş = ANY(dizi) ile: dizi tek bir sabit -> tek kayıt
SELECT format('SELECT count(*) FROM ders10.orders WHERE id = ANY(%L::bigint[])',
              '{' || string_agg((n * 1000 + k)::text, ',') || '}')
FROM generate_series(1, 20) n, generate_series(1, n) k
GROUP BY n
\gexec

-- 3) Yorumlar queryid'yi değiştirmez; saklanan metin İLK görülen haldir
/* app=siparis-api, endpoint=/orders/42 */ SELECT count(*) FROM ders10.customers WHERE city = 'Izmir';
/* app=rapor-job,   endpoint=nightly    */ SELECT count(*) FROM ders10.customers WHERE city = 'Bursa';

SELECT calls, rows, left(regexp_replace(query, '\s+', ' ', 'g'), 75) AS sorgu
FROM pg_stat_statements
WHERE (query ILIKE '%ders10.orders WHERE id%' AND length(query) < 75)
   OR query ILIKE '%ANY(%' OR query ILIKE '%customers WHERE city%'
ORDER BY query ~ 'IN \(', length(query)
LIMIT 5;  -- 3 IN kaydı (20'den), ANY kaydı, yorumlu kayıt

SELECT count(*) FILTER (WHERE query LIKE '%IN (%')  AS in_kaydi,
       count(*) FILTER (WHERE query LIKE '%ANY(%')  AS any_kaydi
FROM pg_stat_statements;

-- 4) Nested sorgular: fonksiyon içindekiler toplevel = false olarak ayrı görünür (track = all)
CREATE OR REPLACE FUNCTION ders10.musteri_ozet(p_cid bigint)
RETURNS TABLE(adet bigint, ciro numeric) LANGUAGE plpgsql AS $$
BEGIN
  RETURN QUERY SELECT count(*), sum(o.total) FROM ders10.orders o WHERE o.customer_id = p_cid;
END $$;

SELECT * FROM ders10.musteri_ozet(42);

SELECT toplevel, calls, round(total_exec_time::numeric, 1) AS toplam_ms,
       left(regexp_replace(query, '\s+', ' ', 'g'), 70) AS sorgu
FROM pg_stat_statements
WHERE query ILIKE '%musteri_ozet%' OR query ILIKE '%o.customer_id = p_cid%'
ORDER BY toplevel DESC;
