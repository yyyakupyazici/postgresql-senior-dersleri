# Ders 17: VACUUM, autovacuum tuning, bloat ve XID wraparound

> ⏱️ Süre: ~30 dk (20 dk okuma + 10 dk demo)  
> 🎯 Hedef: `VACUUM (VERBOSE)` çıktısını satır satır okuyabilmek. "Autovacuum çalışıyor ama tablo şişiyor" durumunda **iki sorguda** suçluyu (xmin horizon) bulmak. Büyük tablolar için autovacuum'u doğru ayarlamak. HOT update ile VACUUM'a daha az iş bırakmak. XID wraparound'un ne olduğunu, nasıl izlendiğini ve neden "autovacuum'u kapatmak" diye bir seçenek olmadığını bilmek.

Ders 1'de MVCC'yi gördük: `UPDATE` satırı yerinde değiştirmez, yeni bir versiyon yazar. Eski versiyon **dead tuple** olarak page'de kalır. Ders 15'te snapshot'ları, Ders 16'da kilitleri gördük. Bu ders faturayı konuşuyor: o eski versiyonları kim, ne zaman temizliyor ve temizleyemezse ne oluyor?

**Prod'da ne patlar?**

- `orders` tablosu 100M satır. Autovacuum varsayılan ayarla **20M dead tuple** birikmeden gelmiyor. Geldiğinde de 2 ms'lik throttle'la saatlerce sürüyor. Bu sırada seq scan'ler ve index'ler şişiyor, cache hit oranı düşüyor (4. bölüm, formül).
- Biri IDE'de `BEGIN` yazıp bir `SELECT` çalıştırıp unutuyor. Autovacuum her dakika geliyor, çalışıyor, **hiçbir şey silemiyor**: `220000 are dead but not yet removable` (3. bölüm, gerçek çıktı). Aynı etkiyi pasif bir Debezium replication slot'u veya `hot_standby_feedback=on` olan bir replikadaki 2 saatlik rapor da yapar.
- Her istekte `UPDATE sessions SET last_seen = now()` çalışıyor ve `last_seen` index'li. Hiçbir update HOT olamıyor, her biri bütün index'lere yeni kayıt yazıyor (alıştırma: `n_tup_hot_upd = 0`).
- Append-only bir `events` tablosunda index-only scan bekliyorsun ama plan `Heap Fetches: 18010` diyor ve 6 kat yavaş. Sebep: visibility map'i güncel tutan şey de VACUUM (5. bölüm).
- En kötüsü: XID yaşı 2 milyara yaklaşıyor. PostgreSQL önce uyarı basıyor, sonra **yeni XID vermeyi reddediyor**: veritabanı fiilen salt-okunur. Elle, saatler süren bir VACUUM gerekiyor (7. bölüm).

---

## 0. Hazırlık

```bash
docker compose up -d
cd lessons/17-vacuum-autovacuum-wraparound
psql -h localhost -U postgres -d dersler -f 01-setup.sql                # ~8 sn, 2 × 1M satır
psql -h localhost -U postgres -d dersler -f 02-dead-tuple-vacuum.sql    # dead tuple, VACUUM VERBOSE, FSM, VACUUM FULL
psql -h localhost -U postgres -d dersler -f 03-xmin-horizon.sql         # uzun transaction VACUUM'u kör eder
psql -h localhost -U postgres -d dersler -f 04-autovacuum-tetikleme.sql # eşik formülü, per-table ayar, ilerleme (~1 dk)
psql -h localhost -U postgres -d dersler -f 05-visibility-map.sql       # VM ve index-only scan
psql -h localhost -U postgres -d dersler -f 06-hot-fillfactor.sql       # HOT update, fillfactor (toplu update)
PSQL_CONN="-h localhost -U postgres" ./07-pgbench-hot.sh                # HOT, yük altında (2 × 20 sn)
psql -h localhost -U postgres -d dersler -f 08-freeze-wraparound.sql    # freeze, relfrozenxid, tuple header
PSQL_CONN="-h localhost -U postgres" ./09-xid-tuket.sh                  # zorunlu (anti-wraparound) autovacuum (~40 sn)
psql -h localhost -U postgres -d dersler -f 10-izleme.sql               # prod izleme sorguları
# alıştırma: 11-alistirma.sql, çözüm: 12-alistirma-cozum.sql
```

| Tablo | Satır | Not |
|---|---|---|
| `ders17.orders` | 1.000.000 (106 MB + 36 MB index) | Sık güncellenen OLTP tablosu. Demo için autovacuum **kapalı** başlıyor |
| `ders17.events` | 1.000.000 (89 MB + 52 MB index) | Append-only. Visibility map ve freeze demosu |
| `ders17.wallet_ff100` / `wallet_ff85` | 200.000 | HOT / fillfactor karşılaştırması |
| `ders17.wrap_demo` | 100.000 | Anti-wraparound demosu (script sonunda silinir) |

Kullanılan contrib eklentileri: `pgstattuple` (tuple seviyesinde bloat), `pg_visibility` (VM bitleri), `pageinspect` (tuple header), `pg_freespacemap` (FSM), `dblink` (ikinci oturum).

> Çıktılar **benim çalışma ortamımda** (bulut sandbox, PostgreSQL 16.16, `wal_level=logical`, `max_parallel_workers_per_gather=0`, `shared_buffers=256MB`) gerçekten çalıştırılarak alındı, okunurluk için kısaltıldı. Docker daemon'u ortamda çalışmadığı için repodaki `postgres:17` compose'u yerine `initdb` + `pg_ctl` ile kurduğum PG 16'yı kullandım. Demo hızlı aksın diye sunucuda **`autovacuum_naptime=5s`** (varsayılan 1 dk) ve `log_autovacuum_min_duration=0` vardı. Compose'da bunlar yok: 04 ve 09'da beklemeler uzar, autovacuum log satırları için `-c log_autovacuum_min_duration=0` ekle. PG 17'deki farklar (TidStore, progress view kolon adları) metinde ayrıca belirtildi.

---

## 1. Zihin modeli: VACUUM'un 5 işi

`VACUUM` (FULL olmadan) tabloyu **kilitlemeden** (`SHARE UPDATE EXCLUSIVE`: okuma/yazma serbest, sadece DDL ve başka bir VACUUM ile çakışır) şunları yapar:

