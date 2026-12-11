-- Ders 02 / Demo 1: EXPLAIN çıktısındaki cost sayısı nereden geliyor?
-- Düz EXPLAIN sorguyu ÇALIŞTIRMAZ; sadece planner'ın tahminini gösterir.

EXPLAIN SELECT * FROM orders;

-- Paralel plan (Gather + Parallel Seq Scan) — maliyeti işçilere bölünür, formülü okumak zorlaşır
EXPLAIN SELECT * FROM orders WHERE amount > 499;

-- Formülü net görmek için bu oturumda paralelliği kapatalım (prod'da bunu yapma, sadece okuma kolaylığı)
SET max_parallel_workers_per_gather = 0;
EXPLAIN SELECT * FROM orders WHERE amount > 499;

-- Seq Scan maliyet formülü:
--   relpages * seq_page_cost + reltuples * cpu_tuple_cost (+ reltuples * cpu_operator_cost  her WHERE operatörü için)
SELECT relpages, reltuples,
       current_setting('seq_page_cost')::float8     AS seq_page_cost,
       current_setting('cpu_tuple_cost')::float8    AS cpu_tuple_cost,
       current_setting('cpu_operator_cost')::float8 AS cpu_operator_cost,
       relpages * current_setting('seq_page_cost')::float8
         + reltuples * current_setting('cpu_tuple_cost')::float8                  AS seqscan_cost,
       relpages * current_setting('seq_page_cost')::float8
         + reltuples * current_setting('cpu_tuple_cost')::float8
         + reltuples * current_setting('cpu_operator_cost')::float8               AS seqscan_with_filter_cost
FROM pg_class WHERE relname = 'orders';

-- startup cost vs total cost: Sort, tüm girdiyi okumadan ilk satırı veremez
EXPLAIN SELECT * FROM orders ORDER BY amount;
RESET max_parallel_workers_per_gather;
EXPLAIN SELECT * FROM orders ORDER BY created_at LIMIT 10;
