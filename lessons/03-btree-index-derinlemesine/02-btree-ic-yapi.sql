-- Ders 03 / Bölüm 1: B-tree'nin içine bakmak (pageinspect)
SET search_path = ders03;

-- 1) Metapage: root hangi blokta, ağacın seviyesi (level) kaç?
SELECT magic, version, root, level, fastroot, fastlevel, allequalimage
FROM bt_metap('orders_pkey');

-- 2) Root sayfası: kaç çocuğa işaret ediyor?
SELECT blkno, type, live_items, avg_item_size, free_size, btpo_level
FROM bt_page_stats('orders_pkey', (SELECT root FROM bt_metap('orders_pkey')));

-- 3) Bir leaf sayfası: her index tuple = anahtar + heap TID (blok, offset)
SELECT itemoffset, ctid, itemlen, data
FROM bt_page_items('orders_pkey', 1)
LIMIT 5;

-- Leaf sayfalar çift yönlü bağlı liste: btpo_prev / btpo_next (range scan ve geriye tarama böyle yürür)
SELECT blkno, type, live_items, btpo_prev, btpo_next
FROM bt_page_stats('orders_pkey', 1);

-- 4) Sayfa türlerinin dağılımı: neredeyse her şey leaf (l), root (r), internal (i)
SELECT s.type, count(*) AS pages, sum(s.live_items) AS items
FROM generate_series(1, pg_relation_size('orders_pkey') / 8192 - 1) AS b,
     LATERAL bt_page_stats('orders_pkey', b::int) s
GROUP BY s.type ORDER BY pages DESC;

-- 5) Deduplication (PG13+): düşük kardinaliteli kolonda aynı anahtar bir kez tutulur
CREATE INDEX orders_status_dedup   ON orders (status);
CREATE INDEX orders_status_nodedup ON orders (status) WITH (deduplicate_items = off);

SELECT indexrelid::regclass AS index, pg_size_pretty(pg_relation_size(indexrelid)) AS size
FROM pg_index WHERE indrelid = 'orders'::regclass AND indexrelid::regclass::text LIKE 'orders_status%';

DROP INDEX orders_status_dedup, orders_status_nodedup;