| # | İş | Yapmazsa ne olur |
|---|---|---|
| 1 | **Dead tuple'ları sil**, index'lerdeki onlara işaret eden kayıtları temizle | Tablo ve index'ler şişer (bloat), scan'ler dead versiyonları da okur |
| 2 | Boşalan yeri **Free Space Map**'e (FSM) yaz | Yeni satırlar boşluğu bulamaz, tablo sonuna eklenir, dosya büyür |
| 3 | **Visibility map**'i güncelle (all-visible / all-frozen bitleri) | Index-only scan heap'e gider, sonraki VACUUM'lar her page'i tarar |
| 4 | Eski XID'leri **freeze** et, `relfrozenxid`'i ilerlet | XID wraparound: önce uyarı, sonra yeni yazma kabul edilmez |
| 5 | İstatistik (`VACUUM ANALYZE` ile) ve tablo sonundaki boş page'leri diske iade (truncate) | Planner yanlış tahmin eder (Ders 7) |

İki kritik şey:

- VACUUM yeri **işletim sistemine geri vermez** (sadece dosyanın sonundaki tamamen boş page'ler hariç). Yeri **tablonun kendisi tekrar kullanır**. "VACUUM çalıştırdım, disk boşalmadı" normaldir.
- VACUUM bir dead tuple'ı ancak **hiçbir snapshot'ın onu göremeyeceğinden emin olduğunda** silebilir. Bu sınırın adı **xmin horizon**. Cluster'daki en eski snapshot horizon'ı belirler, ve bu snapshot'ın hangi tabloyu okuduğu önemli değildir.

---

## 2. Dead tuple üret, VACUUM'u oku (`02-dead-tuple-vacuum.sql`)

`orders`'ın %30'unu güncelleyip %10'unu siliyoruz:

```
UPDATE 300000   Time: 4878 ms
DELETE 100000   Time: 274 ms

 n_live_tup | n_dead_tup | n_tup_upd | n_tup_hot_upd | n_tup_del
------------+------------+-----------+---------------+-----------
     900000 |     400000 |    300000 |             0 |    100000

-- pgstattuple: önce                          -- pgstattuple: sonra
 mb  | tuple_count | dead_tuple_count | free_pct     mb  | tuple_count | dead_tuple_count | dead_pct | free_pct
-----+-------------+------------------+---------    -----+-------------+------------------+----------+---------
 105 |     1000000 |                0 |      0.3     136 |      900000 |           100000 |      6.8 |     22.7
```

Tablo 105 → 136 MB oldu. 300.000 yeni versiyon page'lerde yer olmadığı için tablonun sonuna yazıldı.

**Tuhaflık:** istatistik 400.000 dead diyor, `pgstattuple` 100.000. Neden? **Opportunistic pruning** (HOT pruning): bir page okunurken doluysa, PostgreSQL o page'deki ölü versiyonları VACUUM beklemeden "kesip" sadece 4 byte'lık `LP_DEAD` line pointer'lar bırakır. Tuple gövdeleri gitti (free_pct %22,7), ama index'ler hâlâ bu line pointer'lara işaret ediyor. Onları sadece VACUUM temizleyebilir. Aşağıda VACUUM'un "400000 dead item identifiers" demesinin sebebi bu.

### `VACUUM (VERBOSE)` çıktısını okumak

```
INFO:  vacuuming "dersler.ders17.orders"
INFO:  launched 2 parallel vacuum workers for index vacuuming (planned: 2)
INFO:  finished vacuuming "dersler.ders17.orders": index scans: 1
pages: 0 removed, 17514 remain, 17514 scanned (100.00% of total)
tuples: 100000 removed, 900000 remain, 0 are dead but not yet removable
removable cutoff: 775, which was 0 XIDs old when operation ended
new relfrozenxid: 765, which is 1 XIDs ahead of previous value
frozen: 0 pages from table (0.00% of total) had 0 tuples frozen
index scan needed: 13514 pages from table (77.16% of total) had 400000 dead item identifiers removed
index "orders_pkey": pages: 5486 in total, 0 newly deleted, 0 currently deleted, 0 reusable
...
buffer usage: 54859 hits, 2240 misses, 3948 dirtied
WAL usage: 52791 records, 841 full page images, 10035042 bytes
system usage: CPU: user: 0.19 s, system: 0.01 s, elapsed: 0.42 s
```

| Satır | Anlamı |
|---|---|
| `index scans: 1` | Dead TID listesi hafızaya sığdı, her index **bir kez** tarandı. Sayı > 1 ise `maintenance_work_mem` / `autovacuum_work_mem` yetmedi ve bütün index'ler birden fazla kez tarandı (büyük tabloda saatler demek). PG 17 TidStore ile bu çok nadir |
| `pages: 0 removed` | Dosya sonundan diske iade edilen page yok (truncate) |
| `17514 scanned (100%)` | İlk VACUUM, VM boş olduğu için hepsi tarandı. Sonraki VACUUM'lar all-visible page'leri atlar (3. bölümdeki ikinci VACUUM'da "1 scanned") |
| `0 are dead but not yet removable` | **En önemli satır.** 0 değilse horizon'ı tutan biri var (3. bölüm) |
| `removable cutoff: 775, which was 0 XIDs old` | Horizon: XID 775'ten önce ölen her şey silinebilir. "N XIDs old" büyükse horizon geride kalmış |
| `new relfrozenxid` | Freeze ilerlemesi (7. bölüm) |
| `index scan needed: ... 400000 dead item identifiers` | Pruning'in bıraktığı 300k + DELETE'in 100k'sı |
| `WAL usage: ... 10 MB` | VACUUM da WAL yazar. Replika ve CDC bunu taşır (Ders 22, 27) |
| `launched 2 parallel vacuum workers` | Sadece elle `VACUUM`'da (PG13+) index'ler paralel temizlenir. **Autovacuum paralel çalışmaz** |

VACUUM sonrası:

```
 mb  | tuple_count | dead_tuple_count | dead_pct | free_pct
-----+-------------+------------------+----------+----------
 136 |      900000 |                0 |      0.0 |     30.0

 bos_yeri_olan_page | toplam_bos        insert_oncesi_boyut | insert_sonrasi_boyut
--------------------+------------       ---------------------+----------------------
              17514 | 41 MB               137 MB             | 137 MB      <- 100.000 INSERT, tablo BÜYÜMEDİ
```

Boyut hâlâ 136 MB, ama %30'u boş ve FSM'de. 100.000 yeni satır bu boşluğa yerleşti, dosya 1 byte büyümedi. **Sağlıklı bir OLTP tablosu böyle yaşar:** bir miktar boşlukla ve sabit boyutta.

### `VACUUM FULL`: son çare

```
 full_oncesi_toplam | 207 MB
INFO:  "ders17.orders": found 0 removable, 1000000 nonremovable row versions in 17514 pages
Time: 1517 ms
 full_sonrasi_toplam | 141 MB
```

Yer diske döndü, ama `VACUUM FULL` tabloyu ve bütün index'leri **baştan yazar** ve süre boyunca `ACCESS EXCLUSIVE` tutar: `SELECT` bile bekler (Ders 16'daki kuyruk). Ayrıca tablonun boyutu kadar ekstra disk ister. 1M satırda 1,5 sn sürdü. 500 GB'lık bir tabloda saatler sürer ve sistem kapalı kalır. Prod'da online alternatifler: **`pg_repack`** / `pg_squeeze` (kısa kilitlerle yeniden yazar), index şişkinliği için `REINDEX CONCURRENTLY` (Ders 6), silinecek veri için partition `DROP`/`DETACH` (Ders 14).

---

## 3. VACUUM'u kör eden şey: xmin horizon (`03-xmin-horizon.sql`)

İkinci bir oturum ("rapor") REPEATABLE READ snapshot'ı alıp açık bırakıyor. Biz 220.000 satırı güncelleyip VACUUM çalıştırıyoruz:

```
tuples: 0 removed, 1220000 remain, 220000 are dead but not yet removable
removable cutoff: 794, which was 2 XIDs old when operation ended
index scan not needed: 0 pages from table (0.00% of total) had 0 dead item identifiers removed
```

VACUUM bütün tabloyu taradı (iş yaptı, I/O harcadı) ve **tek bir satır silemedi**. Autovacuum açık olsaydı her naptime'da aynısını yapacaktı. Suçluyu bul:

```sql
SELECT pid, application_name, state, backend_xmin, age(backend_xmin) AS xmin_yasi,
       now() - xact_start AS tx_suresi, left(query, 40) AS son_sorgu
FROM pg_stat_activity WHERE backend_xmin IS NOT NULL ORDER BY age(backend_xmin) DESC;
```
```
  pid  | application_name |        state        | backend_xmin | xmin_yasi |    tx_suresi    |              son_sorgu
-------+------------------+---------------------+--------------+-----------+-----------------+------------------------------------
 20115 | uzun_rapor       | idle in transaction |          794 |         2 | 00:00:05.559132 | SELECT count(*) FROM ders17.orders
 20114 | psql             | active              |          796 |         0 | 00:00:00        | SELECT pid, application_name, ...
```

`idle in transaction` + en yaşlı `backend_xmin` = suçlu. Rapor `COMMIT` edince:

```
tuples: 220000 removed, 1000000 remain, 0 are dead but not yet removable
```

**Horizon'ı tutan 4 kaynak.** Hepsini izle (`10-izleme.sql` sorgu 2 hepsini tek listede verir):

| Kaynak | Nerede görünür | Tipik prod senaryosu |
|---|---|---|
| Uzun / unutulmuş transaction | `pg_stat_activity.backend_xmin`, `xact_start` | IDE'de açık `BEGIN`, `@Transactional` içinde HTTP çağrısı, saatler süren batch job |
| Replication slot | `pg_replication_slots.xmin` / `catalog_xmin` | Pasif kalan Debezium slot'u (`catalog_xmin`, sistem kataloglarını tutar ve **WAL biriktirir**, Ders 24/27) |
| Prepared transaction (2PC) | `pg_prepared_xacts` | XA kullanan eski uygulama, çökmüş transaction manager |
| Replika sorguları | Replikada `hot_standby_feedback=on` ise fiziksel slot'un `xmin`'i | Read replica'daki 2 saatlik rapor, **primary'yi** şişirir (Ders 23) |

> Tablo farkı yoktur: rapor `orders`'ı okuyor olsa bile `sessions` tablosundaki dead tuple'lar da silinemez. Horizon cluster genelidir (logical slot'un `catalog_xmin`'i hariç, o sadece katalogları etkiler).

---

## 4. Autovacuum: ne zaman gelir, neden geç kalır (`04-autovacuum-tetikleme.sql`)

Launcher her `autovacuum_naptime`'da (1 dk) her veritabanına bir worker yollar. Worker şu koşulu sağlayan tabloları vacuum eder:

```
n_dead_tup      > autovacuum_vacuum_threshold (50)        + autovacuum_vacuum_scale_factor (0.2)        × reltuples
n_ins_since_vac > autovacuum_vacuum_insert_threshold (1000) + autovacuum_vacuum_insert_scale_factor (0.2) × reltuples  (PG13+)
age(relfrozenxid) > autovacuum_freeze_max_age (200M)      -> zorunlu, autovacuum_enabled=false olsa bile
```

**Varsayılan %20 büyük tabloda felakettir:** 100M satırlık tabloda autovacuum 20M dead tuple birikince gelir. PG 18 bunu `autovacuum_vacuum_max_threshold` (varsayılan 100M) ile sınırlıyor. 17 ve öncesinde per-table ayar şart.

Repodaki `public.autovacuum_durumu` view'ı reloptions dahil eşiği hesaplıyor (dashboard'a koy):

