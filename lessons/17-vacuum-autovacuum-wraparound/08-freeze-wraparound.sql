-- Ders 17 — Bölüm 7: Freeze ve XID wraparound
\timing on
SET search_path = ders17, public;

SHOW autovacuum_freeze_max_age;   -- 200M: tablo yaşı bunu aşınca ZORUNLU (iptal edilemez) autovacuum
SHOW vacuum_freeze_min_age;       -- 50M : bundan yaşlı xmin'ler freeze edilir
SHOW vacuum_freeze_table_age;     -- 150M: bundan yaşlı tabloda VACUUM "aggressive" olur (all-visible page'leri de tarar)
SHOW vacuum_failsafe_age;         -- 1.6B: PG14+ acil durum: index vacuum'u atla, throttle'ı kapat, sadece freeze et
SHOW autovacuum_multixact_freeze_max_age;  -- 400M: aynı hikâye MultiXact (FOR SHARE / FK kilitleri) için

-- Cluster seviyesi: wraparound'a ne kadar kaldı?
SELECT datname, age(datfrozenxid) AS xid_yasi, mxid_age(datminmxid) AS mxid_yasi,
       round(100.0 * age(datfrozenxid) / current_setting('autovacuum_freeze_max_age')::int, 2) AS zorunlu_vacuum_esiginin_yuzdesi,
       round(100.0 * age(datfrozenxid) / 2147483647, 4) AS wraparound_yuzdesi
FROM pg_database ORDER BY age(datfrozenxid) DESC;

-- Tablo seviyesi: en yaşlı 5 tablo (TOAST tablosu da sayılır!)
SELECT c.oid::regclass AS tablo, age(c.relfrozenxid) AS xid_yasi, mxid_age(c.relminmxid) AS mxid_yasi,
       pg_size_pretty(pg_total_relation_size(c.oid)) AS boyut
FROM pg_class c WHERE c.relkind IN ('r', 'm', 't')
ORDER BY age(c.relfrozenxid) DESC LIMIT 5;

-- Bir tuple'ın header'ı: t_xmin ve freeze bitleri (HEAP_XMIN_COMMITTED=0x0100, HEAP_XMIN_INVALID=0x0200, ikisi birden=FROZEN)
SELECT lp, t_xmin, t_xmax, to_hex(t_infomask) AS infomask,
       (t_infomask & 768) = 768 AS frozen
FROM heap_page_items(get_raw_page('events', 0)) WHERE lp <= 3;
SELECT * FROM pg_visibility_map_summary('events');
SELECT age(relfrozenxid) AS events_yasi FROM pg_class WHERE oid = 'events'::regclass;

VACUUM (FREEZE, VERBOSE) events;

SELECT lp, t_xmin, t_xmax, to_hex(t_infomask) AS infomask,
       (t_infomask & 768) = 768 AS frozen
FROM heap_page_items(get_raw_page('events', 0)) WHERE lp <= 3;
SELECT * FROM pg_visibility_map_summary('events');
SELECT age(relfrozenxid) AS events_yasi FROM pg_class WHERE oid = 'events'::regclass;
