-- Ders 09 / Bölüm 3: OR, IN listeleri ve "opsiyonel filtre"
SET search_path = ders09, public;
SET max_parallel_workers_per_gather = 0;

-- A) Aynı tabloda OR: iki koşulun da index'i varsa BitmapOr ile sorun yok
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT id FROM orders WHERE customer_id = 4242 OR status = 'FAILED';

-- B) İki TABLOYA yayılan OR: hiçbir index kullanılamaz, join önce tamamen yapılır
--    "Arama kutusu: e-posta ya da sipariş numarası"
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT o.id, o.status, c.email
FROM orders o JOIN customers c ON c.id = o.customer_id
WHERE c.email = 'Musteri4242@Ornek.com' OR o.id = 777777;

-- Çözüm: her dal kendi index'ini kullansın, UNION ile birleştir (UNION tekrarları atar)
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT o.id, o.status, c.email
FROM orders o JOIN customers c ON c.id = o.customer_id
WHERE c.email = 'Musteri4242@Ornek.com'
UNION
SELECT o.id, o.status, c.email
FROM orders o JOIN customers c ON c.id = o.customer_id
WHERE o.id = 777777;

-- C) IN listesi ve = ANY(array): plan aynı
EXPLAIN (COSTS OFF) SELECT id FROM orders WHERE id IN (1, 2, 3);
EXPLAIN (COSTS OFF) SELECT id FROM orders WHERE id = ANY ('{1,2,3}'::bigint[]);

--    Fark pg_stat_statements'ta: IN listesinin her UZUNLUĞU ayrı bir sorgu sayılır (PG17 dahil; PG18 birleştirir)
CREATE EXTENSION IF NOT EXISTS pg_stat_statements;   -- shared_preload_libraries gerekir (docker-compose'da açık)
SELECT pg_stat_statements_reset();
\o /dev/null
SELECT format('SELECT id FROM ders09.orders WHERE id IN (%s)', string_agg(g::text, ','))
FROM generate_series(1, 50) n, generate_series(1, n) g GROUP BY n \gexec
SELECT format('SELECT id FROM ders09.orders WHERE id = ANY (''{%s}''::bigint[])', string_agg(g::text, ','))
FROM generate_series(1, 50) n, generate_series(1, n) g GROUP BY n \gexec
\o
SELECT CASE WHEN query LIKE '%IN (%' THEN 'IN (...)' ELSE '= ANY(array)' END AS yazim,
       count(*) AS farkli_sorgu, sum(calls) AS cagri
FROM pg_stat_statements WHERE query LIKE 'SELECT id FROM ders09.orders WHERE id%'
GROUP BY 1;

-- D) "Opsiyonel filtre" kalıbı: (? IS NULL OR kolon = ?)
--    Spring Data / JPQL'de çok yaygın: WHERE (:status IS NULL OR o.status = :status) AND (:cid IS NULL OR o.customerId = :cid)
PREPARE ara(text, bigint) AS
  SELECT id, status, total FROM orders
  WHERE ($1 IS NULL OR status = $1) AND ($2 IS NULL OR customer_id = $2)
  ORDER BY created_at DESC LIMIT 20;

-- Custom plan: PostgreSQL parametre değerlerini görür, "NULL IS NULL" dalını katlar -> index kullanılır
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF) EXECUTE ara(NULL, 4242);

-- Generic plan: değerleri bilmeden tek plan. OR katlanamaz -> index'ler devre dışı
SET plan_cache_mode = force_generic_plan;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF) EXECUTE ara(NULL, 4242);
RESET plan_cache_mode;

-- PG16+: değer vermeden generic planı görmek
EXPLAIN (GENERIC_PLAN, COSTS OFF)
  SELECT id, status, total FROM orders
  WHERE ($1::text IS NULL OR status = $1) AND ($2::bigint IS NULL OR customer_id = $2)
  ORDER BY created_at DESC LIMIT 20;

-- auto modda 5 çalıştırmadan sonra PostgreSQL generic plana geçer mi? İki senaryo ölçelim.
-- Senaryo 1: çağrıların hepsi seçici (müşteri filtresi dolu)
DEALLOCATE ara;
PREPARE ara(text, bigint) AS
  SELECT id, status, total FROM orders
  WHERE ($1 IS NULL OR status = $1) AND ($2 IS NULL OR customer_id = $2)
  ORDER BY created_at DESC LIMIT 20;
\o /dev/null
EXECUTE ara(NULL, 1);  EXECUTE ara(NULL, 2);  EXECUTE ara(NULL, 3);  EXECUTE ara(NULL, 4);
EXECUTE ara(NULL, 5);  EXECUTE ara(NULL, 6);  EXECUTE ara(NULL, 7);  EXECUTE ara(NULL, 8);
\o
SELECT name, generic_plans, custom_plans FROM pg_prepared_statements;

-- Senaryo 2: ilk çağrılar filtresiz ("tüm siparişler" ekranı açılışı), sonra müşteri araması
DEALLOCATE ara;
PREPARE ara(text, bigint) AS
  SELECT id, status, total FROM orders
  WHERE ($1 IS NULL OR status = $1) AND ($2 IS NULL OR customer_id = $2)
  ORDER BY created_at DESC LIMIT 20;
\o /dev/null
EXECUTE ara(NULL, NULL); EXECUTE ara(NULL, NULL); EXECUTE ara(NULL, NULL);
EXECUTE ara(NULL, NULL); EXECUTE ara(NULL, NULL); EXECUTE ara(NULL, NULL);
\o
SELECT name, generic_plans, custom_plans FROM pg_prepared_statements;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF) EXECUTE ara(NULL, 4242);
SELECT name, generic_plans, custom_plans FROM pg_prepared_statements;
DEALLOCATE ara;