```
-- %14 satır güncellendi, varsayılan ayar, 12 sn beklendi: autovacuum GELMEDİ
     tablo     | n_dead_tup |  esik  | esigin_yuzdesi | last_autovacuum
---------------+------------+--------+----------------+-----------------
 ders17.orders |     140000 | 200050 |           70.0 |

ALTER TABLE orders SET (autovacuum_vacuum_scale_factor = 0.01, autovacuum_vacuum_threshold = 1000, ...);
     tablo     | n_dead_tup | esik  | esigin_yuzdesi
---------------+------------+-------+----------------
 ders17.orders |     140000 | 11000 |         1272.7    <- bir sonraki naptime'da gelecek
```

Worker çalışırken `pg_stat_progress_vacuum` (demo için bilerek çok kıstım: `cost_limit=20`, `cost_delay=10ms`):

```
  pid  |     phase     | heap_blks_total | heap_blks_scanned | heap_blks_vacuumed |              query               | wait_event
-------+---------------+-----------------+-------------------+--------------------+----------------------------------+-------------
 20305 | scanning heap |           16393 |              3059 |                  0 | autovacuum: VACUUM ders17.orders | VacuumDelay
-- 5 sn sonra
 20305 | scanning heap |           16393 |              7930 |                  0 |                                  | VacuumDelay
```

`wait_event = VacuumDelay`: worker iş yapmıyor, **throttle yüzünden uyuyor**. Sunucu logu (`log_autovacuum_min_duration=0`):

```
LOG:  automatic vacuum of table "dersler.ders17.orders": index scans: 1
	tuples: 140000 removed, 1000000 remain, 0 are dead but not yet removable
	index scan needed: 2932 pages from table (17.89% of total) had 27053 dead item identifiers removed
	avg read rate: 0.266 MB/s, avg write rate: 0.000 MB/s
	system usage: CPU: user: 0.32 s, system: 0.04 s, elapsed: 23.22 s
```

