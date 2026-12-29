-- Ders 14 — 5. bölüm: pg_partman 5.x ile partition yaşam döngüsü
-- Gerekli: pg_partman paketi (Debian/Ubuntu: postgresql-16-partman / postgresql-17-partman).
-- Resmî postgres:17 Docker imajında YOK; kendi imajını kur ya da sadece oku.
\timing on
SET timezone = 'UTC';
CREATE SCHEMA IF NOT EXISTS partman;
CREATE EXTENSION IF NOT EXISTS pg_partman SCHEMA partman;
SELECT extversion FROM pg_extension WHERE extname = 'pg_partman';
SET search_path = ders14;

DROP TABLE IF EXISTS page_views CASCADE;
DELETE FROM partman.part_config WHERE parent_table = 'ders14.page_views';

-- Parent'ı sen açarsın: PK partition key'i içerir, index'ler parent'ta
CREATE TABLE page_views (
    id        bigint GENERATED ALWAYS AS IDENTITY,
    viewed_at timestamptz NOT NULL,
    user_id   int  NOT NULL,
    url       text NOT NULL,
    PRIMARY KEY (id, viewed_at)
) PARTITION BY RANGE (viewed_at);
CREATE INDEX ON page_views (user_id);

-- P1) partman'a devret: aylık, 2026-09'dan başla, bugünden (2026-12-29) 3 ay ileriye hazırla
SELECT partman.create_parent(
    p_parent_table    => 'ders14.page_views',
    p_control         => 'viewed_at',
    p_interval        => '1 month',
    p_premake         => 3,
    p_start_partition => '2026-09-01');

SELECT c.relname, pg_get_expr(c.relpartbound, c.oid) AS sinir
FROM pg_inherits h JOIN pg_class c ON c.oid = h.inhrelid
WHERE h.inhparent = 'ders14.page_views'::regclass ORDER BY 1;
SELECT relname FROM pg_class WHERE relname LIKE 'page_views_default%' OR relname LIKE 'template_ders14_page_views%';

INSERT INTO page_views (viewed_at, user_id, url)
SELECT timestamptz '2026-09-01 00:00+00' + g * interval '20 seconds', 1 + g % 50000, '/p/' || (g % 1000)
FROM generate_series(0, 525000) g;                     -- ~2026-09-01 .. 2026-12-30
SELECT tableoid::regclass AS partition, count(*) FROM page_views GROUP BY 1 ORDER BY 1;

-- P2) Retention: 2 aydan eski partition'ları at (prod'da önce retention_keep_table = true + arşiv)
UPDATE partman.part_config
SET retention = '2 months', retention_keep_table = false, retention_keep_index = false
WHERE parent_table = 'ders14.page_views';

-- P3) Bakım: bunu her saat çalıştır (pg_partman_bgw, pg_cron ya da uygulama scheduler'ı)
CALL partman.run_maintenance_proc();
SELECT c.relname, pg_get_expr(c.relpartbound, c.oid) AS sinir
FROM pg_inherits h JOIN pg_class c ON c.oid = h.inhrelid
WHERE h.inhparent = 'ders14.page_views'::regclass ORDER BY 1;

-- P4) Partition'ı olmayan bir tarihe yazılırsa satır DEFAULT'a düşer; sessizce birikir
INSERT INTO page_views (viewed_at, user_id, url)
SELECT timestamptz '2027-06-10 00:00+00' + g * interval '1 minute', 1, '/gelecek' FROM generate_series(1, 500) g;
SELECT * FROM partman.check_default(p_exact_count => true);     -- ALARM: 0 olmalı

-- DEFAULT'ta veri varken o aralığın partition'ı açılamaz (ATTACH DEFAULT'u doğrular). Taşı:
CALL partman.partition_data_proc('ders14.page_views');
SELECT * FROM partman.check_default(p_exact_count => true);
SELECT partition_tablename FROM partman.show_partitions('ders14.page_views') ORDER BY 1;
-- Dikkat: 2027-04 ve 2027-05 yok (boşluk). Boşlukları doldur:
SELECT partman.partition_gap_fill('ders14.page_views');
SELECT partition_tablename FROM partman.show_partitions('ders14.page_views') ORDER BY 1;