CPU 0,32 sn, toplam 23 sn: zamanın %98'i uykuda. (Yan bilgi: 140.000 update'in sadece 27.053'ü index temizliği gerektirdi, çünkü `note` index'siz ve 112.947'si **HOT** oldu. 6. bölüm.)

### Cost-based throttle nasıl çalışır

Worker her page için "maliyet" biriktirir: cache'te bulduysa `vacuum_cost_page_hit` (1), diskten okuduysa `vacuum_cost_page_miss` (2, PG14 öncesi 10), page'i kirlettiyse `vacuum_cost_page_dirty` (20). Toplam `autovacuum_vacuum_cost_limit`'e (-1 = `vacuum_cost_limit` = **200**) ulaşınca `autovacuum_vacuum_cost_delay` (PG12+ **2 ms**) uyur. Kabaca:

| Ayar | Saniyede en fazla |
|---|---|
| 200 / 2 ms (varsayılan) | ~100.000 hit page (~800 MB/s), ~50.000 miss (~400 MB/s), **~5.000 dirty page (~40 MB/s)** |
| 2000 / 2 ms | 10 katı |

Dikkat: limit **bütün worker'lar arasında paylaşılır**. `autovacuum_max_workers`'ı 3'ten 6'ya çıkarmak toplam hızı artırmaz, her worker'ı yavaşlatır. Modern SSD'de genelde `autovacuum_vacuum_cost_limit` 1000-2000'e çıkarılır. Tek bir dev tabloya da per-table `autovacuum_vacuum_cost_limit` verilebilir.

### Autovacuum tuning: pratik başlangıç

```sql
-- Sunucu (postgresql.conf / RDS parameter group)
autovacuum_max_workers          = 5        -- çok tablo varsa; restart gerekir (PG18: autovacuum_worker_slots)
autovacuum_vacuum_cost_limit    = 1000     -- SSD; disk ve replika lag'ini izleyerek artır
autovacuum_work_mem             = 1GB      -- PG16 ve öncesi: 1 GB üstü kullanılmaz. PG17: TidStore, çok daha verimli
autovacuum_naptime              = 1min     -- çok veritabanı varsa düşürmek işe yarar
log_autovacuum_min_duration     = 10s      -- uzun sürenleri logla (PG15+ varsayılan 10min)

-- Büyük ve sıcak tablo (Flyway migration ile)
ALTER TABLE orders SET (
  autovacuum_vacuum_scale_factor  = 0.01,  -- veya 0 + sabit threshold
  autovacuum_vacuum_threshold     = 10000,
  autovacuum_analyze_scale_factor = 0.01,
  autovacuum_vacuum_insert_scale_factor = 0.01
);
```

Autovacuum'u bir tabloda kapatmak (`autovacuum_enabled = false`) neredeyse her zaman yanlıştır. Kapalı olsa bile wraparound vacuum'u yine gelir (9. script), üstelik en kötü zamanda.

### "Canceling autovacuum task"

Normal autovacuum, tabloya çakışan kilit isteyen biri gelirse (`ALTER TABLE`, `TRUNCATE`, `LOCK TABLE`, `CREATE INDEX` gibi) **kendini iptal eder**. Log'da `canceling autovacuum task` görürsün. Sık DDL yapan (ör. her saat `TRUNCATE` + load) tablolarda autovacuum hiç bitemeyebilir. **Wraparound vacuum'u iptal edilemez:** DDL onu bekler, DDL'in arkasındaki herkes de DDL'i bekler (Ders 16'daki lock kuyruğu).

---

## 5. Visibility map ve index-only scan (`05-visibility-map.sql`)

Append-only `events` tablosu hiç VACUUM görmedi:

```
 all_visible | all_frozen
-------------+------------
           0 |          0

 Bitmap Heap Scan on events (actual rows=40827 loops=1)
   Heap Blocks: exact=11098
   Buffers: shared hit=1663 read=9595 written=2709
 Execution Time: 68.269 ms
```

Index `(device_id, created_at)` sorgunun bütün kolonlarını içeriyor, ama VM boş olduğu için planner index-only scan seçmedi bile. `VACUUM` sonrası:

```
 all_visible | all_frozen
-------------+------------
       11364 |          0

 Index Only Scan using events_device_created_idx on events (actual rows=40827 loops=1)
   Heap Fetches: 0
   Buffers: shared hit=161
 Execution Time: 4.859 ms
```

11.258 buffer'dan 161'e, 68 ms'den 4,9 ms'e. Sonra satırların sadece **%0,5**'ini (dağınık) güncelliyoruz:

```
 all_visible | all_frozen
-------------+------------
        6364 |          0           <- page'lerin %44'ü all-visible bitini kaybetti

 Index Only Scan using events_device_created_idx on events (actual rows=40827 loops=1)
   Heap Fetches: 18010
   Buffers: shared hit=17397
 Execution Time: 29.829 ms
```

Bir page'deki tek bir değişiklik o page'in bitini düşürür. Index-only scan'e güvenen sorgular için VACUUM sıklığı bir **performans** ayarıdır, sadece temizlik değil. PG13 öncesi append-only tablolar insert ile autovacuum tetiklemezdi. PG13+ `autovacuum_vacuum_insert_*` bunu çözdü: `pg_stat_user_tables.n_ins_since_vacuum` sayacı.

---

## 6. HOT update ve fillfactor (`06-hot-fillfactor.sql`, `07-pgbench-hot.sh`)

**HOT (Heap-Only Tuple):** Bir UPDATE, index'li hiçbir kolonun **değerini** değiştirmiyorsa ve yeni versiyon **aynı page'e** sığıyorsa, index'lere yeni kayıt yazılmaz. Eski versiyon yenisine zincirlenir ve pruning, VACUUM'u beklemeden eski versiyonu temizleyebilir. Sonuç: index şişmez, VACUUM'un index fazı küçülür, WAL azalır.

İki koşulu tek tek ölçtük. **Toplu update** (her satır bir kez, index'siz kolon):

```
   relname    | n_tup_upd | n_tup_hot_upd | hot_pct | tablo | indexler
--------------+-----------+---------------+---------+-------+----------
 wallet_ff100 |    200000 |             0 |     0.0 | 20 MB | 17 MB
 wallet_ff85  |    200000 |         36096 |    18.0 | 21 MB | 17 MB
```

Page'ler doluysa yeni versiyon başka page'e gider ve HOT olmaz. `fillfactor=85` %15 boşluk bırakır, ama toplu update'te o boşluk satırların ancak ~%15-18'ine yeter. **Gerçekçi OLTP yükü** (8 istemci, 20 sn, rastgele tek satır update):

```
   relname    | n_tup_upd | n_tup_hot_upd | hot_pct | n_dead_tup | tablo | indexler
--------------+-----------+---------------+---------+------------+-------+----------
 wallet_ff100 |    311086 |        296339 |    95.3 |      13698 | 11 MB | 8816 kB
 wallet_ff85  |    330341 |        330341 |   100.0 |       1562 | 12 MB | 8816 kB
```

Dürüst sonuç: rastgele tek satır update'lerde pruning sayesinde fillfactor 100 bile %95 HOT'a ulaşıyor. Fillfactor 85 kalan %5'i de kapatıyor ve dead tuple birikimini 9 kat azaltıyor. **Asıl HOT katili index'tir.** Aynı tabloya `updated_at` index'i ekleyince:

```
   relname   | n_tup_upd | n_tup_hot_upd | indexler
-------------+-----------+---------------+----------
 wallet_ff85 |    200000 |             0 | 21 MB
```

Her güncellemede değişen bir kolonu (`updated_at`, `last_seen`, `version`) index'lemek, o tablodaki **bütün** update'leri HOT dışı yapar ve her update **bütün** index'lere yazar. Index'i eklemeden önce o sorgu gerçekten lazım mı, diye sor (Ders 6: `idx_scan`).

> Not: PostgreSQL index'li kolonun SET listesinde olup olmadığına değil, **değerinin** değişip değişmediğine bakar. Hibernate'in bütün kolonları `SET` etmesi tek başına HOT'u bozmaz. HOT'u bozan şey, değeri gerçekten değişen index'li kolondur.

İzlenecek metrik: `n_tup_hot_upd / n_tup_upd`. Sık güncellenen tabloda %90'ın altı bir soru işaretidir.

---

## 7. Freeze ve XID wraparound (`08-freeze-wraparound.sql`, `09-xid-tuket.sh`)

### Problem

Transaction ID'ler **32 bit** ve döngüsel. Her XID için ~2,1 milyar XID "geçmişte", ~2,1 milyar XID "gelecekte" sayılır. Hiç dokunulmayan bir satırın `xmin`'i 2,1 milyar transaction sonra "gelecekte" görünmeye başlar, yani satır **görünmez olur**. Bu bir veri kaybıdır. PostgreSQL bunu önlemek için eski satırları **freeze** eder: tuple header'a "bu satır herkes için görünür, xmin'e bakma" bitini yazar.

```
-- VACUUM (FREEZE) öncesi                       -- sonrası
 lp | t_xmin | t_xmax | infomask | frozen       lp | t_xmin | t_xmax | infomask | frozen
----+--------+--------+----------+--------     ----+--------+--------+----------+--------
  1 |    829 |      0 | 902      | f             1 |    829 |      0 | b02      | t

 all_visible | all_frozen   events_yasi         all_visible | all_frozen   events_yasi
        6364 |          0        641477               11364 |      11364             0
```

`infomask` `0x0300` bitleri (XMIN_COMMITTED + XMIN_INVALID birlikte) = FROZEN. Tablonun en eski dondurulmamış XID'i `pg_class.relfrozenxid`'de, veritabanınınki `pg_database.datfrozenxid`'de tutulur. `age()` bunlara bakar.

**Freeze'in bedeli:**

```
aggressively vacuuming "dersler.ders17.events"
frozen: 11364 pages from table (100.00% of total) had 1000000 tuples frozen
WAL usage: 22863 records, 11365 full page images, 93504864 bytes
```

89 MB'lık tabloyu dondurmak **93 MB WAL** üretti: her page'e bir full page image yazıldı. Büyük, hiç dokunulmayan tablolar 200M XID'de bir bu faturayı **birden** öder: WAL patlaması, replika lag'i, CDC gecikmesi. Bunu sakin saatlerde kontrollü `VACUUM (FREEZE)` ile önceden ödemek bir senior refleksidir.

### Eşikler

| Ayar | Varsayılan | Anlamı |
|---|---|---|
| `vacuum_freeze_min_age` | 50M | Bundan yaşlı `xmin`'ler freeze edilir (daha gençlere dokunulmaz, tekrar değişebilirler) |
| `vacuum_freeze_table_age` | 150M | Tablo yaşı bunu aşınca VACUUM **aggressive** olur: all-visible ama all-frozen olmayan page'leri de tarar |
| `autovacuum_freeze_max_age` | 200M | Tablo yaşı bunu aşınca **zorunlu** autovacuum (`to prevent wraparound`): `autovacuum_enabled=false` olsa bile gelir, iptal edilemez |
| `vacuum_failsafe_age` | 1,6B | PG14+ acil durum: throttle kapanır, index temizliği atlanır, sadece freeze yapılır |
| `autovacuum_multixact_freeze_max_age` | 400M | Aynı hikâye MultiXact ID'ler için (`FOR SHARE`, FK kilitleri, Ders 16) |
| ~40M XID kaldı | | Her transaction'da `WARNING: database "x" must be vacuumed within N transactions` |
| ~3M XID kaldı | | `ERROR: database is not accepting commands that assign new transaction IDs to avoid wraparound data loss`: **yazma durur** |

### Zorunlu autovacuum'u canlı izlemek (`09-xid-tuket.sh`)

`wrap_demo` tablosunda `autovacuum_enabled=false` ve `autovacuum_freeze_max_age=100000` (izin verilen minimum). pgbench ile 152.000 XID tüketiyoruz (52.832 tps, her `SELECT txid_current()` bir XID harcar):

```
== autovacuum'un gelmesini bekliyoruz (naptime)
  relname  |        last_autovacuum        | autovacuum_count |  yas
-----------+-------------------------------+------------------+--------
 wrap_demo | 2027-01-01 20:49:17.749889+03 |                1 | 152002
== 12 sn sonra: yaş düşmedi, worker her turda tekrar geliyor
 wrap_demo | 2027-01-01 20:49:27.821404+03 |                3 | 152002
```

Autovacuum **kapalı** tabloya geldi: `LOG: automatic vacuum to prevent wraparound of table "dersler.ders17.wrap_demo"`. Ama yaş düşmedi ve worker her naptime'da tekrar geliyor. Neden? İki sebep, ikisi de prod'da gerçekten yaşanıyor:

1. Tuple'lar `vacuum_freeze_min_age`'den (50M) genç, freeze edilmiyor.
2. Tablo yaşı `vacuum_freeze_table_age`'in (150M) altında, VACUUM aggressive değil ve all-visible page'leri atlıyor (log: `834 remain, 1 scanned`).

Sonuç bir **autovacuum döngüsü**: worker slot'unu meşgul ediyor, yaşı düşüremiyor. (Prod'da bunun klasik sebebi, per-table `autovacuum_freeze_max_age`'i tek başına düşürüp diğer iki ayara dokunmamak.) İkisini de tabloya verince:

```
ALTER TABLE ders17.wrap_demo SET (autovacuum_freeze_min_age = 0, autovacuum_freeze_table_age = 0);

LOG:  automatic aggressive vacuum to prevent wraparound of table "dersler.ders17.wrap_demo": index scans: 0
	pages: 0 removed, 834 remain, 834 scanned (100.00% of total)
	new relfrozenxid: 1098319, which is 152003 XIDs ahead of previous value
	frozen: 834 pages from table (100.00% of total) had 100000 tuples frozen

 wrap_demo | 2027-01-01 20:50:02.950896+03 |                4 |   0
 all_visible | all_frozen
         834 |        834
```

Log'daki kelimeler: **`aggressive`** = all-visible page'ler de tarandı. **`to prevent wraparound`** = zorunlu ve iptal edilemez.

### Wraparound'a yaklaşan bir cluster'da ne yapılır

1. `10-izleme.sql` sorgu 2: **önce horizon'ı tutan şeyi kaldır** (eski transaction, pasif slot, prepared xact). Horizon geride ise hiçbir VACUUM `relfrozenxid`'i onun ötesine taşıyamaz.
2. En yaşlı tabloları bul (TOAST tabloları dahil: `relkind IN ('r','m','t')`).
3. O tablolara elle `VACUUM (FREEZE, VERBOSE)`. Elle VACUUM'da `vacuum_cost_delay=0` (throttle yok). Gerekirse `INDEX_CLEANUP OFF` (PG12+) ile index fazını atla.
4. Yazma zaten durduysa: `VACUUM` yeni XID gerektirmez, normal bir oturumdan çalıştırılabilir. Güncel PostgreSQL dokümanı eski "single-user mode" tavsiyesini bırakıp bunu öneriyor. **`VACUUM FULL` yapma**: XID harcar ve çok daha uzun sürer.

---

## 8. Sık yapılan hatalar ve anti-patternler

| Anti-pattern | Neden kötü | Doğrusu |
|---|---|---|
| Sorunlu tabloda `autovacuum_enabled = false` | Bloat birikir, wraparound vacuum'u yine gelir ve iptal edilemez | Eşiği ve throttle'ı ayarla |
| Cron'da her gece `VACUUM FULL` | Her gece `ACCESS EXCLUSIVE`, tablo dosyası yeniden büyür (boşluk normaldi) | Düzenli autovacuum + gerekirse `pg_repack` |
| Bloat'ı `n_dead_tup`'a bakıp ölçmek | Pruning'den sonra sayaç ile gerçek durum ayrışır (2. bölüm: 400k vs 100k) | `pgstattuple` / `pgstattuple_approx` |
| `autovacuum_max_workers`'ı artırıp hız beklemek | Cost limit paylaşılır, her worker yavaşlar | `autovacuum_vacuum_cost_limit`'i artır |
| Her istekte değişen kolonu index'lemek | HOT %0, bütün index'ler her update'te yazılır | Index'i gerçekten kullanan sorgu var mı kontrol et |
| 50M satırı tek `DELETE` ile silmek | Saatlerce horizon, dev WAL, replika/CDC'de tek dev transaction, tablo yarı boş kalır | Parça parça sil (alıştırma G4) veya partition `DROP` (Ders 14) |
| `idle_in_transaction_session_timeout` yok | Bir unutulmuş `BEGIN` bütün cluster'ın temizliğini durdurur | 60 sn gibi bir değer ver (rol veya bağlantı seviyesinde) |
| Pasif replication slot'u bırakmak | `catalog_xmin` + WAL birikir, disk dolar | Slot lag alarmı, `max_slot_wal_keep_size` (Ders 24) |
| Sadece `age(datfrozenxid)`'i izlemek | MultiXact wraparound da var | `mxid_age(datminmxid)` da izle |
| Büyük append-only tabloyu hiç freeze etmemek | 200M XID'de bir kontrolsüz freeze dalgası: WAL ve I/O patlaması | Sakin saatte planlı `VACUUM (FREEZE)`, insert-autovacuum ayarları |

---

## 9. Spring Boot tarafı

Uygulama VACUUM çalıştırmaz ama VACUUM'un işini **ya kolaylaştırır ya imkânsız kılar**. Örnek proje: [`examples/17-vacuum-autovacuum-wraparound`](../../examples/17-vacuum-autovacuum-wraparound).

### 9.1 Emniyet kemeri: transaction ve sorgu süresine üst sınır

```yaml
spring:
  datasource:
    hikari:
      data-source-properties:
        options: "-c idle_in_transaction_session_timeout=60s -c statement_timeout=30s"
  jpa:
    open-in-view: false
```

`XminHorizonTest.idleInTransactionTimeoutUnutulmusTransactioniOldurur`: timeout'u geçen oturum sunucu tarafından kapatılır (`25P03`) ve horizon listesinden düşer. Rapor / batch işleri için ayrı bir DataSource ve rol kullan, onlara daha uzun ama **sonlu** bir `statement_timeout` ver. `ALTER ROLE report_user SET statement_timeout = '15min'` da bir seçenek. PgBouncer transaction mode'da startup `options` geçmeyebilir: o zaman rol seviyesinde ayarla (Ders 18).

### 9.2 Horizon'ı uzatan kod kalıpları

```java
@Transactional                       // KÖTÜ: transaction (ve snapshot) dış çağrı boyunca açık
public void checkout(Long orderId) {
    Order o = repo.findById(orderId).orElseThrow();
    paymentClient.charge(o);         // 3 sn... timeout'ta 30 sn
    o.markPaid();
}
```

- Dış çağrıyı (HTTP, Kafka `send().get()`, S3) transaction **dışına** al. Önce oku, commit et, dış çağrıyı yap, sonra kısa bir transaction'da yaz (Ders 16'daki `JobWorker` deseni).
- `open-in-view: true` (Spring Boot varsayılanı!) bağlantıyı view render'ı bitene kadar tutar.
- Hibernate `ScrollableResults` / `Stream<Entity>` ile tek transaction'da 10M satır işleyen batch job saatlerce horizon tutar. Spring Batch'te chunk bazlı commit kullan, keyset pagination ile (Ders 9) parça parça oku.
- REPEATABLE READ / SERIALIZABLE (Ders 15) transaction'ın **başından sonuna** tek snapshot demek: uzun olmaları READ COMMITTED'dan daha pahalıdır.

### 9.3 Parça parça silme: `ChunkedPurger`

```java
DELETE FROM sessions WHERE id IN (SELECT id FROM sessions WHERE created_at < ? ORDER BY id LIMIT ?)
// her parçadan sonra c.commit(); kısa bir pause; n < batchSize olunca dur
```

Önemli tuzak: çağıran `@Scheduled` metoda `@Transactional` koyarsan ve purger Spring'in transaction'ına katılırsa (ör. `JdbcTemplate` kullanıyorsa), **bütün parçalar tek transaction'a girer** ve tek dev DELETE'ten farkı kalmaz. Örnekte purger kendi bağlantısını alıp her parçada commit ediyor. JdbcTemplate ile yazacaksan her parçayı `TransactionTemplate.execute` ile ayrı çalıştır ve dıştaki metodda transaction olmadığından emin ol. Testte 12.345 satır 1.000'lik parçalarla **13 transaction**'da siliniyor (`ChunkedPurgerTest`).

### 9.4 HOT dostu yazma

```java
// Her istekte değil, dakikada en fazla bir kez yaz: dead tuple üretmeyen UPDATE, UPDATE'lerin en iyisidir
UPDATE sessions SET last_seen = now(), hits = hits + 1
WHERE token = ? AND last_seen < now() - interval '1 minute'
```

- `last_seen`, `updated_at`, `@Version` kolonlarını index'leme (gerekiyorsa o sorguyu başka yoldan çöz).
- Sık güncellenen tabloya Flyway'de `fillfactor = 90` ver. Sadece yeni yazılan page'lere uygulanır.
- JPA'da sadece okumak için çektiğin entity'yi değiştirme (setter çağırmak = UPDATE). Okuma işlerinde `@Transactional(readOnly = true)`: Hibernate dirty checking'i atlar.

### 9.5 Flyway: per-table autovacuum ayarı

```sql
-- V12__orders_autovacuum.sql
SET lock_timeout = '3s';     -- ALTER TABLE ... SET (...) SHARE UPDATE EXCLUSIVE alır, çalışan bir autovacuum ile çakışır
ALTER TABLE orders SET (autovacuum_vacuum_scale_factor = 0.01, autovacuum_vacuum_threshold = 10000);
```

Reloptions değişikliği hızlıdır ama kilit ister. Tabloda o an çalışan bir (wraparound) vacuum varsa bekler. Ders 16'daki lock kuyruğu kuralı geçerli.

### 9.6 İzleme: `VacuumHealthIndicator`

`/actuator/health` altında `vacuum` bileşeni: en yaşlı veritabanı XID yaşı ve eşiği aşan horizon tutucular (`pid`, slot adı, gid). **Bilerek hep `UP`** dönüyor ve sorunu `warning: true` ile bildiriyor: uzun bir rapor transaction'ı yüzünden bütün pod'ların health'i DOWN olursa load balancer hepsini düşürür. Bu metrik alarm içindir. Prod'da bunu Micrometer gauge olarak da yayınla veya postgres_exporter'dan al.

---

## 10. Prod kontrol listesi

- [ ] `idle_in_transaction_session_timeout` (ör. 60 sn) ve `statement_timeout` uygulama rolünde/bağlantısında tanımlı. Rapor rolü için ayrı, sonlu değerler var.
- [ ] Alarm: en yaşlı `backend_xmin` yaşı > 10M **veya** `xact_start` > 15 dk (`10-izleme.sql` #2).
- [ ] Alarm: replication slot `active = false` veya slot'un tuttuğu WAL > eşik. `max_slot_wal_keep_size` tanımlı.
- [ ] Alarm: `age(datfrozenxid)` > 500M uyarı, > 1B kritik. `mxid_age(datminmxid)` de izleniyor.
- [ ] 10M satırdan büyük ve sık güncellenen tablolarda per-table `autovacuum_vacuum_scale_factor` (0.01-0.05) ve `analyze_scale_factor` var.
- [ ] `autovacuum_vacuum_cost_limit` diske göre ayarlı (SSD: 1000-2000). `autovacuum_work_mem` 512 MB - 1 GB.
- [ ] `log_autovacuum_min_duration` tanımlı (ör. 10 sn). Log'da `canceling autovacuum task` ve `index scans: >1` aranıyor.
- [ ] Sık güncellenen tablolarda HOT oranı izleniyor (`n_tup_hot_upd / n_tup_upd`). Her update'te değişen kolonlarda index yok.
- [ ] Bloat `pgstattuple_approx` ile periyodik ölçülüyor. Gerekirse `pg_repack` runbook'u hazır. `VACUUM FULL` prod'da sadece bakım penceresinde.
- [ ] Toplu silmeler parça parça veya partition `DROP` ile. Tek dev `DELETE`/`UPDATE` code review'da reddediliyor.
- [ ] Büyük append-only tablolar için planlı `VACUUM (FREEZE)` (sakin saat) veya insert-autovacuum ayarları var.
- [ ] Read replica'da `hot_standby_feedback=on` ise replikadaki uzun sorgular primary'nin horizon'ını tutuyor: replikada da `statement_timeout` var.

---

## 11. Mini quiz

1. `VACUUM (VERBOSE)` çıktısında `tuples: 0 removed, 1220000 remain, 220000 are dead but not yet removable` görüyorsun. Tablo şişmeye devam ediyor. İlk hangi 4 yere bakarsın?
2. 200M satırlık bir tabloda varsayılan ayarlarla autovacuum kaç dead tuple birikince gelir? Bunu nasıl düzeltirsin? Neden `autovacuum_max_workers`'ı artırmak çözüm değildir?
3. `VACUUM` çalıştırdın, `n_dead_tup = 0` oldu ama tablo boyutu 136 MB'ta kaldı. Bu bir sorun mu? Diski geri almak gerekirse prod'da ne yaparsın?
4. Bir tabloda `autovacuum_enabled = false` ve `autovacuum_freeze_max_age = 100000`. 150.000 XID sonra ne olur? Log'da hangi kelimeler seni hangi bilgiyle karşılar?
5. `sessions` tablosunda her istekte `last_seen` güncelleniyor ve `n_tup_hot_upd = 0`. İki olası sebep ve iki çözüm söyle.

## 12. Alıştırma

`11-alistirma.sql` bir `sessions` tablosu kurar (300.000 satır, `last_seen` index'li), ikinci terminalde "unutulmuş admin oturumu" açmanı ister ve 300.000 update yapar. Görevler:

- **G1.** `VACUUM (VERBOSE) sessions` neden hiçbir şey silemiyor? Suçluyu tek sorguyla bul ve sonlandır.
- **G2.** Tablo 30M satıra çıkacak. Autovacuum'u "1000 + %2" eşiğinde tetiklenecek şekilde ayarla ve view ile doğrula.
- **G3.** Update'ler neden hiç HOT değil? İki değişiklikle HOT oranını %90'ın üstüne çıkar ve ölç.
- **G4.** 30 günden eski oturumları 10.000'lik parçalarla sil (her parça ayrı transaction). Neden tek DELETE kötü?

Çözüm: `12-alistirma-cozum.sql`.

---

<details>
<summary>Quiz cevapları</summary>

1. Horizon'ı tutan 4 kaynak: (a) `pg_stat_activity`: en yaşlı `backend_xmin`, `idle in transaction` ve uzun `xact_start`. (b) `pg_replication_slots`: `xmin` / `catalog_xmin`, özellikle `active = false` olanlar. (c) `pg_prepared_xacts`. (d) `hot_standby_feedback=on` olan replikalardaki uzun sorgular (primary'de fiziksel slot'un `xmin`'i olarak görünür). `10-izleme.sql` #2 dördünü tek listede verir. Tutucuyu kaldırmadan yapılan hiçbir VACUUM işe yaramaz.
2. `50 + 0.2 × 200M ≈ 40M` dead tuple. Per-table `autovacuum_vacuum_scale_factor = 0.01` (veya 0 + sabit `autovacuum_vacuum_threshold`), ayrıca `analyze_scale_factor` ve insert eşikleri. Worker sayısını artırmak çözmez çünkü `autovacuum_vacuum_cost_limit` bütün worker'lar arasında paylaşılır: 6 worker her biri daha yavaş çalışır. Hız için cost limit'i artır. PG 18'de `autovacuum_vacuum_max_threshold` (100M) bu üst sınırı kendisi koyuyor.
3. Sorun değil, beklenen davranış. VACUUM yeri FSM'e yazar ve tablo yeniden kullanır (demoda 100.000 INSERT tabloyu 1 byte büyütmedi). Diski geri almak gerçekten gerekiyorsa: `pg_repack` / `pg_squeeze` (kısa kilitlerle online yeniden yazma). Index şişkinliğinde `REINDEX CONCURRENTLY`. Verinin çoğu silinecekse partitioning + `DROP`. `VACUUM FULL` ancak bakım penceresinde, çünkü `ACCESS EXCLUSIVE` tutar ve tablo boyutu kadar ekstra disk ister.
4. `age(relfrozenxid)` 100.000'i geçince autovacuum, `autovacuum_enabled=false` olsa bile gelir. Log'da `automatic vacuum to prevent wraparound`: zorunlu ve iptal edilemez. Ama tuple'lar `vacuum_freeze_min_age`'den genç ve tablo `vacuum_freeze_table_age`'in altında olduğu için freeze etmez, yaş düşmez ve worker her naptime'da tekrar gelir (döngü). `autovacuum_freeze_min_age` ve `autovacuum_freeze_table_age` da düşürülünce log `automatic aggressive vacuum to prevent wraparound` der: `aggressive` = all-visible page'ler de tarandı. Sonuç: bütün page'ler frozen, yaş 0.
5. (a) Güncellenen kolon (`last_seen`) index'li: değeri değişen index'li kolon HOT'u imkânsız kılar. Çözüm: kullanılmayan index'i `DROP INDEX CONCURRENTLY` ile kaldır (önce `idx_scan`'e bak). (b) Page'lerde yer yok: çözüm `fillfactor = 90` (sadece yeni yazılan page'lere uygulanır, mevcut tablo için `pg_repack` veya doğal churn). Bonus: yazma sıklığını azalt (`WHERE last_seen < now() - interval '1 minute'`).

</details>

<details>
<summary>Alıştırma çözümü (benim ortamımdaki çıktılarla)</summary>

**G1.** İlk VACUUM:

```
tuples: 0 removed, 600000 remain, 300000 are dead but not yet removable
removable cutoff: 1098369, which was 4 XIDs old when operation ended
```
```sql
SELECT pid, application_name, state, age(backend_xmin) AS xmin_yasi, now() - xact_start AS tx_suresi
FROM pg_stat_activity WHERE backend_xmin IS NOT NULL AND pid <> pg_backend_pid()
ORDER BY age(backend_xmin) DESC LIMIT 1;
--   pid  | application_name |        state        | xmin_yasi |    tx_suresi
--  20835 | admin_ide        | idle in transaction |         4 | 00:00:06.040443
SELECT pg_terminate_backend(20835);
```
Sonraki VACUUM: `tuples: 300000 removed, 300000 remain, 0 are dead but not yet removable`. Kalıcı çözüm: `idle_in_transaction_session_timeout`.

**G2.**
```sql
ALTER TABLE sessions SET (autovacuum_vacuum_scale_factor = 0.02, autovacuum_vacuum_threshold = 1000);
-- esik: 60050 -> 7000 (300k satırda). 30M satırda 601.000 (varsayılanla 6.000.050 olurdu)
```

**G3.** Önce `n_tup_upd = 300000, n_tup_hot_upd = 0`. Sebep: `last_seen` index'li. `pg_stat_user_indexes`'te `sessions_last_seen_idx`'in `idx_scan`'i 1 çıktı. O tek kullanım da admin oturumunun `count(*)`'ıydı: bütün `last_seen` değerleri aynı olduğu için B-tree deduplication bu index'i en küçük index yapmıştı (2 MB) ve planner `count(*)` için onunla index-only scan seçti. Yani index'i kullanan gerçek bir sorgu yok.
```sql
DROP INDEX CONCURRENTLY sessions_last_seen_idx;
ALTER TABLE sessions SET (fillfactor = 90);
VACUUM FULL sessions;   -- lab: fillfactor'ı mevcut page'lere uygulamak için. Prod'da pg_repack.
-- %10 satır güncellendi:
--  n_tup_upd | n_tup_hot_upd | hot_pct
--      30000 |         30000 |   100.0
```

**G4.** `PROCEDURE` içinde `COMMIT` (PG11+) ile parça parça:
```
NOTICE:  silinen: 149791      Time: 759 ms
 kalan  | boyut
 150209 | 32 MB
```
Tek DELETE neden kötü: (1) silme süresince transaction'ın snapshot'ı cluster genelinde horizon'ı tutar, başka tablolardaki dead tuple'lar da temizlenemez. (2) Bütün satır kilitleri sona kadar tutulur. (3) Tek dev transaction WAL'da bir bütün olarak replikaya ve CDC'ye (Debezium) gider, tüketici tarafında bellek ve lag patlar. (4) Yarıda kalırsa (timeout, deploy) bütün iş rollback olur. Parçalı silmede her parça bağımsız ve kaldığı yerden devam edilebilir. Silinecek veri zaman bazlıysa en iyisi partition `DROP`/`DETACH` (Ders 14): hiç dead tuple üretmez.

</details>
